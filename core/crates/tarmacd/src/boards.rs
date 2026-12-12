//! The pure board model: boards, their registries and the frames built from
//! them. No I/O, no locks — `Daemon` holds a `Boards` behind one mutex.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use tarmac_protocol::{BoardMeta, BoardViewport, DocEntry, Msg, TermRecord, Tile};

pub(crate) struct DocInfo {
    pub via: String,
    pub read: bool,
    pub repo: Option<String>,
    pub repo_root: Option<String>,
    pub repo_color: Option<u8>,
    pub last_changed_ms: Option<u64>,
    /// The file as the daemon last saw it for this board; `None` when there
    /// was no file to read. In memory only. A change is a file that differs
    /// from this (`Registry::take_changes`).
    pub seen: Option<FileStamp>,
    /// The `file_event` of the last change reached no app: none was connected,
    /// or it went away. In memory only. The next look tells it
    /// (`Registry::take_untold`).
    pub untold: bool,
    /// Restored, and its file not read yet. In memory only. Its first reading
    /// is taken as it is, with no change (`Registry::take_first_readings`), as a
    /// restart takes each file.
    pub unread: bool,
    pub last_opened_ms: u64,
    /// The term that opened this doc; `None` when opened without a `TARMAC_TERM_ID`.
    pub term_id: Option<String>,
    /// The data file the doc reads (`data_file`). In memory only.
    pub data: Option<DataRead>,
}

/// A doc's data registration: the file it reads, and what that counts.
pub(crate) struct DataRead {
    pub file: PathBuf,
    pub dir: DataDir,
}

/// What a doc's data registration counts (2611.0005), so that the count is
/// given back for the directory it was taken for.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum DataDir {
    /// Nothing: no file, a file in the doc's own directory, which the doc
    /// counts, or a directory that leads out of the doc's tree.
    Uncounted,
    /// This directory, counted and watched.
    Counted(PathBuf),
    /// A directory that could not be resolved or watched, or a name that was
    /// held, took no count, and was found no longer held (another connection
    /// took the app's place meanwhile): it is tried again at a wake of the
    /// file system and at a `data_file` that names the file again.
    Wanted,
}

/// What the daemon reads of a doc's file to know that it changed. The length
/// and the inode are there for a change that keeps the mtime: a writer that
/// puts the mtime back, two writes in one tick of a coarse clock, a save that
/// replaces the file by one of the same length.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) struct FileStamp {
    pub mtime: SystemTime,
    pub len: u64,
    pub inode: u64,
}

impl DocInfo {
    /// Takes the file as it is: what was seen, the time of its change, and
    /// nothing left to tell. Returns that time in ms.
    fn see(&mut self, stamp: FileStamp) -> u64 {
        self.seen = Some(stamp);
        self.untold = false;
        self.unread = false;
        let ms = epoch_ms(stamp.mtime);
        self.last_changed_ms = Some(ms);
        ms
    }

    /// Takes the first reading of an unread doc, with no change.
    fn take_first_reading(&mut self, stamp: Option<FileStamp>) {
        if std::mem::take(&mut self.unread) {
            self.seen = stamp;
        }
    }

    /// It reads `data` already, with its directory settled: naming it again
    /// counts nothing.
    pub(crate) fn holds(&self, data: Option<&Path>) -> bool {
        match &self.data {
            Some(read) => Some(read.file.as_path()) == data && read.dir != DataDir::Wanted,
            None => data.is_none(),
        }
    }
}

/// What `data` counts, to be given back: nothing for no file.
fn counted(data: Option<DataRead>) -> DataDir {
    data.map_or(DataDir::Uncounted, |read| read.dir)
}

/// `t` in ms since the epoch; 0 for a time before it or past `u64` ms, which
/// a file's mtime can be.
pub(crate) fn epoch_ms(t: SystemTime) -> u64 {
    t.duration_since(UNIX_EPOCH).ok().and_then(|d| u64::try_from(d.as_millis()).ok()).unwrap_or(0)
}

pub(crate) fn term_tile() -> Tile {
    Tile { kind: "term".into(), ..Default::default() }
}

pub(crate) struct Registry {
    pub docs: HashMap<PathBuf, DocInfo>,
    /// A new doc appends and a re-open never moves one; a layout snapshot reorders.
    pub dock: Vec<PathBuf>,
    pub tiles: Vec<Tile>,
    /// `None` until the app sends one in a layout snapshot.
    pub board: Option<BoardViewport>,
    /// Each data file as the daemon last saw it for this board, one for a path
    /// that several docs read. In memory only. The docs' `data` say which
    /// paths are read; an entry for a path that none reads is never looked up.
    data_seen: HashMap<PathBuf, Option<FileStamp>>,
    /// Each terminal's record, kept across a `Layout`, which replaces only
    /// the tiles.
    pub term_records: BTreeMap<String, TermRecord>,
}

impl Registry {
    pub(crate) fn empty() -> Self {
        Registry {
            docs: HashMap::new(),
            dock: Vec::new(),
            tiles: vec![term_tile()],
            board: None,
            data_seen: HashMap::new(),
            term_records: BTreeMap::new(),
        }
    }

    pub(crate) fn entry(&self, path: &Path) -> Option<DocEntry> {
        let info = self.docs.get(path)?;
        Some(DocEntry {
            path: path.to_string_lossy().into_owned(),
            via: info.via.clone(),
            repo: info.repo.clone(),
            repo_root: info.repo_root.clone(),
            repo_color: info.repo_color,
            read: info.read,
            last_changed_ms: info.last_changed_ms,
            last_opened_ms: Some(info.last_opened_ms),
            term_id: info.term_id.clone(),
        })
    }

    pub(crate) fn dock_entries(&self) -> Vec<DocEntry> {
        self.dock.iter().filter_map(|p| self.entry(p)).collect()
    }

