use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

use crate::boards::FileStamp;
use crate::proc::{Facts, Pid};
use crate::reader::{PathFs, RealFs};

// Per-test unique temp dir (process id + counter avoids collisions across
// parallel test threads or reused PIDs).
pub(crate) fn tmp_dir(tag: &str) -> PathBuf {
    static N: AtomicU32 = AtomicU32::new(0);
    let n = N.fetch_add(1, Ordering::Relaxed);
    let d = std::env::temp_dir().join(format!("tarmac-state-{}-{}-{n}", std::process::id(), tag));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A `tmp_dir` that is removed when it is dropped, also when an assertion fails.
pub(crate) struct TmpDir(pub(crate) PathBuf);

impl TmpDir {
    pub(crate) fn new(tag: &str) -> Self {
        TmpDir(tmp_dir(tag))
    }
}

impl Drop for TmpDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[derive(Clone, Default)]
struct LogLines(Arc<std::sync::Mutex<Vec<u8>>>);

impl std::io::Write for LogLines {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// What `run` returns, and the lines it logs on this thread at the daemon's
/// default filter, `info` (main.rs).
pub(crate) fn logged<T>(run: impl FnOnce() -> T) -> (T, String) {
    let lines = LogLines::default();
    let writer = lines.clone();
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_max_level(tracing::Level::INFO)
        .with_writer(move || writer.clone())
        .finish();
    let value = tracing::subscriber::with_default(subscriber, run);
    let text = String::from_utf8_lossy(&lines.0.lock().unwrap()).into_owned();
    (value, text)
}

pub(crate) fn write_doc(path: PathBuf) -> PathBuf {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(&path, "doc").unwrap();
    path
}

pub(crate) const LIMIT: Duration = Duration::from_millis(500);

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub(crate) enum Call {
    Resolve,
    ResolveDir,
    Stamp,
    RepoOf,
    IsDir,
    PidCwd,
}

/// `RealFs`, whose calls that the test holds do not return until the
/// sender of `until_released` is dropped: a volume that is gone. It counts
/// every call of each method, and those it held. A `repo_of` that the
/// test names answers the repo the test names.
pub(crate) struct StuckFs {
    holds: std::sync::Mutex<Vec<(Call, PathBuf)>>,
    until_released: std::sync::Mutex<std::sync::mpsc::Receiver<()>>,
    /// Each method's calls on each path, and how many of them it held.
    counts: std::sync::Mutex<HashMap<(Call, PathBuf), (u32, u32)>>,
    repos: std::sync::Mutex<Vec<(PathBuf, String)>>,
    panics: std::sync::Mutex<Vec<PathBuf>>,
    /// The `pid_cwd` answers the test names, by pid, `None` for every pid.
    cwds: std::sync::Mutex<Vec<(Option<Pid>, Option<String>)>>,
    cwds_returned: AtomicU32,
    /// Calls that answer, as `RealFs` does, only after a delay.
    slows: std::sync::Mutex<Vec<(Call, PathBuf, Duration)>>,
}

impl StuckFs {
    /// Each later `call` on a path under `under` answers after `delay`: a
    /// slow volume that does answer.
    pub(crate) fn slow(&self, call: Call, under: &Path, delay: Duration) {
        self.slows.lock().unwrap().push((call, under.to_owned(), delay));
    }

    /// Each later `repo_of` of a doc in `dir` answers a repo `name` at
    /// `dir`, with no `.git` on disk.
    pub(crate) fn answer_repo(&self, dir: &Path, name: &str) {
        self.repos.lock().unwrap().push((dir.to_owned(), name.to_owned()));
    }

    /// Holds each later `call` on a path under `under`. A `pid_cwd` is
    /// held for every pid under `""`.
    pub(crate) fn hold(&self, call: Call, under: &Path) {
        self.holds.lock().unwrap().push((call, under.to_owned()));
    }

    /// Holds each later `pid_cwd` of `pid`.
    pub(crate) fn hold_pid(&self, pid: Pid) {
        self.hold(Call::PidCwd, &pid_path(pid));
    }

    /// Each later `pid_cwd` of `pid`, or of every pid for `None`, answers
    /// `cwd`. An answer for one pid comes before an answer for every pid.
    pub(crate) fn answer_cwd(&self, pid: Option<Pid>, cwd: Option<&str>) {
        self.cwds.lock().unwrap().push((pid, cwd.map(str::to_owned)));
    }

    /// The `pid_cwd` calls of `pid`.
    pub(crate) fn pid_cwd_calls(&self, pid: Pid) -> u32 {
        self.counts.lock().unwrap().get(&(Call::PidCwd, pid_path(pid))).map_or(0, |count| count.0)
    }

    /// The `pid_cwd` calls that returned.
    pub(crate) fn cwds_returned(&self) -> u32 {
        self.cwds_returned.load(Ordering::SeqCst)
    }

    /// Each later `stamp` of `path` panics.
    pub(crate) fn panic_on(&self, path: &Path) {
        self.panics.lock().unwrap().push(path.to_owned());
    }

    fn wait_if_held(&self, call: Call, path: &Path) {
        let held = self.holds.lock().unwrap().iter().any(|(c, under)| *c == call && path.starts_with(under));
        let mut counts = self.counts.lock().unwrap();
        let count = counts.entry((call, path.to_owned())).or_default();
        count.0 += 1;
        count.1 += u32::from(held);
        drop(counts);
        let slow =
            self.slows.lock().unwrap().iter().find(|(c, under, _)| *c == call && path.starts_with(under)).map(|s| s.2);
        if let Some(delay) = slow {
            std::thread::sleep(delay);
        }
        if held {
            let _ = self.until_released.lock().unwrap().recv();
        }
    }

    pub(crate) fn calls(&self, call: Call) -> u32 {
        self.counted(call).map(|count| count.0).sum()
    }

    pub(crate) fn held(&self, call: Call) -> u32 {
        self.counted(call).map(|count| count.1).sum()
    }

    fn counted(&self, call: Call) -> impl Iterator<Item = (u32, u32)> {
        let counts = self.counts.lock().unwrap();
        counts.iter().filter(|((c, _), _)| *c == call).map(|(_, count)| *count).collect::<Vec<_>>().into_iter()
    }
}

impl PathFs for StuckFs {
    fn resolve(&self, raw: &Path) -> Result<(PathBuf, FileStamp), String> {
        self.wait_if_held(Call::Resolve, raw);
        RealFs.resolve(raw)
    }

    fn resolve_dir(&self, raw: &Path) -> Option<PathBuf> {
        self.wait_if_held(Call::ResolveDir, raw);
        RealFs.resolve_dir(raw)
    }

    fn stamp(&self, path: &Path) -> Option<FileStamp> {
        self.wait_if_held(Call::Stamp, path);
        if self.panics.lock().unwrap().iter().any(|p| p == path) {
            panic!("the stamp of {} panics", path.display());
        }
        RealFs.stamp(path)
    }

    fn repo_of(&self, doc: &Path) -> Option<crate::docs::RepoInfo> {
        self.wait_if_held(Call::RepoOf, doc);
        let answer = self.repos.lock().unwrap().iter().find(|(dir, _)| doc.parent() == Some(dir)).cloned();
        let Some((dir, name)) = answer else { return RealFs.repo_of(doc) };
        let color = tarmac_protocol::repo_color_index(&name);
        Some(crate::docs::RepoInfo { name, root: dir.to_string_lossy().into_owned(), color })
    }
    fn is_dir(&self, path: &Path) -> bool {
        self.wait_if_held(Call::IsDir, path);
        RealFs.is_dir(path)
    }

    fn pid_cwd(&self, pid: libc::pid_t) -> Option<String> {
        self.wait_if_held(Call::PidCwd, &pid_path(pid));
        let answers = self.cwds.lock().unwrap().clone();
        let named = answers.iter().find(|(p, _)| *p == Some(pid)).or_else(|| answers.iter().find(|(p, _)| p.is_none()));
        let cwd = named.map_or_else(|| RealFs.pid_cwd(pid), |(_, cwd)| cwd.clone());
        self.cwds_returned.fetch_add(1, Ordering::SeqCst);
        cwd
    }
}

/// The path a hold of `pid_cwd` matches.
fn pid_path(pid: Pid) -> PathBuf {
    PathBuf::from(pid.to_string())
}

/// The test holds the sender to its end, a panic included: a runtime
/// waits for its blocking threads when it is dropped.
pub(crate) fn stuck_fs() -> (Arc<StuckFs>, std::sync::mpsc::Sender<()>) {
    let (release, until_released) = std::sync::mpsc::channel();
    let fs = Arc::new(StuckFs {
        holds: std::sync::Mutex::default(),
        until_released: std::sync::Mutex::new(until_released),
        counts: std::sync::Mutex::default(),
        repos: std::sync::Mutex::default(),
        panics: std::sync::Mutex::default(),
        cwds: std::sync::Mutex::default(),
        cwds_returned: AtomicU32::new(0),
        slows: std::sync::Mutex::default(),
    });
    (fs, release)
}

/// How long a paused test's thread may go without starting a step before
/// its watchdog fires.
const WATCHDOG_LIMIT: Duration = Duration::from_secs(10);

/// The most real time one step of a paused test waits for anything. It is
/// shorter than `WATCHDOG_LIMIT`, so a step that waits in vain fails as such.
const REAL_WAIT: Duration = Duration::from_secs(5);

/// How long in real time a paused test watches what must stay so.
const QUIET: Duration = Duration::from_millis(100);

/// The yields after each ms of paused time, so that the tasks a timer wakes
/// run before the clock moves on. The reader look test needs at least one
/// (it fails with none); the rest is margin for a longer chain of tasks.
const YIELDS_PER_MS: usize = 16;

pub(crate) const MS: Duration = Duration::from_millis(1);

/// When a look whose read is held ends: its batch's timer fires at the tick
/// after `LIMIT`, and the look leaves its read then (reader.rs's look test).
pub(crate) const LOOK_LIMIT: Duration = LIMIT.saturating_add(MS);

/// Owns the releases of the held calls: the sender of a `stuck_fs` or of a
/// held source, or a tuple of them. A held call made on the one thread of
/// a `current_thread` runtime blocks the test's own task, which then never
/// fails: when no step has started for `WATCHDOG_LIMIT` of real time, the
/// watchdog releases the held calls, and the test fails on its next check.
/// Its drop releases them at once.
struct Watchdog {
    kick: std::sync::mpsc::Sender<()>,
    fired: Arc<AtomicBool>,
}

impl Watchdog {
    fn arm(release: impl IntoIterator<Item = std::sync::mpsc::Sender<()>>) -> Self {
        let release: Vec<_> = release.into_iter().collect();
        let (kick, kicks) = std::sync::mpsc::channel::<()>();
        let fired = Arc::new(AtomicBool::new(false));
        let flag = fired.clone();
        std::thread::spawn(move || {
            let end = loop {
                match kicks.recv_timeout(WATCHDOG_LIMIT) {
                    Ok(()) => {}
                    Err(end) => break end,
                }
            };
            flag.store(end == std::sync::mpsc::RecvTimeoutError::Timeout, Ordering::SeqCst);
            drop(release);
        });
        Watchdog { kick, fired }
    }

    /// A step starts: the watchdog's limit starts again.
    fn kick(&self) {
        let _ = self.kick.send(());
    }

    fn check(&self) {
        assert!(
            !self.fired.load(Ordering::SeqCst),
            "the watchdog released the held calls after {WATCHDOG_LIMIT:?}: a held call blocked the runtime's thread"
        );
    }
}

/// A test on paused tokio time, which only the test moves, in steps that
/// wait in real time for what paused time cannot end.
pub(crate) struct Paused(Watchdog);

impl Paused {
    /// Pauses time, and hands `release`, what releases the held calls, to a
    /// watchdog.
    pub(crate) fn start(release: impl IntoIterator<Item = std::sync::mpsc::Sender<()>>) -> Self {
        tokio::time::pause();
        Paused(Watchdog::arm(release))
    }

    pub(crate) fn check(&self) {
        self.0.check();
    }

    /// Yields until `done`, within `REAL_WAIT`: paused time ends no wait, so
    /// only real time can bound one.
    pub(crate) async fn until(&self, what: &str, done: impl Fn() -> bool) {
        self.0.kick();
        let deadline = std::time::Instant::now() + REAL_WAIT;
        while !done() {
            self.check();
            assert!(std::time::Instant::now() < deadline, "{what} never happened");
            tokio::task::yield_now().await;
        }
        self.check();
    }

    /// Fails when `holds` turns false within `QUIET` of real time: what
    /// would turn it can be on a blocking thread, in real time.
    pub(crate) async fn stays(&self, what: &str, holds: impl Fn() -> bool) {
        self.0.kick();
        let quiet = std::time::Instant::now() + QUIET;
        while std::time::Instant::now() < quiet {
            self.check();
            assert!(holds(), "{what}: no longer so");
            tokio::task::yield_now().await;
        }
        self.check();
    }

    /// Moves time on by `by` one ms at a time, as a clock does, and lets
    /// each task its timers woke run: a timer set on the way fires in its
    /// own ms.
    pub(crate) async fn pass(&self, by: Duration) {
        self.0.kick();
        for _ in 0..by.as_millis() {
            tokio::time::advance(MS).await;
            for _ in 0..YIELDS_PER_MS {
                tokio::task::yield_now().await;
            }
        }
        self.check();
    }

    /// From now: `task` is not done 1 ms before `limit`, and is done 1 ms
    /// after it. A timer fires at the runtime's first ms tick at or after
    /// its deadline, and a clock paused mid-run is between two ticks: up to
    /// 1 ms late.
    pub(crate) async fn ends_after<T>(&self, limit: Duration, task: &tokio::task::JoinHandle<T>) {
        self.pass(limit - MS).await;
        self.stays(&format!("not done before {limit:?}"), || !task.is_finished()).await;
        self.pass(2 * MS).await;
        self.until("the end", || task.is_finished()).await;
    }

    /// Runs `op` to its end while paused time stays where it is: a wait on a
    /// deadline never ends, and fails as one.
    pub(crate) async fn at_once<T: Send + 'static>(&self, op: impl Future<Output = T> + Send + 'static) -> T {
        let task = tokio::spawn(op);
        self.until("the end at once", || task.is_finished()).await;
        task.await.unwrap()
    }

    /// Runs `op`, and `ends_after` its `limit` from when `in_flight` holds.
    pub(crate) async fn ends_at<T: Send + 'static>(
        &self,
        limit: Duration,
        in_flight: impl Fn() -> bool,
        op: impl Future<Output = T> + Send + 'static,
    ) -> T {
        let started = tokio::time::Instant::now();
        let task = tokio::spawn(op);
        self.until("the held calls", in_flight).await;
        self.ends_after(limit, &task).await;
        // Only the test moved time: an auto-advance would show here.
        assert_eq!(started.elapsed(), limit + MS);
        task.await.unwrap()
    }
}

/// Runs `look` on a task of its own: a read that blocks the test's task
/// would block the timer that ends the wait too.
pub(crate) async fn answers<T: Send + 'static>(look: impl Future<Output = T> + Send + 'static) -> T {
    within(tokio::spawn(look)).await
}

pub(crate) async fn within<T>(task: tokio::task::JoinHandle<T>) -> T {
    tokio::time::timeout(Duration::from_secs(2), task).await.expect("an answer").unwrap()
}

pub(crate) const S: Pid = 100;
pub(crate) const L: Pid = 700;

pub(crate) fn facts(pairs: &[(Pid, Facts)]) -> impl Fn(Pid) -> Facts + use<> {
    let pairs = pairs.to_vec();
    move |pid| pairs.iter().find(|(p, _)| *p == pid).map_or(Facts::Gone, |(_, f)| *f)
}

pub(crate) fn live(started: u64) -> Facts {
    Facts::Live { ppid: 1, started }
}
