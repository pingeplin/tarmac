//! Every file-system call on a doc's path, on blocking threads, with a time
//! limit (`PathGate`). It compares nothing and knows no doc or board: it gives
//! each call its answer, or `Out` when the call did not return in time.

use std::collections::{HashMap, VecDeque};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{oneshot, watch};
use tokio::time::Instant;

use crate::boards::FileStamp;
use crate::docs::RepoInfo;

/// How long a caller waits for a call of the gate. A look waits for its files
/// at most twice that: once on one thread, once on a thread each (`stamps`).
pub(crate) const READ_LIMIT: Duration = Duration::from_secs(1);

/// The call did not return within the limit, or an earlier call on its key is
/// still out.
#[derive(Debug)]
pub(crate) struct Out;

/// `None` for a file that is not there or cannot be read.
pub(crate) fn stamp(path: &Path) -> Option<FileStamp> {
    stamp_of(&std::fs::metadata(path).ok()?).ok()
}

fn stamp_of(meta: &std::fs::Metadata) -> std::io::Result<FileStamp> {
    Ok(FileStamp { mtime: meta.modified()?, len: meta.len(), inode: meta.ino() })
}

/// The file-system calls the gate makes.
pub(crate) trait PathFs: Send + Sync {
    /// canonicalize + stat. Err for a missing path, an I/O error, or a path
    /// that is not a regular file; the message is the one an open answers.
    fn resolve(&self, raw: &Path) -> Result<(PathBuf, FileStamp), String>;
    /// canonicalize, for a directory only: `None` for a missing path, an I/O
    /// error, or a path that is not a directory.
    fn resolve_dir(&self, raw: &Path) -> Option<PathBuf>;
    fn stamp(&self, path: &Path) -> Option<FileStamp>;
    fn repo_of(&self, doc: &Path) -> Option<RepoInfo>;
    fn is_dir(&self, path: &Path) -> bool;
    fn pid_cwd(&self, pid: libc::pid_t) -> Option<String>;
}

pub(crate) struct RealFs;

impl PathFs for RealFs {
    fn resolve(&self, raw: &Path) -> Result<(PathBuf, FileStamp), String> {
        // FSEvents reports resolved paths and the registry key must match them
        // (e.g. /tmp -> /private/tmp).
        let canon = std::fs::canonicalize(raw).map_err(|e| format!("cannot open {}: {e}", raw.display()))?;
        let cannot_stat = |e: std::io::Error| format!("cannot stat {}: {e}", canon.display());
        let meta = std::fs::metadata(&canon).map_err(cannot_stat)?;
        if !meta.is_file() {
            return Err(format!("not a regular file: {}", canon.display()));
        }
        let stamp = stamp_of(&meta).map_err(cannot_stat)?;
        Ok((canon, stamp))
    }

    fn resolve_dir(&self, raw: &Path) -> Option<PathBuf> {
        std::fs::canonicalize(raw).ok().filter(|canon| canon.is_dir())
    }

    fn stamp(&self, path: &Path) -> Option<FileStamp> {
        stamp(path)
    }

    fn repo_of(&self, doc: &Path) -> Option<RepoInfo> {
        crate::docs::derive_repo(doc)
    }

    fn is_dir(&self, path: &Path) -> bool {
        path.is_dir()
    }

    fn pid_cwd(&self, pid: libc::pid_t) -> Option<String> {
        crate::proc::pid_cwd(pid)
    }
}

/// Runs each call on a blocking thread, and its caller waits at most `limit`.
/// A key has one call at a time: a `run` that finds its key busy waits for
/// that call within its own limit, then makes its own; a look gives a busy key
/// no entry. A call cannot be stopped, so a caller that stops waiting leaves
/// it on its thread, and the gate calls `returned` when it returns. A call
/// that is left is out once it has had a full limit: its caller's, or for a
/// caller that waited first, one from the call's start, since a slow call is
/// not a dead one (#280). A caller that comes to an out key gets `Out` at once
/// until the call returns, and one that was waiting already waits to its own
/// limit. A dead path holds one thread, however many callers ask for it.
///
/// An open's resolve is keyed by the path as given, a look's stamp by the
/// canonical one: a doc opened through a symlink can hold two calls. A
/// startup walk is keyed by its directory, a spawn's `is_dir` by its cwd, and
/// a `pid_cwd` by the pid.
pub(crate) struct PathGate {
    fs: Arc<dyn PathFs>,
    limit: Duration,
    keys: Arc<Keys>,
}