    /// Marks a known doc read; false when the path is unknown.
    pub(crate) fn mark_read(&mut self, path: &Path) -> bool {
        self.docs.get_mut(path).map(|info| info.read = true).is_some()
    }

    /// Merge per docs/protocol.md "layout": paths not in the registry are
    /// dropped; registered docs missing from the snapshot keep their previous
    /// relative order, appended at the end. The board viewport is last-writer-wins:
    /// a snapshot omitting it leaves the stored one untouched.
    pub(crate) fn apply_layout(&mut self, dock: Vec<String>, tiles: Vec<Tile>, board: Option<BoardViewport>) {
        let mut seen: HashSet<PathBuf> = HashSet::new();
        let mut order: Vec<PathBuf> = Vec::new();
        for p in dock {
            let p = PathBuf::from(p);
            if self.docs.contains_key(&p) && seen.insert(p.clone()) {
                order.push(p);
            }
        }
        for p in std::mem::take(&mut self.dock) {
            if seen.insert(p.clone()) {
                order.push(p);
            }
        }
        self.dock = order;
        self.set_tiles(tiles);
        if board.is_some() {
            self.board = board;
        }
    }

    /// Takes `now` as each file at this moment and returns the docs whose file
    /// differs from what was seen, with the file's mtime in ms. "Differs", not
    /// "is newer": a file put back from a backup is a change, and one with an
    /// mtime in the future is not. A file that is gone is taken and not
    /// returned, so it is a change when it is back. The first reading of an
    /// unread doc is taken and not returned.
    pub(crate) fn take_changes(&mut self, now: &HashMap<PathBuf, Option<FileStamp>>) -> Vec<(PathBuf, u64)> {
        self.take_first_readings(now);
        let mut changes = Vec::new();
        for (path, stamp) in now {
            let Some(info) = self.docs.get_mut(path) else { continue };
            if info.seen == *stamp {
                continue;
            }
            if let Some(stamp) = stamp {
                changes.push((path.clone(), info.see(*stamp)));
            } else {
                // A file that is gone is not told, also when its last change
                // was held.
                info.seen = None;
                info.untold = false;
            }
        }
        changes
    }

    /// The first reading of each unread doc in `now`, with no change.
    pub(crate) fn take_first_readings(&mut self, now: &HashMap<PathBuf, Option<FileStamp>>) {
        for (path, stamp) in now {
            if let Some(info) = self.docs.get_mut(path) {
                info.take_first_reading(*stamp);
            }
        }
    }

    /// `doc_refresh`: takes the file as seen whether or not it differs, and
    /// returns its mtime in ms. `None`, with nothing taken, for an unknown
    /// path or no file: a file that is gone emits nothing until it is back.
    pub(crate) fn refresh(&mut self, path: &Path, stamp: Option<FileStamp>) -> Option<u64> {
        Some(self.docs.get_mut(path)?.see(stamp?))
    }

    /// `data_file`: the doc `doc` reads `data`, or no file. A file named
    /// again is seen anew, so that a board in the background reports it at
    /// its switch, and keeps what it counted. Returns what is no longer held,
    /// for its count to be given back: the registration's before, or what
    /// `data` counts for a file named again. `Err` with what `data` counts,
    /// and nothing recorded, for an unknown doc.
    pub(crate) fn set_data(&mut self, doc: &Path, data: Option<DataRead>) -> Result<DataDir, DataDir> {
        let Some(info) = self.docs.get_mut(doc) else { return Err(counted(data)) };
        if let Some(read) = &data {
            self.data_seen.remove(&read.file);
        }
        if info.holds(data.as_ref().map(|read| read.file.as_path())) {
            return Ok(counted(data));
        }
        let before = std::mem::replace(&mut info.data, data);
        self.forget_unread_data();
        Ok(counted(before))
    }

    /// Takes `dir` for the data file `data` of `doc` when that registration
    /// still wants its directory, and returns what is not held: `dir` when
    /// the registration was replaced, cleared or dropped meanwhile.
    pub(crate) fn settle_wanted(&mut self, doc: &Path, data: &Path, dir: DataDir) -> DataDir {
        match self.docs.get_mut(doc).and_then(|info| info.data.as_mut()) {
            Some(read) if read.file == data && read.dir == DataDir::Wanted => {
                read.dir = dir;
                DataDir::Uncounted
            }
            _ => dir,
        }
    }

    /// Drops what was seen of a data file that no doc reads any more.
    fn forget_unread_data(&mut self) {
        let read: HashSet<&PathBuf> = self.docs.values().filter_map(|info| Some(&info.data.as_ref()?.file)).collect();
        self.data_seen.retain(|path, _| read.contains(path));
    }

    /// The data file of each doc that reads one.
    fn data_paths(&self) -> impl Iterator<Item = &PathBuf> {
        self.docs.values().filter_map(|info| Some(&info.data.as_ref()?.file))
    }

    /// The paths a look reads for this board: each doc's file and each data file.
    pub(crate) fn watched_paths(&self) -> impl Iterator<Item = &PathBuf> {
        self.docs.keys().chain(self.data_paths())
    }

    /// Takes `stamp` as the data file `path`, for each doc that reads it, and
    /// returns its mtime in ms. `None` for no file.
    pub(crate) fn see_data(&mut self, path: &Path, stamp: Option<FileStamp>) -> Option<u64> {
        self.data_seen.insert(path.to_owned(), stamp);
        stamp.map(|stamp| epoch_ms(stamp.mtime))
    }

    /// The data files in `now` that differ from what was seen, one for each
    /// path, with the file's mtime in ms. Each is taken as seen. A file that is
    /// gone is taken and not returned, as in `take_changes`.
    pub(crate) fn take_data_changes(&mut self, now: &HashMap<PathBuf, Option<FileStamp>>) -> Vec<(PathBuf, u64)> {
        let mut changes = Vec::new();
        for path in self.docs.values().filter_map(|info| Some(&info.data.as_ref()?.file)) {
            let Some(&stamp) = now.get(path) else { continue };
            if self.data_seen.get(path).copied().flatten() == stamp {
                continue;
            }
            self.data_seen.insert(path.clone(), stamp);
            if let Some(stamp) = stamp {
                changes.push((path.clone(), epoch_ms(stamp.mtime)));
            }
        }
        changes
    }

