import Foundation

/// Which PTY bytes a freshly mounted terminal card may show, and when (issue
/// #41). A mount asks the daemon for that terminal's scrollback ring; until the
/// answer lands, live output is held instead of shown, so the ring reaches the
/// card before anything produced since.
///
/// Sends nothing: the caller sends the `scrollback_request` after `attach`.
///
/// The hold has no time limit. The daemon always answers, and what is held can
/// be its replay of the ring, whose queries must not be answered again (#618).
public struct ScrollbackGate {
    /// Held bytes per terminal — the daemon's own ring size.
    public static let bufferCapBytes = 256 * 1024

    /// What a card does with bytes the gate lets through.
    public enum Release: Equatable, Sendable {
        /// The daemon's ring: the card's whole history, in place of what it shows.
        case replace(Data)
        /// Live output, after what the card already shows.
        case append([Data])
    }

    private let capBytes: Int
    /// Terminals whose request is outstanding.
    private var awaiting: Set<String> = []
    private var held: [String: [Data]] = [:]

    public init(capBytes: Int = ScrollbackGate.bufferCapBytes) {
        self.capBytes = capBytes
    }

    public func isAwaiting(_ termID: String) -> Bool {
        awaiting.contains(termID)
    }

    func heldBytes(_ termID: String) -> Int {
        held[termID, default: []].reduce(0) { $0 + $1.count }
    }

    /// A terminal card mounted.
    public mutating func attach(_ termID: String) {
        awaiting.insert(termID)
    }

    /// One `output` chunk: shown now, or nil while it is held.
    public mutating func output(_ termID: String, _ bytes: Data) -> Release? {
        guard isAwaiting(termID) else { return .append([bytes]) }
        hold(bytes, for: termID)
        return nil
    }

    /// The daemon's answer: the ring, which replaces what the card shows, or nil
    /// for a terminal that is not awaiting (a second reply, a card removed
    /// mid-request).
    ///
    /// What was held is discarded, not shown: it was already in the daemon's
    /// snapshot, and everything produced after the snapshot arrives after this
    /// reply on the same FIFO socket.
    ///
    /// An empty ring replaces nothing. It is also the daemon's answer for a
    /// terminal that has exited, whose held-open card must keep its screen.
    /// What was held for that terminal is in no snapshot and is dropped all the
    /// same, as bridge.rs drops it: on a card that was re-mounted it repeats
    /// the history the card already shows.
    public mutating func scrollback(_ termID: String, _ bytes: Data) -> Release? {
        guard awaiting.remove(termID) != nil else { return nil }
        held[termID] = nil
        return bytes.isEmpty ? .append([]) : .replace(bytes)
    }

    /// A card was removed for good.
    public mutating func forget(_ termID: String) {
        awaiting.remove(termID)
        held[termID] = nil
    }

    /// The socket died, so no outstanding request will be answered. Returns what
    /// each terminal was holding, oldest first.
    ///
    /// It is appended: what was held is a fragment of the output, and a card
    /// that already shows its history must not lose it to one.
    public mutating func clearAwaiting() -> [String: Release] {
        awaiting = []
        defer { held = [:] }
        return held.mapValues(Release.append)
    }

    /// Keeps the most recent `capBytes`: oldest chunks go first, and a chunk
    /// larger than the cap is cut down to its tail.
    private mutating func hold(_ bytes: Data, for termID: String) {
        guard !bytes.isEmpty else { return }
        let chunk = bytes.count > capBytes ? Data(bytes.suffix(capBytes)) : bytes
        var chunks = held[termID, default: []]
        var total = chunks.reduce(0) { $0 + $1.count }
        while total + chunk.count > capBytes, !chunks.isEmpty {
            total -= chunks.removeFirst().count
        }
        chunks.append(chunk)
        held[termID] = chunks
    }
}
