/// How long the window has been visible and how long not. The caller's clock
/// stops while the Mac sleeps, so the two add up to the time it was awake.
public struct WindowTime: Equatable, Sendable {
    public private(set) var visibleNs: UInt64 = 0
    public private(set) var hiddenNs: UInt64 = 0
    private var isVisible: Bool
    private var countedToNs: UInt64

    public init(isVisible: Bool, atNs: UInt64) {
        self.isVisible = isVisible
        countedToNs = atNs
    }

    /// Counts the time since the last call for the state the window was in,
    /// and takes the state it is in now.
    public mutating func observe(isVisible: Bool, atNs: UInt64) {
        if self.isVisible { visibleNs += atNs - countedToNs } else { hiddenNs += atNs - countedToNs }
        self.isVisible = isVisible
        countedToNs = atNs
    }
}
