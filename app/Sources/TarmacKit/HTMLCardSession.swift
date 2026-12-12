/// One HTML card's host-side state: its console, the zoom mode its current
/// document load is in, whether it is culled, and its data file (spec
/// 2611.0002): which file the current load names, and when to read it and
/// deliver what was read. The view applies the effects in the order given.
public struct HTMLCardSession: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case post(CardHostMessage)
        /// Un-borrow the card and give the keyboard back to the prime terminal.
        case escapeHome
        case consoleChanged
        case modeChanged
        case scrollChanged(ScrollMetrics)
        /// The document is on screen: the web view can be seen.
        case documentShown
        /// The data file this card now reads, nil for none: the daemon is to
        /// be told, also when it is the file it was told before.
        case dataFile(String?)
        /// Run this read off the main thread and hand its outcome back
        /// (`readEnded`).
        case read(DataRead)
        /// Hand the data file's text to the document.
        case deliver(String)
        /// Queue one hand-over of the pushed values (spec 2611.0003) for
        /// after the main-loop turn: the view takes them then (`takeEvents`).
        case flushEvents
        /// The pending events went over `pendingLimit` (spec 2611.0004): the
        /// sample log is to say so. Only the first time since the peak was
        /// last taken, so a card that goes over in each turn of the main
        /// loop cannot fill the log (#331).
        case pendingOverLimit(Int)
        /// What the document says is pending in a capture (spec 2612.0002):
        /// after a round, or in answer to the ask `ask`.
        case reported(CaptureReport, ask: Int?)
        /// Find the card's file's mtime off the main thread, then `statted(_:)`.
        case stat
        /// Give the host page `address` to load as load `number`.
        case load(String, Int)
    }

    /// What a capture's settle reads of the card (spec 2612.0002, step 3).
    public struct Settle: Equatable, Sendable {
        /// The current load's number, 0 before the first.
        public var load = 0
        /// A load waits to start: for its stat, or for the host page.
        public var starting = false
        /// The file's mtime in ms when the current load started; nil when
        /// that stat found no file.
        public var mtimeMs: UInt64?
        /// The current load's stamped `ready` was heard.
        public var ready = false
        /// The current load's end of load was heard.
        public var loaded = false
        /// The current load's document has no shim: its `ready` was the host
        /// page's.
        public var bare = false
        /// The data file the current load reads, nil for none.
        public var dataFile: String?
        /// The latest capture's ask (`askCaptureRead`) that a read of the
        /// current load started after, and that has ended.
        public var dataEnded = 0
        /// No data read is running or waiting.
        public var dataIdle = true
        /// Why the page's value is not the file's, from the last read that
        /// ended: only when the current load was given a value.
        public var dataRefusal: String?
    }

    public static let pendingLimit = 1_000

    /// What the pending events did since the sample log last asked.
    public struct PendingPeak: Equatable, Sendable {
        /// The most events held at one time.
        public let largest: Int
        /// How many times the count went over `pendingLimit`.
        public let timesOver: Int

        public init(largest: Int, timesOver: Int) {
            self.largest = largest
            self.timesOver = timesOver
        }
    }

    /// A read of `file`, the data file of the card whose file is `html`.
    public struct DataRead: Equatable, Sendable {
        public let file: String
        public let html: String
        let load: Int
        /// The latest capture's ask it started after.
        let ask: Int
        /// Only a capture asked for it, no change of the file.
        let captureOnly: Bool
    }

    public private(set) var console = CardConsole.Buffer()
    /// The mode adopted for the current load; nil until its first ready.
    public private(set) var mode: ZoomMode?
    private var culled = false
    /// The captures of this card that are open (spec 2612.0002).
    public private(set) var captures = 0
    /// The latest load that was on screen.
    private var shownLoad: Int?
    private var loads = LoadCount()
    /// The file's mtime when the current load started.
    private var loadMtime: UInt64?
    /// The current load whose end of load was heard.
    private var loadedLoad: Int?
    private var start = LoadStart()
    /// What the current load was given of its data file.
    private var value = DataValueRecord()
    /// The capture's refusal of the page's value, from the last read that ended.
    private var dataRefusal: String?
    /// The fonts last given. A reload keeps them: the next document is born
    /// with the values of its request, which a change since then missed.
    private var fonts: CardFontVariables?
    private let html: String
    private var feed = Feed()
    /// The load whose stamped ready was heard.
    private var namedLoad: Int?
    /// The load whose ready the host page said, for a document with no shim.
    private var bareLoad: Int?
    /// The data line last written, until any other entry or a delivery.
    private var lastDataLine: String?
    /// The pushed values not yet handed to the document. No bound of its own.
    private var events: [String] = []
    /// The most `events` held since the sample log last asked. Neither a take
    /// nor a reload resets it: a timer that reads the count sees it emptied.
    private var largestPending = 0
    /// The fills that went over `pendingLimit` since then. A fill goes over
    /// once: the count only grows by one and is only ever emptied whole.
    private var timesOver = 0

    /// `html` is the card's file, an absolute and resolved path.
    public init(html: String) {
        self.html = html
    }

    public mutating func handle(_ message: CardConsole.Message, borrowed: Bool) -> [Effect] {
        switch message {
        case .escape:
            return borrowed ? [.escapeHome] : []
        case .console(let entry):
            log(entry)
            return [.consoleChanged]
        case .scrolled(let metrics):
            return [.scrollChanged(metrics)]
        case .shown(let load):
            // The word for a load that was replaced on its way here: the view
            // is covered again, for a document that is not on screen yet.
            guard loads.isCurrent(load) else { return [] }
            let wasDrawn = drawn
            shownLoad = load
            return [.documentShown] + (captures > 0 && !wasDrawn ? [.post(captureState)] : [])
        case .report(let report, let ask, let load):
            // A document can report unasked; only a capture of its load hears it.
            guard captures > 0, loads.isCurrent(load) else { return [] }
            return [.reported(report, ask: ask)]
        case .loaded(let load):
            if loads.isCurrent(load) { loadedLoad = load }
            return []
        case .ready(let meta, let data, let load, let bare):
            // A document is born not knowing whether its card is culled, and a
            // message sent before it committed went to the page it replaced.
            var effects: [Effect] = [.post(.cull(culled))]
            if captures > 0 { effects.append(.post(captureState)) }
            if let fonts { effects.append(.post(.fonts(fonts))) }
            // A document with no shim has no zoom: it keeps the layout it has.
            let actions =
                bare
                ? ZoomMode.ReadyActions(adopt: nil, logLine: nil, magnify: false)
                : ZoomMode.ready(inForce: mode, meta: meta)
            if actions.magnify { effects.append(.post(.zoom(Double(CardZoom.magnifyK)))) }
            if let line = actions.logLine {
                log(CardConsole.Entry(level: .info, args: [.string(line)]))
                effects.append(.consoleChanged)
            }
            if let adopted = actions.adopt {
                mode = adopted
                effects.append(.modeChanged)
            }
            // Only the first ready of the current load names the data file:
            // one document cannot register file after file. The host page
            // stamps one for each load, and this does not rest on it.
            if let load, loads.isCurrent(load), load != namedLoad {
                namedLoad = load
                if bare { bareLoad = load }
                effects += named(data)
            }
            return effects
        }
    }

    private mutating func named(_ name: String?) -> [Effect] {
        var effects: [Effect] = []
        var file: String?
        if let name {
            switch CardDataPath.dataFile(html: html, name: name) {
            case .file(let path):
                file = path
            case .refused(let path, let reason):
                effects += dataLine(path, reason)
            }
        }
        guard file != nil || feed.file != nil else { return effects }
        feed.register(file)
        return effects + [.dataFile(file)]
    }

    /// A capture of this card opened (spec 2612.0002): the document is told
    /// at the first.
    public mutating func openCapture() -> [Effect] {
        captures += 1
        return captures == 1 ? [.post(captureState)] : []
    }

    /// A capture of this card ended, whichever way: the document is told at
    /// the last.
    public mutating func closeCapture() -> [Effect] {
        guard captures > 0 else { return [] }
        captures -= 1
        return captures == 0 ? [.post(captureState)] : []
    }

    private var captureState: CardHostMessage { .capture(open: captures > 0, drawn: drawn) }

    /// The current load has been on screen.
    private var drawn: Bool { shownLoad.map(loads.isCurrent) ?? false }

    /// The card was culled, or is back in view: the document is told, and a
    /// read that the cull held back starts.
    public mutating func setCulled(_ culled: Bool) -> [Effect] {
        self.culled = culled
        return [.post(.cull(culled))] + nextRead()
    }

    /// The data file changed on disk.
    public mutating func dataChanged() -> [Effect] {
        feed.changed()
        return nextRead()
    }

    /// A read the view ran has ended. Its text is delivered only to the load
    /// and the file it was started for, and only in view: a card culled
    /// meanwhile reads again when it is back. A change that came during the
    /// read starts the next one, whatever became of this one.
    public mutating func readEnded(_ read: DataRead, _ outcome: CardDataRead.Outcome) -> [Effect] {
        let effects = taken(read, outcome)
        return effects + nextRead()
    }

    /// One read at a time, and none while culled, unless a capture is open.
    private mutating func nextRead() -> [Effect] {
        feed.next(html: html, namedLoad: namedLoad, loads: loads, held: held).map { [.read($0)] } ?? []
    }

    /// The cull holds the card's reads back while no capture is open.
    private var held: Bool { culled && captures == 0 }

    private mutating func taken(_ read: DataRead, _ outcome: CardDataRead.Outcome) -> [Effect] {
        guard feed.ended(read, loads: loads, held: held) else { return [] }
        switch outcome {
        case .text(let text):
            lastDataLine = nil
            dataRefusal = nil
            return value.deliver(text, captureOnly: read.captureOnly) ? [.deliver(text)] : []
        case .gone(let reason):
            if value.hasValue { dataRefusal = "\(read.file) is gone" }
            return dataLine(read.file, reason)
        case .refused(let reason):
            if value.hasValue { dataRefusal = "tarmac-data: \(read.file): \(reason)" }
            return dataLine(read.file, reason)
        }
    }

    /// A capture asks for its own read of the data file (spec 2612.0002),
    /// after the current load's stamped `ready`. Its ask ends when a read
    /// that started after it ends (`Settle.dataEnded`).
    public mutating func askCaptureRead() -> (ticket: Int, effects: [Effect]) {
        let ticket = feed.askForCapture()
        return (ticket, nextRead())
    }

    public var settle: Settle {
        Settle(
            load: loads.current, starting: start.starting, mtimeMs: loadMtime, ready: isReady,
            loaded: loadedLoad.map(loads.isCurrent) ?? false, bare: bareLoad.map(loads.isCurrent) ?? false,
            dataFile: isReady ? feed.file : nil,
            dataEnded: feed.endedAsk, dataIdle: feed.idle, dataRefusal: dataRefusal)
    }

    /// The number of the card document's current load, 0 before the first.
    public var loadCount: Int { loads.current }

    private mutating func log(_ entry: CardConsole.Entry) {
        console.push(entry)
        lastDataLine = nil
    }

    /// The same line twice in a row is written once. The console is kept
    /// across reloads, and so is this.
    private mutating func dataLine(_ path: String, _ reason: String) -> [Effect] {
        let line = "tarmac-data: \(path): \(reason)"
        guard line != lastDataLine else { return [] }
        console.push(CardConsole.Entry(level: .error, args: [.string(line)]))
        lastDataLine = line
        return [.consoleChanged]
    }

    /// The stamped ready of the current load was heard.
    private var isReady: Bool {
        guard let namedLoad else { return false }
        return loads.isCurrent(namedLoad)
    }

    /// A pushed value (spec 2611.0003) goes to a document that is ready for
    /// the current load, culled or not. Nothing is kept for one that is not.
    /// The first value since the last take asks for a flush.
    public mutating func event(_ text: String) -> [Effect] {
        guard isReady else { return [] }
        events.append(text)
        largestPending = max(largestPending, events.count)
        if events.count == Self.pendingLimit + 1 {
            timesOver += 1
            return timesOver == 1 ? [.pendingOverLimit(events.count)] : []
        }
        return events.count == 1 ? [.flushEvents] : []
    }

    public mutating func takePendingPeak() -> PendingPeak {
        defer { (largestPending, timesOver) = (0, 0) }
        return PendingPeak(largest: largestPending, timesOver: timesOver)
    }

    public mutating func takeEvents() -> [String] {
        defer { events = [] }
        return events
    }

    /// The message to post, or nil when `fonts` is what the document has.
    public mutating func fontsChanged(_ fonts: CardFontVariables) -> CardHostMessage? {
        guard fonts != self.fonts else { return nil }
        self.fonts = fonts
        return .fonts(fonts)
    }

    /// The document was loaded again from disk: its mode is decided afresh, so
    /// a meta tag that was removed does not carry over, and the events the
    /// old document did not take are not the new one's. The console is kept.
    /// The result numbers the load, for the host page to name in its `shown`.
    @discardableResult
    public mutating func reloaded(mtimeMs: UInt64? = nil) -> Int {
        mode = nil
        events = []
        loadMtime = mtimeMs
        value.reloaded()
        dataRefusal = nil
        feed.reloaded()
        return loads.next()
    }

    // MARK: - Loads (spec 2612.0002)

    /// The document is to show `address`. A load starts after a stat of the
    /// card's file, so the mtime it records is no newer than what is served:
    /// when the address is new, or, for a capture that brings the card up to
    /// its file, `force`.
    public mutating func show(_ address: String, force: Bool = false) -> [Effect] {
        start.show(address, force: force) ? [.stat] : []
    }

    /// The host page is loaded: the document's address is loaded in it.
    public mutating func pageLoaded() -> [Effect] {
        start.pageLoaded() ? [.stat] : []
    }

    /// The host page is gone with its web content process.
    public mutating func pageGone() {
        start.pageGone()
    }

    /// The stat of a load ended: `mtimeMs` is nil when it found no file.
    public mutating func statted(_ mtimeMs: UInt64?) -> [Effect] {
        guard let address = start.statted() else { return [] }
        return [.load(address, reloaded(mtimeMs: mtimeMs))]
    }
}

