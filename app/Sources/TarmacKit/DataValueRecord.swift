/// The data value last given to an HTML card's current load (spec
/// 2612.0002, *The relay*): a capture's own read gives the page nothing it
/// has, and a read that a `file_event` asked for is given as before.
public struct DataValueRecord: Equatable, Sendable {
    private var last: String?

    public init() {}

    /// Whether `text` goes to the page; what goes is recorded.
    public mutating func deliver(_ text: String, captureOnly: Bool) -> Bool {
        guard !captureOnly || text != last else { return false }
        last = text
        return true
    }

    /// The current load has been given a value.
    public var hasValue: Bool { last != nil }

    /// A new load has been given nothing.
    public mutating func reloaded() { last = nil }
}