    /// The `file_event` for `path` reached no app.
    fn hold(&mut self, path: &Path) {
        if let Some(info) = self.docs.get_mut(path) {
            info.untold = true;
        }
    }

    /// The docs whose last change reached no app, with its time. They count as
    /// told from here on; the caller holds one again when it cannot send it.
    pub(crate) fn take_untold(&mut self) -> Vec<(PathBuf, u64)> {
        let mut untold = Vec::new();
        for (path, info) in &mut self.docs {
            if let (true, Some(ms)) = (std::mem::take(&mut info.untold), info.last_changed_ms) {
                untold.push((path.clone(), ms));
            }
        }
        untold
    }

    /// Drops the data registration of every doc, and returns what each
    /// counted.
    fn drop_data(&mut self) -> Vec<DataDir> {
        self.data_seen.clear();
        self.docs.values_mut().filter_map(|info| Some(info.data.take()?.dir)).collect()
    }

    /// The doc that was closed; `None` when the path is unknown.
    pub(crate) fn close_doc(&mut self, path: &Path) -> Option<DocInfo> {
        let closed = self.docs.remove(path)?;
        self.dock.retain(|p| p != path);
        self.forget_unread_data();
        Some(closed)
    }

    pub(crate) fn set_tiles(&mut self, tiles: Vec<Tile>) {
        let mut kept: Vec<Tile> = Vec::new();
        // Each terminal tile keeps a distinct term_id so N terminal cards persist
        // distinct positions; a `None` term_id is the legacy single-terminal slot,
        // kept once. Duplicate ids are dropped.
        let mut seen_terms: HashSet<Option<String>> = HashSet::new();
        for t in tiles {
            match t.kind.as_str() {
                "term" => {
                    if seen_terms.insert(t.term_id.clone()) {
                        kept.push(t);
                    }
                }
                "doc" if t.path.as_deref().is_some_and(|p| self.docs.contains_key(Path::new(p))) => {
                    kept.push(t);
                }
                // A kind from a newer protocol: skip the tile, keep the rest.
                _ => {}
            }
        }
        // A term-less layout gets the default terminal so a board is never term-less.
        if seen_terms.is_empty() {
            kept.insert(0, term_tile());
        }
        self.tiles = kept;
    }
}

pub(crate) type BoardId = String;
pub(crate) const DEFAULT_BOARD_ID: &str = "board-0";

pub(crate) struct Board {
    pub id: BoardId,
    /// User-given display name; the switcher falls back to the id.
    pub name: Option<String>,
    pub registry: Registry,
}

impl Board {
    pub(crate) fn new(id: impl Into<BoardId>, registry: Registry) -> Self {
        Board { id: id.into(), name: None, registry }
    }
}

/// A data registration whose directory is wanted: its board, its doc and its
/// file.
pub(crate) struct WantedData {
    pub board: BoardId,
    pub doc: PathBuf,
    pub file: PathBuf,
}

/// The boards in display order plus the active one — never empty, and `active`
/// always names a live board.
pub(crate) struct Boards {
    boards: Vec<Board>,
    active: BoardId,
}

impl Boards {
    pub(crate) fn single() -> Self {
        Boards { boards: vec![Board::new(DEFAULT_BOARD_ID, Registry::empty())], active: DEFAULT_BOARD_ID.into() }
    }

    /// An `active` that names no board falls back to the first board.
    pub(crate) fn from_boards(boards: Vec<Board>, active: BoardId) -> Self {
        if boards.is_empty() {
            return Boards::single();
        }
        let active = if boards.iter().any(|b| b.id == active) { active } else { boards[0].id.clone() };
        Boards { boards, active }
    }

    fn index_of(&self, id: &str) -> Option<usize> {
        self.boards.iter().position(|b| b.id == id)
    }

    pub(crate) fn active_id(&self) -> &str {
        &self.active
    }

    fn active_board(&self) -> &Board {
        &self.boards[self.index_of(&self.active).expect("active board present")]
    }

    pub(crate) fn active_registry(&self) -> &Registry {
        &self.active_board().registry
    }

    pub(crate) fn active_registry_mut(&mut self) -> &mut Registry {
        self.registry_mut(None)
    }

    /// The registry of board `id`; `None` or an unknown id falls back to the active board.
    pub(crate) fn registry_mut(&mut self, id: Option<&str>) -> &mut Registry {
        let idx =
            id.and_then(|id| self.index_of(id)).or_else(|| self.index_of(&self.active)).expect("active board present");
        &mut self.boards[idx].registry
    }

    /// `Registry::apply_layout` on board `id`, or on the active board when the
    /// frame names none. False, with nothing changed, for an unknown id: the
    /// active board is not the one that layout describes (#383).
    pub(crate) fn apply_layout(
        &mut self,
        id: Option<&str>,
        dock: Vec<String>,
        tiles: Vec<Tile>,
        board: Option<BoardViewport>,
    ) -> bool {
        let registry = match id {
            Some(id) => self.known_registry_mut(id),
            None => Some(self.active_registry_mut()),
        };
        registry.map(|registry| registry.apply_layout(dock, tiles, board)).is_some()
    }

    /// The registry of board `id`, with no fall-back: `None` for an unknown id.
    pub(crate) fn known_registry(&self, id: &str) -> Option<&Registry> {
        Some(&self.boards[self.index_of(id)?].registry)
    }

    /// `known_registry`, to change.
    pub(crate) fn known_registry_mut(&mut self, id: &str) -> Option<&mut Registry> {
        let idx = self.index_of(id)?;
        Some(&mut self.boards[idx].registry)
    }

