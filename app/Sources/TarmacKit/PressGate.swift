import Foundation

/// Whether a press on the update panel is meant for the button it lands on (spec
/// 2612.0006, D13). The first button always has the same place, so *Update* comes
/// up under a pointer that was on *Cancel*, and the other way round.
public struct PressGate: Sendable {
    /// Longer than it takes to see that the buttons changed and to hold back.
    private static let settle: TimeInterval = 0.5

    private var buttons: [UpdatePanel.Button] = []
    private var changedAt = -TimeInterval.infinity

    public init() {}

    public mutating func show(_ buttons: [UpdatePanel.Button], at now: TimeInterval) {
        guard buttons != self.buttons else { return }
        self.buttons = buttons
        changedAt = now
    }

    /// `pressed` is when the mouse button went down, not when it came up or when a
    /// busy app got to it.
    public func takes(at pressed: TimeInterval) -> Bool {
        pressed - changedAt >= Self.settle
    }
}