#[derive(Clone, PartialEq, Eq, Hash)]
enum Key {
    Path(PathBuf),
    Pid(libc::pid_t),
}

/// What a caller does when its key is busy.
#[derive(Clone, Copy)]
enum OnBusy {
    /// Waits for that call, then makes its own.
    Wait,
    /// Makes no call: the key is not known.
    Skip,
}

/// The keys whose call has not returned.
struct Keys {
    busy: Mutex<HashMap<Key, Busy>>,
    next_call: AtomicU64,
    returned: Arc<dyn Fn() + Send + Sync>,
}

struct Busy {
    call: u64,
    /// Its caller stopped waiting for it.
    left: bool,
    /// When the call is out once it is left: a full limit from its start, or
    /// for a read of a look's batch, the batch's deadline, so a read that the
    /// batch started late is out as soon as the batch leaves it.
    out_at: Instant,
    /// Dropped when the call returns, which wakes the callers waiting for it.
    ended: watch::Sender<()>,
}

impl Busy {
    fn is_out(&self, now: Instant) -> bool {
        self.left && now >= self.out_at
    }
}

enum Claim<T> {
    Flight(Takeoff<T>, Landing<T>),
    Wait(watch::Receiver<()>),
    Out,
}

/// One call on a key. Its drop, also in a panic, ends the call.
struct Flight {
    keys: Arc<Keys>,
    key: Key,
    call: u64,
}

struct Takeoff<T> {
    flight: Flight,
    answer: oneshot::Sender<T>,
}

struct Landing<T> {
    keys: Arc<Keys>,
    key: Key,
    call: u64,
    answer: oneshot::Receiver<T>,
}

impl Keys {
    /// A call on `key`, out at `out_at` once its caller leaves it. A busy key
    /// is `Wait` for a caller that waits, and `Out` for one that skips.
    fn claim<T>(self: &Arc<Self>, key: &Key, on_busy: OnBusy, out_at: Instant) -> Claim<T> {
        let mut busy = self.busy.lock().expect("keys lock");
        match busy.get(key) {
            // Subscribed under the lock: an end after it is not missed.
            Some(b) if matches!(on_busy, OnBusy::Wait) && !b.is_out(Instant::now()) => Claim::Wait(b.ended.subscribe()),
            Some(_) => Claim::Out,
            None => {
                let call = self.next_call.fetch_add(1, Ordering::Relaxed);
                busy.insert(key.clone(), Busy { call, left: false, out_at, ended: watch::channel(()).0 });
                drop(busy);
                let (sent, answer) = oneshot::channel();
                let flight = Flight { keys: self.clone(), key: key.clone(), call };
                Claim::Flight(
                    Takeoff { flight, answer: sent },
                    Landing { keys: self.clone(), key: key.clone(), call, answer },
                )
            }
        }
    }

    /// Leaves `call`. False when it has returned already.
    fn leave(&self, key: &Key, call: u64) -> bool {
        match self.busy.lock().expect("keys lock").get_mut(key) {
            Some(b) if b.call == call => {
                b.left = true;
                true
            }
            _ => false,
        }
    }
}

impl Drop for Flight {
    fn drop(&mut self) {
        let ended = {
            let mut busy = self.keys.busy.lock().expect("keys lock");
            match busy.get(&self.key) {
                Some(b) if b.call == self.call => busy.remove(&self.key),
                _ => None,
            }
        };
        if ended.is_some_and(|b| b.left) {
            (self.keys.returned)();
        }
    }
}

impl<T> Takeoff<T> {
    /// `op` on this thread. The answer is sent before the call ends, so a
    /// caller that cannot leave the call finds it.
    fn fly(self, fs: &dyn PathFs, op: impl FnOnce(&dyn PathFs) -> T) {
        let _ = self.answer.send(op(fs));
        drop(self.flight);
    }
}

impl<T> Landing<T> {
    /// The answer, `None` for a call that panicked, or `Out` when it is not
    /// there at `deadline`: the call is then left.
    async fn land(mut self, deadline: Instant) -> Result<Option<T>, Out> {
        match tokio::time::timeout_at(deadline, &mut self.answer).await {
            Ok(answer) => Ok(answer.ok()),
            Err(_) => self.leave().await,
        }
    }

    async fn leave(self) -> Result<Option<T>, Out> {
        if self.keys.leave(&self.key, self.call) {
            return Err(Out);
        }
        // It returned as the deadline came: its answer is there.
        Ok(self.answer.await.ok())
    }
}