    pub(crate) fn iter(&self) -> impl Iterator<Item = &Board> {
        self.boards.iter()
    }

    pub(crate) fn registries_mut(&mut self) -> impl Iterator<Item = &mut Registry> {
        self.boards.iter_mut().map(|b| &mut b.registry)
    }

    /// `Registry::take_first_readings` on every board.
    pub(crate) fn take_first_readings(&mut self, now: &HashMap<PathBuf, Option<FileStamp>>) {
        for reg in self.registries_mut() {
            reg.take_first_readings(now);
        }
    }

    /// Holds the doc of board `id` (`Registry::hold`). Nothing for a board that
    /// is gone: the change was that board's, and not the active board's.
    pub(crate) fn hold(&mut self, id: &str, path: &Path) {
        if let Some(idx) = self.index_of(id) {
            self.boards[idx].registry.hold(path);
        }
    }

    /// The path of each unread doc, of every board.
    pub(crate) fn unread_doc_paths(&self) -> impl Iterator<Item = &PathBuf> {
        self.boards.iter().flat_map(|b| b.registry.docs.iter().filter(|(_, info)| info.unread).map(|(path, _)| path))
    }

    /// The path of each registered doc, of every board.
    pub(crate) fn doc_paths(&self) -> HashSet<PathBuf> {
        self.boards.iter().flat_map(|b| b.registry.docs.keys().cloned()).collect()
    }

    /// The key of the doc `path` on any board, as the key is written.
    pub(crate) fn doc_key(&self, path: &Path) -> Option<&PathBuf> {
        self.boards.iter().find_map(|b| b.registry.docs.get_key_value(path)).map(|(key, _)| key)
    }

    /// The boards that hold the doc `key`: the active board first when it
    /// does, then the others in display order.
    pub(crate) fn holders(&self, key: &Path) -> Vec<BoardId> {
        let holding = self.boards.iter().filter(|b| b.registry.docs.contains_key(key));
        let (active, others): (Vec<_>, Vec<_>) = holding.partition(|b| b.id == self.active);
        active.into_iter().chain(others).map(|b| b.id.clone()).collect()
    }

    /// `Registry::drop_data` on every board.
    pub(crate) fn drop_data(&mut self) -> Vec<DataDir> {
        self.registries_mut().flat_map(Registry::drop_data).collect()
    }

    /// Each data registration of every board whose directory is wanted.
    pub(crate) fn wanted_data(&self) -> Vec<WantedData> {
        let mut wanted = Vec::new();
        for board in &self.boards {
            for (doc, info) in &board.registry.docs {
                if let Some(DataRead { file, dir: DataDir::Wanted }) = &info.data {
                    wanted.push(WantedData { board: board.id.clone(), doc: doc.clone(), file: file.clone() });
                }
            }
        }
        wanted
    }

    /// `Registry::watched_paths` of every board.
    pub(crate) fn watched_paths(&self) -> HashSet<PathBuf> {
        self.boards.iter().flat_map(|b| b.registry.watched_paths().cloned()).collect()
    }

    pub(crate) fn contains(&self, id: &str) -> bool {
        self.index_of(id).is_some()
    }

