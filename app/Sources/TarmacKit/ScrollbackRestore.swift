import Foundation

/// Runs `ScrollbackGate` for the app: asks the daemon for a mounted card's
/// history and hands on whatever the gate lets through.
@MainActor
public final class ScrollbackRestore {
    private var gate = ScrollbackGate()
    private let request: (String) -> Void
    private let deliver: (_ termID: String, ScrollbackGate.Release) -> Void

    public init(
        request: @escaping (String) -> Void,
        deliver: @escaping (_ termID: String, ScrollbackGate.Release) -> Void
    ) {
        self.request = request
        self.deliver = deliver
    }

    /// A terminal card was created, or is about to be sent its history again.
    public func mount(_ termID: String) {
        gate.attach(termID)
        request(termID)
    }

    public func output(_ termID: String, _ bytes: Data) {
        guard let release = gate.output(termID, bytes) else { return }
        deliver(termID, release)
    }

    public func reply(_ termID: String, _ bytes: Data) {
        guard let release = gate.scrollback(termID, bytes) else { return }
        deliver(termID, release)
    }

    /// The card is gone; nothing held for it is shown.
    public func unmount(_ termID: String) {
        gate.forget(termID)
    }

    public func socketLost() {
        for (termID, release) in gate.clearAwaiting() {
            deliver(termID, release)
        }
    }
}
