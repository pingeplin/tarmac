/// The app's open captures and the card each takes (spec 2612.0002): the
/// ones to end early, with no reply (`CaptureSettle.abandon()`), when their
/// card's view is removed (the card closed, its board rebuilt or deleted) or
/// the daemon link drops. Each is given in the order it opened, once.
public struct OpenCaptures<Capture> {
    public typealias Token = Int

    private struct Entry {
        let capture: Capture
        let boardID: String
        let path: String
    }

    private var open: [Token: Entry] = [:]
    private var last: Token = 0

    public init() {}

    public mutating func opened(_ capture: Capture, boardID: String, path: String) -> Token {
        last += 1
        open[last] = Entry(capture: capture, boardID: boardID, path: path)
        return last
    }

    /// The capture ended by itself.
    public mutating func closed(_ token: Token) {
        open[token] = nil
    }

    public mutating func cardRemoved(boardID: String, path: String) -> [Capture] {
        take { $0.boardID == boardID && DocPath($0.path) == DocPath(path) }
    }

    public mutating func boardRemoved(_ boardID: String) -> [Capture] {
        take { $0.boardID == boardID }
    }

    public mutating func linkDropped() -> [Capture] {
        take { _ in true }
    }

    private mutating func take(_ ends: (Entry) -> Bool) -> [Capture] {
        let tokens = open.filter { ends($0.value) }.keys.sorted()
        return tokens.compactMap { open.removeValue(forKey: $0)?.capture }
    }
}