/// When the card's document loads: one stat at a time, and the load after
/// it, of the latest address asked for while it was out.
private struct LoadStart: Equatable, Sendable {
    private var address: String?
    private var pageUp = false
    private var statting = false
    /// The address to load when the stat ends.
    private var wanted: String?

    /// Whether a stat is to start.
    mutating func show(_ address: String, force: Bool) -> Bool {
        guard force || address != self.address else { return false }
        self.address = address
        return want()
    }

    mutating func pageLoaded() -> Bool {
        pageUp = true
        return want()
    }

    mutating func pageGone() {
        pageUp = false
        wanted = nil
    }

    /// The address to load now, if one waits.
    mutating func statted() -> String? {
        statting = false
        defer { wanted = nil }
        return wanted
    }

    var starting: Bool { wanted != nil || (address != nil && !pageUp) }

    private mutating func want() -> Bool {
        guard pageUp, let address else { return false }
        wanted = address
        guard !statting else { return false }
        statting = true
        return true
    }
}

/// The card's data file and its reads. A read is for the file and the load
/// that named it, and only while that load is the current one.
private struct Feed: Equatable, Sendable {
    /// What the daemon was last told this card reads; a reload keeps it.
    private(set) var file: String?
    private var reading = false
    private var again = false
    /// A change of the file asked for the next read, not only a capture.
    private var changedFile = false
    /// The latest capture's ask, and the latest one a read of the current
    /// load that started after it has ended.
    private var asked = 0
    private(set) var endedAsk = 0