impl PathGate {
    pub(crate) fn new(fs: Arc<dyn PathFs>, limit: Duration, returned: Arc<dyn Fn() + Send + Sync>) -> Self {
        let keys = Keys { busy: Mutex::default(), next_call: AtomicU64::new(0), returned };
        PathGate { fs, limit, keys: Arc::new(keys) }
    }

    pub(crate) fn limit(&self) -> Duration {
        self.limit
    }

    /// The answer to a caller of `what` that got `Out`.
    pub(crate) fn did_not_answer(&self, what: &str) -> String {
        format!("{what}: did not answer in {:?}", self.limit)
    }

    /// `op` on a blocking thread, keyed by `key`.
    pub(crate) async fn run<T: Send + 'static>(
        &self,
        key: &Path,
        op: impl FnOnce(&dyn PathFs) -> T + Send + 'static,
    ) -> Result<T, Out> {
        self.run_keyed(Key::Path(key.to_owned()), op).await
    }

    /// The cwd of `pid`, one call per pid at a time.
    pub(crate) async fn pid_cwd(&self, pid: libc::pid_t) -> Result<Option<String>, Out> {
        self.run_keyed(Key::Pid(pid), move |fs| fs.pid_cwd(pid)).await
    }

    async fn run_keyed<T: Send + 'static>(
        &self,
        key: Key,
        op: impl FnOnce(&dyn PathFs) -> T + Send + 'static,
    ) -> Result<T, Out> {
        let deadline = Instant::now() + self.limit;
        let mut out_at = deadline;
        let (takeoff, landing) = loop {
            match self.keys.claim(&key, OnBusy::Wait, out_at) {
                Claim::Flight(takeoff, landing) => break (takeoff, landing),
                Claim::Out => return Err(Out),
                Claim::Wait(mut ended) => {
                    if tokio::time::timeout_at(deadline, ended.changed()).await.is_err() {
                        return Err(Out);
                    }
                    // Its own call has what is left of its limit: when it
                    // leaves that call sooner, the call is busy, not out.
                    out_at = Instant::now() + self.limit;
                }
            }
        };
        self.fly_apart(takeoff, op);
        Ok(landing.land(deadline).await?.expect("a gate call does not panic"))
    }

    fn fly_apart<T: Send + 'static>(&self, takeoff: Takeoff<T>, op: impl FnOnce(&dyn PathFs) -> T + Send + 'static) {
        let fs = self.fs.clone();
        tokio::task::spawn_blocking(move || takeoff.fly(&*fs, op));
    }

    /// True while an out key is `dir` or a file in it.
    pub(crate) fn is_out_dir(&self, dir: &Path) -> bool {
        let (busy, now) = (self.keys.busy.lock().expect("keys lock"), Instant::now());
        busy.iter().any(|(key, b)| b.is_out(now) && matches!(key, Key::Path(p) if p == dir || p.parent() == Some(dir)))
    }

    /// Each file as it is now, for a look: on one blocking thread, one after
    /// the other, since one thread each would cost a 300-doc switch five times
    /// as much. When they are not read within `limit`, the read in flight is
    /// left on its thread, and the files not started are read on a thread
    /// each, within one more `limit`. A path whose key is busy has no entry:
    /// it is not known, which is not `None` (gone).
    pub(crate) async fn stamps(&self, paths: impl IntoIterator<Item = PathBuf>) -> HashMap<PathBuf, Option<FileStamp>> {
        let deadline = Instant::now() + self.limit;
        let batch = Arc::new(Mutex::new(Batch { rest: paths.into_iter().collect(), landed: Vec::new() }));
        let reading = tokio::task::spawn_blocking({
            let (fs, keys, batch) = (self.fs.clone(), self.keys.clone(), batch.clone());
            move || read_each(&*fs, &keys, &batch, deadline)
        });
        // A thread that panicked has ended too.
        let _ = tokio::time::timeout_at(deadline, reading).await;
        // Both are taken under one lock: the thread starts no read after it.
        // Only the last read can be in flight: it is left.
        let (rest, landed) = {
            let mut batch = batch.lock().expect("batch lock");
            (batch.rest.drain(..).collect::<Vec<_>>(), std::mem::take(&mut batch.landed))
        };
        let mut now = HashMap::new();
        for (path, landing) in landed {
            if let Ok(Some(stamp)) = landing.land(Instant::now()).await {
                now.insert(path, stamp);
            }
        }
        now.extend(self.read_apart(rest).await);
        now
    }

    /// `paths`, each on a thread of its own, within one `limit`.
    async fn read_apart(&self, paths: Vec<PathBuf>) -> Vec<(PathBuf, Option<FileStamp>)> {
        let deadline = Instant::now() + self.limit;
        let mut landings = Vec::new();
        for path in paths {
            if let Claim::Flight(takeoff, landing) = self.keys.claim(&Key::Path(path.clone()), OnBusy::Skip, deadline) {
                let read = path.clone();
                self.fly_apart(takeoff, move |fs| fs.stamp(&read));
                landings.push((path, landing));
            }
        }
        let mut now = Vec::new();
        for (path, landing) in landings {
            if let Ok(Some(stamp)) = landing.land(deadline).await {
                now.push((path, stamp));
            }
        }
        now
    }
}