    /// Each board's identity plus its live-pty count, taken from `live` (the
    /// terms live on `Daemon`, not here); a board missing from the map has none.
    pub(crate) fn board_list_msg(&self, live: &HashMap<BoardId, Vec<String>>) -> Msg {
        Msg::BoardList {
            boards: self
                .boards
                .iter()
                .map(|b| BoardMeta {
                    board_id: b.id.clone(),
                    name: b.name.clone(),
                    #[expect(
                        clippy::cast_possible_truncation,
                        reason = "each live term holds a pty fd: kern.maxfilesperproc is an int"
                    )]
                    running: Some(live.get(&b.id).map_or(0, |terms| terms.len() as u32)),
                })
                .collect(),
            active: self.active.clone(),
        }
    }

    /// The active board's restore, stamped with its id so the app binds it
    /// unambiguously across rapid switches, and with the daemon-owned shells the
    /// app re-binds to instead of cold-spawning.
    pub(crate) fn active_restore_msg(&self, live_terms: Vec<String>) -> Msg {
        let board = self.active_board();
        Msg::Restore {
            docs: board.registry.dock_entries(),
            tiles: board.registry.tiles.clone(),
            board: board.registry.board.clone(),
            board_id: Some(board.id.clone()),
            live_terms,
            term_records: board.registry.term_records.clone(),
        }
    }

    /// Deletes the record of `term_id` from whichever board holds it. False
    /// when none does.
    pub(crate) fn forget_term(&mut self, term_id: &str) -> bool {
        for reg in self.registries_mut() {
            if reg.term_records.remove(term_id).is_some() {
                return true;
            }
        }
        false
    }

    /// The record of `term_id` on whichever board holds it.
    pub(crate) fn record_mut(&mut self, term_id: &str) -> Option<&mut TermRecord> {
        self.registries_mut().find_map(|reg| reg.term_records.get_mut(term_id))
    }

    /// False (no-op) if no such board.
    pub(crate) fn set_active(&mut self, id: &str) -> bool {
        if self.contains(id) {
            self.active = id.to_string();
            true
        } else {
            false
        }
    }

    /// Mint `board-N` (N one past the max existing index), make it active and
    /// return its id.
    pub(crate) fn create(&mut self) -> BoardId {
        let next = self
            .boards
            .iter()
            .filter_map(|b| b.id.strip_prefix("board-").and_then(|s| s.parse::<usize>().ok()))
            .max()
            .map_or(self.boards.len(), |m| m + 1);
        let id = format!("board-{next}");
        self.boards.push(Board::new(id.clone(), Registry::empty()));
        self.active = id.clone();
        id
    }

    /// `None` clears the name back to the id fallback. False (no-op) if no such board.
    pub(crate) fn rename(&mut self, id: &str, name: Option<String>) -> bool {
        match self.boards.iter_mut().find(|b| b.id == id) {
            Some(b) => {
                b.name = name;
                true
            }
            None => false,
        }
    }

    /// Returns the removed board. Refused (`None`) for the last board or an
    /// unknown id. Deleting the active board activates the board now at its
    /// index (clamped to the new last).
    pub(crate) fn delete(&mut self, id: &str) -> Option<Board> {
        if self.boards.len() <= 1 {
            return None;
        }
        let idx = self.index_of(id)?;
        let was_active = self.active == id;
        let board = self.boards.remove(idx);
        if was_active {
            let new_idx = idx.min(self.boards.len() - 1);
            self.active = self.boards[new_idx].id.clone();
        }
        Some(board)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn term(id: Option<&str>) -> Tile {
        Tile { kind: "term".into(), term_id: id.map(str::to_string), ..term_tile() }
    }

    fn terms_kept(r: &Registry) -> Vec<Option<String>> {
        r.tiles.iter().filter(|t| t.kind == "term").map(|t| t.term_id.clone()).collect()
    }

    #[test]
    fn a_time_is_milliseconds_since_the_epoch_or_zero() {
        assert_eq!(epoch_ms(UNIX_EPOCH + Duration::from_millis(1_700_000_000_123)), 1_700_000_000_123);
        assert_eq!(epoch_ms(UNIX_EPOCH + Duration::from_millis(u64::MAX)), u64::MAX);
        assert_eq!(epoch_ms(UNIX_EPOCH - Duration::from_millis(1)), 0, "before the epoch");
        let past = UNIX_EPOCH + Duration::from_millis(u64::MAX) + Duration::from_millis(2);
        assert_eq!(epoch_ms(past), 0, "past u64 milliseconds, not a wrapped number");
    }

    /// 2612.0002 "Mtime in ms matches the daemon rule": the app's `FileMtimeMs` gives the same.
    #[test]
    fn mtime_in_ms_matches_the_daemon_rule() {
        assert_eq!(epoch_ms(UNIX_EPOCH + Duration::new(1_700_000_000, 123_999_000)), 1_700_000_000_123);
        assert_eq!(epoch_ms(UNIX_EPOCH - Duration::from_micros(500)), 0, "0.0005 s before 1970");
        let past = UNIX_EPOCH + Duration::from_secs(u64::MAX / 1000 + 1);
        assert_eq!(epoch_ms(past), 0, "past the u64 ms limit");
    }

    #[test]
    fn set_tiles_keeps_distinct_term_ids() {
        let mut r = Registry::empty();
        r.set_tiles(vec![term(Some("t1")), term(Some("t2"))]);
        assert_eq!(terms_kept(&r), vec![Some("t1".into()), Some("t2".into())]);
    }

    #[test]
    fn set_tiles_drops_duplicate_term_id() {
        let mut r = Registry::empty();
        r.set_tiles(vec![term(Some("t1")), term(Some("t1"))]);
        assert_eq!(terms_kept(&r), vec![Some("t1".into())]);
    }

    // A legacy single-terminal layout (term tile, no term_id) keeps exactly one
    // None-keyed slot.
    #[test]
    fn set_tiles_keeps_one_legacy_none_term() {
        let mut r = Registry::empty();
        r.set_tiles(vec![term(None), term(None)]);
        assert_eq!(terms_kept(&r), vec![None]);
    }

    #[test]
    fn set_tiles_empty_inserts_default_terminal() {
        let mut r = Registry::empty();
        r.set_tiles(vec![]);
        assert_eq!(r.tiles, vec![term_tile()]);
    }

    /// 2611.0024 "Daemon set tiles keeps sidebar keys".
    #[test]
    fn set_tiles_keeps_a_doc_tiles_sidebar_keys() {
        let mut r = Registry::empty();
        r.docs.insert(PathBuf::from("/d/a.md"), doc_info());
        let doc = Tile {
            kind: "doc".into(),
            path: Some("/d/a.md".into()),
            sidebar_w: Some(300.5),
            sidebar_open: Some(false),
            ..Default::default()
        };
        r.set_tiles(vec![term(Some("t1")), doc.clone()]);
        assert_eq!(r.tiles.iter().find(|t| t.kind == "doc"), Some(&doc));
    }

    #[test]
    fn layout_without_a_viewport_keeps_the_stored_one() {
        let mut r = Registry::empty();
        let viewport = BoardViewport { zoom: 1.5, cx: 120.0, cy: -40.0 };
        r.apply_layout(vec![], vec![term_tile()], Some(viewport.clone()));
        r.apply_layout(vec![], vec![term_tile()], None);
        assert_eq!(r.board, Some(viewport));
    }

    fn name_of<'a>(boards: &'a Boards, id: &str) -> Option<&'a str> {
        boards.iter().find(|b| b.id == id).and_then(|b| b.name.as_deref())
    }

    #[test]
    fn rename_sets_and_clears_name() {
        let mut boards = Boards::single();
        assert!(boards.rename("board-0", Some("infra".into())));
        assert_eq!(name_of(&boards, "board-0"), Some("infra"));
        assert!(boards.rename("board-0", None));
        assert_eq!(name_of(&boards, "board-0"), None);
        assert!(!boards.rename("board-404", Some("x".into())));
    }

    #[test]
    fn delete_refuses_last_board() {
        let mut boards = Boards::single();
        assert!(boards.delete("board-0").is_none(), "the last board can't be deleted");
        assert_eq!(boards.iter().count(), 1, "board-0 is still present");
        assert_eq!(boards.active_id(), "board-0");
    }

    #[test]
    fn delete_non_active_keeps_active() {
        let mut boards = Boards::single();
        boards.create(); // board-1, now active
        boards.set_active("board-0");
        assert!(boards.delete("board-1").is_some());
        let ids: Vec<&str> = boards.iter().map(|b| b.id.as_str()).collect();
        assert_eq!(ids, vec!["board-0"]);
        assert_eq!(boards.active_id(), "board-0", "active is untouched by a non-active delete");
    }

    #[test]
    fn delete_active_board_fixes_active() {
        let mut boards = Boards::single();
        boards.create(); // board-1, active
        assert_eq!(boards.active_id(), "board-1");
        assert!(boards.delete("board-1").is_some());
        // active falls back to the board now at the deleted index (board-0).
        assert_eq!(boards.active_id(), "board-0");
        assert_eq!(boards.iter().count(), 1);
    }

    #[test]
    fn delete_unknown_id_is_noop() {
        let mut boards = Boards::single();
        boards.create(); // board-1
        assert!(boards.delete("board-404").is_none());
        assert_eq!(boards.iter().count(), 2);
    }

    /// Boards `board-0` to `board-2`, `active`, with the doc `/d/a.md` on `holding`.
    fn boards_holding(holding: &[&str], active: &str) -> Boards {
        let board = |id: &str| {
            let mut registry = Registry::empty();
            if holding.contains(&id) {
                registry.docs.insert(PathBuf::from("/d/a.md"), doc_info());
            }
            Board::new(id, registry)
        };
        Boards::from_boards(vec![board("board-0"), board("board-1"), board("board-2")], active.into())
    }

    // 2612.0002 "Daemon lists the doc's boards active first".
    #[test]
    fn the_holders_of_a_doc_are_the_active_board_first_then_the_others_in_display_order() {
        let key = Path::new("/d/a.md");
        assert_eq!(boards_holding(&["board-1", "board-2"], "board-2").holders(key), ["board-2", "board-1"]);
        assert_eq!(boards_holding(&["board-0", "board-1"], "board-2").holders(key), ["board-0", "board-1"]);
        assert_eq!(boards_holding(&["board-0", "board-2"], "board-1").holders(key), ["board-0", "board-2"]);
        assert!(boards_holding(&[], "board-0").holders(key).is_empty());
    }

    fn doc_info() -> DocInfo {
        DocInfo {
            via: "t".into(),
            read: false,
            repo: None,
            repo_root: None,
            repo_color: None,
            last_changed_ms: None,
            seen: None,
            untold: false,
            unread: false,
            last_opened_ms: 0,
            term_id: None,
            data: None,
        }
    }

    /// A read of `file` that counts nothing.
    fn uncounted(file: impl Into<PathBuf>) -> Option<DataRead> {
        Some(DataRead { file: file.into(), dir: DataDir::Uncounted })
    }

    // `Path` equality takes `/./`, `//` and a trailing `/` for the key, and the
    // app keys its cards by the key's text (spec 2611.0003, choice 3).
    #[test]
    fn a_doc_key_is_the_key_as_it_is_written() {
        let mut boards = Boards::single();
        let other = boards.create();
        let doc = PathBuf::from("/tmp/k/dash.html");
        boards.registry_mut(Some(&other)).docs.insert(doc.clone(), doc_info());

        for spelling in ["/tmp/k/dash.html", "/tmp/k/./dash.html", "//tmp/k/dash.html", "/tmp/k/dash.html/"] {
            assert_eq!(
                boards.doc_key(Path::new(spelling)).map(|key| key.to_str().unwrap()),
                Some("/tmp/k/dash.html"),
                "{spelling}"
            );
        }
        assert_eq!(boards.doc_key(Path::new("/tmp/k/other.html")), None);
    }

    #[test]
    fn doc_close_prunes_closed_path_from_dock() {
        let mut reg = Registry::empty();
        let doc = PathBuf::from("/tmp/s6/a.md");
        reg.docs.insert(doc.clone(), doc_info());
        reg.dock.push(doc.clone());
        assert!(reg.dock.contains(&doc));
        assert!(reg.close_doc(&doc).is_some());
        assert!(!reg.dock.contains(&doc));
    }

    fn stamp(secs: u64, len: u64, inode: u64) -> Option<FileStamp> {
        Some(FileStamp { mtime: UNIX_EPOCH + Duration::from_secs(secs), len, inode })
    }

    fn at(secs: u64) -> Option<FileStamp> {
        stamp(secs, 4, 1)
    }

    fn registry_that_saw(path: &Path, seen: Option<FileStamp>) -> Registry {
        let mut reg = Registry::empty();
        reg.docs.insert(path.to_owned(), DocInfo { seen, ..doc_info() });
        reg
    }

    fn now(path: &Path, stamp: Option<FileStamp>) -> HashMap<PathBuf, Option<FileStamp>> {
        HashMap::from([(path.to_owned(), stamp)])
    }

    // A writer that puts the mtime back, two writes in one tick of a coarse
    // clock, a save that replaces the file: the length or the inode still tells.
    #[test]
    fn a_file_with_the_same_mtime_and_another_length_or_inode_is_a_change() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, stamp(10, 4, 1));

        assert_eq!(reg.take_changes(&now(&doc, stamp(10, 9, 1))), vec![(doc.clone(), 10_000)], "another length");
        assert_eq!(reg.take_changes(&now(&doc, stamp(10, 9, 2))), vec![(doc.clone(), 10_000)], "another inode");
        assert_eq!(reg.take_changes(&now(&doc, stamp(10, 9, 2))), vec![]);
    }

    #[test]
    fn a_change_that_reached_no_app_is_told_one_time_later() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));
        assert_eq!(reg.take_untold(), vec![], "nothing is held at the start");

        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc.clone(), 20_000)]);
        reg.hold(&doc);
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![], "the file is as it was seen");
        assert_eq!(reg.take_untold(), vec![(doc.clone(), 20_000)]);
        assert_eq!(reg.take_untold(), vec![]);
    }

    // A file that changed again is told by `take_changes`, with its new time.
    #[test]
    fn a_held_change_that_a_newer_one_follows_is_told_as_the_newer_one_only() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));
        reg.take_changes(&now(&doc, at(20)));
        reg.hold(&doc);

        assert_eq!(reg.take_changes(&now(&doc, at(30))), vec![(doc.clone(), 30_000)]);
        assert_eq!(reg.take_untold(), vec![]);
    }

    #[test]
    fn holding_a_doc_that_is_not_there_does_nothing() {
        let mut reg = Registry::empty();
        reg.hold(Path::new("/d/gone.md"));
        assert_eq!(reg.take_untold(), vec![]);
    }

    #[test]
    fn a_refresh_takes_the_file_as_seen_and_as_told() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));
        reg.take_changes(&now(&doc, at(20)));
        reg.hold(&doc);

        assert_eq!(reg.refresh(&doc, at(30)), Some(30_000));
        assert_eq!(reg.docs[&doc].last_changed_ms, Some(30_000));
        assert_eq!(reg.take_changes(&now(&doc, at(30))), vec![], "the file is as the refresh saw it");
        assert_eq!(reg.take_untold(), vec![], "the refresh told it");
        assert_eq!(reg.refresh(Path::new("/d/other.md"), at(30)), None);
    }

    // "If the file is deleted, stop emitting until the path exists again."
    #[test]
    fn a_held_change_of_a_file_that_is_gone_is_not_told() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));
        reg.take_changes(&now(&doc, at(20)));
        reg.hold(&doc);

        assert_eq!(reg.take_changes(&now(&doc, None)), vec![]);
        assert_eq!(reg.take_untold(), vec![]);
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc, 20_000)], "it is a change when it is back");
    }

    // A doc that was held before it had a change has no time to tell.
    #[test]
    fn a_held_doc_with_no_recorded_change_is_not_told() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));
        reg.hold(&doc);
        assert_eq!(reg.take_untold(), vec![]);
    }

    #[test]
    fn a_hold_is_for_the_board_that_is_named() {
        let doc = PathBuf::from("/d/a.md");
        let mut boards = Boards::single();
        let other = boards.create();
        for id in [DEFAULT_BOARD_ID, other.as_str()] {
            let info = DocInfo { last_changed_ms: Some(20_000), ..doc_info() };
            boards.registry_mut(Some(id)).docs.insert(doc.clone(), info);
        }

        boards.hold(DEFAULT_BOARD_ID, &doc);
        boards.hold("board-404", &doc);
        assert_eq!(boards.active_id(), other);
        assert_eq!(boards.active_registry_mut().take_untold(), vec![], "the active board is not the one named");
        assert_eq!(boards.registry_mut(Some(DEFAULT_BOARD_ID)).take_untold(), vec![(doc, 20_000)]);
    }

    #[test]
    fn a_file_that_differs_from_what_was_seen_is_a_change_one_time() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));

        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc.clone(), 20_000)]);
        assert_eq!(reg.docs[&doc].last_changed_ms, Some(20_000));
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![], "it was taken");
    }

    #[test]
    fn a_file_as_it_was_seen_is_no_change() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));

        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![]);
        assert_eq!(reg.docs[&doc].last_changed_ms, None);
    }

    // A restored backup has an older mtime. "Newer" would miss it.
    #[test]
    fn an_older_file_is_a_change_too() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));

        assert_eq!(reg.take_changes(&now(&doc, at(5))), vec![(doc, 5_000)]);
    }

    #[test]
    fn a_file_that_is_gone_is_no_change_until_it_is_back() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));

        assert_eq!(reg.take_changes(&now(&doc, None)), vec![]);
        assert_eq!(reg.docs[&doc].last_changed_ms, None);
        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![(doc, 10_000)], "also with its old mtime");
    }

    #[test]
    fn a_file_that_was_not_there_at_the_open_is_a_change_when_it_comes() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, None);

        assert_eq!(reg.take_changes(&now(&doc, None)), vec![]);
        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![(doc, 10_000)]);
    }

    fn unread_registry(path: &Path) -> Registry {
        let mut reg = Registry::empty();
        reg.docs.insert(path.to_owned(), DocInfo { unread: true, last_changed_ms: Some(5_000), ..doc_info() });
        reg
    }

    // 2610.0012 D10: a reading of a file and a reading of none end `unread`
    // alike, and so does a refresh.
    #[test]
    fn the_first_reading_of_an_unread_doc_is_no_change() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = unread_registry(&doc);
        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![]);
        assert_eq!(reg.docs[&doc].last_changed_ms, Some(5_000), "as restored");
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc.clone(), 20_000)]);

        let mut reg = unread_registry(&doc);
        assert_eq!(reg.take_changes(&now(&doc, None)), vec![]);
        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![(doc.clone(), 10_000)], "it was gone");

        let mut reg = unread_registry(&doc);
        assert_eq!(reg.refresh(&doc, at(10)), Some(10_000));
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc, 20_000)]);
    }

    // A refresh that finds no file pushes nothing and takes nothing: the doc
    // stays unread, and the first reading of a file is still no change.
    #[test]
    fn a_refresh_of_an_unread_doc_with_no_file_leaves_it_unread() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = unread_registry(&doc);
        assert_eq!(reg.refresh(&doc, None), None);
        assert_eq!(reg.take_changes(&now(&doc, at(10))), vec![]);
        assert_eq!(reg.docs[&doc].last_changed_ms, Some(5_000));
    }

    fn registry_reading(docs: &[&Path], data: &Path, seen: Option<FileStamp>) -> Registry {
        let mut reg = Registry::empty();
        for doc in docs {
            reg.docs.insert(doc.to_path_buf(), DocInfo { data: uncounted(data), ..doc_info() });
        }
        reg.data_seen.insert(data.to_owned(), seen);
        reg
    }

    #[test]
    fn a_data_file_that_two_docs_read_is_one_change() {
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[Path::new("/d/a.html"), Path::new("/d/b.html")], &data, at(10));

        assert_eq!(reg.take_data_changes(&now(&data, at(20))), vec![(data.clone(), 20_000)]);
        assert_eq!(reg.take_data_changes(&now(&data, at(20))), vec![], "both docs took it");
    }

    // One doc saw the file and another names it: the one change is taken for both.
    #[test]
    fn a_data_file_is_seen_for_each_doc_that_reads_it() {
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[Path::new("/d/a.html")], &data, at(10));
        reg.docs.insert(PathBuf::from("/d/b.html"), doc_info());
        assert!(reg.set_data(Path::new("/d/b.html"), uncounted(data.clone())).is_ok());

        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![(data.clone(), 10_000)]);
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![]);
        assert_eq!(reg.see_data(&data, at(30)), Some(30_000));
        assert_eq!(reg.take_data_changes(&now(&data, at(30))), vec![], "the answer of a data_file took it for both");
    }

    #[test]
    fn a_data_file_that_is_gone_is_no_change_until_it_is_back() {
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[Path::new("/d/a.html")], &data, at(10));

        assert_eq!(reg.take_data_changes(&now(&data, None)), vec![]);
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![(data, 10_000)], "also with its old mtime");
    }

    #[test]
    fn a_data_file_that_was_not_read_keeps_what_was_seen() {
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[Path::new("/d/a.html")], &data, at(10));

        assert_eq!(reg.take_data_changes(&now(Path::new("/d/a.html"), at(20))), vec![]);
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![], "not taken as gone");
        assert_eq!(reg.take_data_changes(&now(&data, at(20))), vec![(data, 20_000)]);
    }

    #[test]
    fn a_data_file_named_again_is_seen_anew() {
        let doc = PathBuf::from("/d/a.html");
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[&doc], &data, at(10));

        assert!(reg.set_data(&doc, uncounted(data.clone())).is_ok());
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![(data.clone(), 10_000)]);
        assert!(reg.set_data(&doc, None).is_ok());
        assert_eq!(reg.take_data_changes(&now(&data, at(20))), vec![], "a doc that reads none");
        assert_eq!(reg.data_paths().count(), 0);
    }

    // A board keeps no stamp of a data file that no doc reads, so what it
    // holds is bounded by its docs, not by every file a doc ever named.
    #[test]
    fn what_was_seen_of_a_data_file_that_no_doc_reads_is_dropped() {
        let (a, b) = (Path::new("/d/a.html"), Path::new("/d/b.html"));
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[a, b], &data, at(10));

        assert!(reg.set_data(a, uncounted("/d/next.json")).is_ok());
        assert!(reg.close_doc(b).is_some());
        assert!(!reg.data_seen.contains_key(&data), "after the close");

        let mut reg = registry_reading(&[a], &data, at(10));
        assert!(reg.set_data(a, None).is_ok());
        assert!(!reg.data_seen.contains_key(&data), "after the change of registration");
    }

    #[test]
    fn a_data_file_that_another_doc_still_reads_keeps_what_was_seen() {
        let (a, b, c) = (Path::new("/d/a.html"), Path::new("/d/b.html"), Path::new("/d/c.html"));
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[a, b, c, Path::new("/d/d.html")], &data, at(10));

        assert!(reg.set_data(a, None).is_ok());
        assert!(reg.set_data(b, uncounted("/d/next.json")).is_ok());
        assert!(reg.close_doc(c).is_some());
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![]);
    }

    #[test]
    fn the_data_file_of_an_unknown_doc_is_not_recorded() {
        let mut reg = Registry::empty();
        assert!(reg.set_data(Path::new("/d/a.html"), uncounted("/d/stats.json")).is_err());
        assert_eq!(reg.data_paths().count(), 0);
    }

    #[test]
    fn a_data_file_named_by_an_unknown_doc_is_not_seen_anew() {
        let data = PathBuf::from("/d/stats.json");
        let mut reg = registry_reading(&[Path::new("/d/a.html")], &data, at(10));

        assert!(reg.set_data(Path::new("/d/nope.html"), uncounted(data.clone())).is_err());
        assert_eq!(reg.take_data_changes(&now(&data, at(10))), vec![]);
    }

    // #383: the app can send the layout of a board after it deleted that board.
    #[test]
    fn a_layout_for_an_unknown_board_changes_nothing_and_one_with_no_board_is_for_the_active_one() {
        let mut boards = Boards::single();
        let kept = BoardViewport { zoom: 0.5, cx: 1.0, cy: 2.0 };
        let stray = BoardViewport { zoom: 2.0, cx: 9.0, cy: 9.0 };

        assert!(boards.apply_layout(None, vec![], vec![], Some(kept.clone())));
        assert!(!boards.apply_layout(Some("board-404"), vec![], vec![], Some(stray)));

        assert_eq!(boards.active_registry().board, Some(kept));
    }

    #[test]
    fn a_known_registry_has_no_fall_back_to_the_active_board() {
        let mut boards = Boards::single();
        boards.create();
        boards.known_registry_mut(DEFAULT_BOARD_ID).expect("board-0").docs.insert(PathBuf::from("/d/a.md"), doc_info());

        assert!(boards.known_registry_mut("board-404").is_none());
        assert!(boards.registry_mut(Some(DEFAULT_BOARD_ID)).docs.contains_key(Path::new("/d/a.md")));
        assert!(boards.active_registry().docs.is_empty(), "board-1 is active and has no doc");
    }

    #[test]
    fn a_doc_that_was_not_looked_at_keeps_what_was_seen() {
        let doc = PathBuf::from("/d/a.md");
        let mut reg = registry_that_saw(&doc, at(10));

        assert_eq!(reg.take_changes(&now(Path::new("/d/other.md"), at(20))), vec![]);
        assert_eq!(reg.take_changes(&now(&doc, at(20))), vec![(doc, 20_000)]);
    }
}
