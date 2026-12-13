/// Which card a capture takes (spec 2612.0002): the one on the first board
/// of the daemon's list that the app has built in this session and that has
/// a card for the path.
public enum CapturePlan {
    public enum Outcome<Card> {
        case card(boardID: String, Card)
        case refuse(String)
    }

    /// A board of the daemon's list, as the app has it.
    public enum Board<Card> {
        /// Not built in this session.
        case notBuilt
        case withoutCard
        case withCard(Card)

        /// `card` is asked of a built board only.
        public init(built: Bool, card: @autoclosure () -> Card?) {
            guard built else {
                self = .notBuilt
                return
            }
            self = card().map(Board.withCard) ?? .withoutCard
        }
    }

    /// The refusal for a path with no card on a built board of the list.
    static func notOpen(_ path: String) -> String { "not an open doc: \(path)" }

    public static func find<Card>(path: String, boardIDs: [String], board: (String) -> Board<Card>) -> Outcome<Card> {
        var built = false
        for id in boardIDs {
            switch board(id) {
            case .notBuilt: continue
            case .withoutCard: built = true
            case .withCard(let card): return .card(boardID: id, card)
            }
        }
        guard !built, let first = boardIDs.first else { return .refuse(notOpen(path)) }
        return .refuse(
            "\(path) is on board \(first), which has not been shown since Tarmac started; show it once, then retry")
    }
}

extension CapturePlan.Outcome: Equatable where Card: Equatable {}
extension CapturePlan.Outcome: Sendable where Card: Sendable {}
extension CapturePlan.Board: Equatable where Card: Equatable {}
extension CapturePlan.Board: Sendable where Card: Sendable {}