    /// A change seen before is not this registration's: the daemon reports
    /// the file anew in answer to each one.
    mutating func register(_ file: String?) {
        self.file = file
        again = false
        changedFile = false
    }

    mutating func changed() {
        guard file != nil else { return }
        again = true
        changedFile = true
    }

    mutating func askForCapture() -> Int {
        asked += 1
        if file != nil { again = true }
        return asked
    }

    /// A new load: no read has ended for it.
    mutating func reloaded() {
        endedAsk = 0
    }

    var idle: Bool { !reading && !again }

    /// `namedLoad` is the load whose first ready named `file`: a file is
    /// registered only then.
    mutating func next(html: String, namedLoad: Int?, loads: LoadCount, held: Bool) -> HTMLCardSession.DataRead? {
        guard let file, let namedLoad, loads.isCurrent(namedLoad), !held, !reading, again else { return nil }
        reading = true
        again = false
        defer { changedFile = false }
        return HTMLCardSession.DataRead(
            file: file, html: html, load: namedLoad, ask: asked, captureOnly: !changedFile)
    }

    /// Whether the read's outcome is the card's to take now.
    mutating func ended(_ read: HTMLCardSession.DataRead, loads: LoadCount, held: Bool) -> Bool {
        reading = false
        guard loads.isCurrent(read.load) else { return false }
        if held {
            again = true
            changedFile = true
            return false
        }
        endedAsk = max(endedAsk, read.ask)
        return true
    }
}