/// A look's paths not started yet, and the reads it started.
struct Batch {
    rest: VecDeque<PathBuf>,
    landed: Vec<(PathBuf, Landing<Option<FileStamp>>)>,
}

fn read_each(fs: &dyn PathFs, keys: &Arc<Keys>, batch: &Mutex<Batch>, out_at: Instant) {
    loop {
        // Both are taken under one lock (`stamps`).
        let (takeoff, path) = {
            let mut batch = batch.lock().expect("batch lock");
            let Some(path) = batch.rest.pop_front() else { return };
            let Claim::Flight(takeoff, landing) = keys.claim(&Key::Path(path.clone()), OnBusy::Skip, out_at) else {
                continue;
            };
            batch.landed.push((path.clone(), landing));
            (takeoff, path)
        };
        takeoff.fly(fs, |fs| fs.stamp(&path));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fixtures::*;

    fn stuck_reader() -> (PathGate, Arc<StuckFs>, std::sync::mpsc::Sender<()>) {
        let (fs, release) = stuck_fs();
        (PathGate::new(fs.clone(), LIMIT, Arc::new(|| {})), fs, release)
    }

    fn flight(keys: &Arc<Keys>, key: &Key) -> (Takeoff<()>, Landing<()>) {
        match keys.claim(key, OnBusy::Skip, Instant::now() + LIMIT) {
            Claim::Flight(takeoff, landing) => (takeoff, landing),
            _ => panic!("the key is busy"),
        }
    }

    // A caller whose limit came as its call returned may find a later call on
    // the key: that one is not its to leave.
    #[test]
    fn a_caller_leaves_its_own_call_and_no_later_one_on_the_key() {
        let keys = PathGate::new(Arc::new(RealFs), LIMIT, Arc::new(|| {})).keys;
        let key = Key::Path(PathBuf::from("/d/a.md"));
        let (first, first_landing) = flight(&keys, &key);
        drop(first);
        let (_second, second_landing) = flight(&keys, &key);
        let left = || keys.busy.lock().unwrap()[&key].left;

        assert!(!keys.leave(&key, first_landing.call), "the first call returned");
        assert!(!left(), "the second call is not left");
        assert!(keys.leave(&key, second_landing.call));
        assert!(left());
    }

    /// `RealFs`, whose stamp takes a while and which counts the most stamps
    /// that were in flight at once.
    #[derive(Default)]
    struct Overlaps {
        now: std::sync::atomic::AtomicU32,
        most: std::sync::atomic::AtomicU32,
    }

    impl PathFs for Overlaps {
        fn resolve(&self, raw: &Path) -> Result<(PathBuf, FileStamp), String> {
            RealFs.resolve(raw)
        }

        fn resolve_dir(&self, raw: &Path) -> Option<PathBuf> {
            RealFs.resolve_dir(raw)
        }

        fn stamp(&self, path: &Path) -> Option<FileStamp> {
            let now = self.now.fetch_add(1, Ordering::SeqCst) + 1;
            self.most.fetch_max(now, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(50));
            self.now.fetch_sub(1, Ordering::SeqCst);
            RealFs.stamp(path)
        }

        fn repo_of(&self, doc: &Path) -> Option<RepoInfo> {
            RealFs.repo_of(doc)
        }

        fn is_dir(&self, path: &Path) -> bool {
            RealFs.is_dir(path)
        }

        fn pid_cwd(&self, pid: libc::pid_t) -> Option<String> {
            RealFs.pid_cwd(pid)
        }
    }

    // Files that are read within the limit are read on one thread, one after
    // the other: one thread each would cost a large look much more.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_look_within_its_limit_reads_its_files_one_after_the_other() {
        let tmp = TmpDir::new("one-thread");
        let paths: Vec<PathBuf> = (0..3).map(|i| write_doc(tmp.0.join(format!("d/{i}.md")))).collect();
        let fs = Arc::new(Overlaps::default());
        let reader = PathGate::new(fs.clone(), Duration::from_secs(5), Arc::new(|| {}));

        let read = paths.clone();
        let now = answers(async move { reader.stamps(read).await }).await;

        assert_eq!(now, paths.iter().map(|p| (p.clone(), stamp(p))).collect());
        assert_eq!(fs.most.load(Ordering::SeqCst), 1);
    }

    // The doc that panics first, so the rest is read apart. It has no entry:
    // not known, which is not gone.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_stamp_that_panics_gives_its_doc_no_entry_and_the_rest_is_read() {
        let tmp = tmp_dir("stamp-panics-first");
        let (reader, stuck, _release) = stuck_reader();
        let paths: Vec<PathBuf> = ["a", "b", "c"].iter().map(|n| write_doc(tmp.join(format!("d/{n}.md")))).collect();
        stuck.panic_on(&paths[0]);

        let read = paths.clone();
        let now = answers(async move { reader.stamps(read).await }).await;
        let others = paths[1..].iter().map(|p| (p.clone(), stamp(p)));
        assert_eq!(now, HashMap::from_iter(others));

        let _ = std::fs::remove_dir_all(&tmp);
    }

    // In a look, the order of the docs is the order of a hash map: here the
    // stuck reads come first.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_reads_after_one_that_does_not_return_go_on() {
        let tmp = tmp_dir("stuck-first");
        let doc = write_doc(tmp.join("d/b.md"));
        let (reader, stuck, _release) = stuck_reader();
        stuck.hold(Call::Stamp, &tmp.join("gone"));

        let paths = vec![write_doc(tmp.join("gone/a.md")), write_doc(tmp.join("gone/b.md")), doc.clone()];
        let now = answers(async move { reader.stamps(paths).await }).await;
        assert_eq!(now, HashMap::from([(doc.clone(), stamp(&doc))]));

        let _ = std::fs::remove_dir_all(&tmp);
    }

    // A volume that is gone takes each of its docs: the batch waits one
    // limit on its first read, and the other three are read apart, within
    // one more limit.
    #[tokio::test]
    async fn a_look_waits_two_limits_at_most_for_all_its_stuck_reads() {
        let tmp = TmpDir::new("stuck-many");
        let docs: Vec<PathBuf> = (0..4).map(|i| write_doc(tmp.0.join(format!("gone/{i}.md")))).collect();
        let (reader, stuck, release) = stuck_reader();
        stuck.hold(Call::Stamp, &tmp.0.join("gone"));
        let paused = Paused::start([release]);

        let started = Instant::now();
        let look = tokio::spawn(async move { reader.stamps(docs).await });
        paused.until("the batch's held read", || stuck.held(Call::Stamp) == 1).await;
        paused.pass(LIMIT - MS).await;
        paused.stays("the batch waits on its held read", || stuck.held(Call::Stamp) == 1).await;
        // The batch's timer fires at the tick after LIMIT, and the one of the
        // read it then leaves at the tick after that (`ends_after`).
        paused.pass(3 * MS).await;
        paused.until("the held reads apart", || stuck.held(Call::Stamp) == 4).await;
        paused.ends_after(LIMIT, &look).await;

        // Only the test moved time: an auto-advance would show here.
        assert_eq!(started.elapsed(), 2 * LIMIT + 3 * MS);
        assert_eq!(look.await.unwrap(), HashMap::new());
    }

    // The second stuck read is on a thread of its own (`read_apart`), and the
    // next look must not start it again either.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn no_stuck_read_of_a_look_is_read_again_by_the_next() {
        let tmp = tmp_dir("stuck-apart");
        let docs: Vec<PathBuf> = (0..2).map(|i| write_doc(tmp.join(format!("gone/{i}.md")))).collect();
        let (reader, stuck, _release) = stuck_reader();
        let reader = Arc::new(reader);
        stuck.hold(Call::Stamp, &tmp.join("gone"));

        for _ in 0..2 {
            let (reader, docs) = (reader.clone(), docs.clone());
            answers(async move { reader.stamps(docs).await }).await;
        }
        assert_eq!(stuck.held(Call::Stamp), 2);

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
