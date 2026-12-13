/// Which card a capture takes (spec 2612.0002): the one on the first board
/// of the daemon's list that the app has built in this session and that has
/// a card for the path.
public enum CapturePlan {
    public enum Outcome: Equatable, Sendable {
        case card(boardID: String)
        case refuse(String)
    }

    /// A board of the daemon's list, as the app has it.
    public enum Board: Equatable, Sendable {
        /// Not built in this session.
        case notBuilt
        case withoutCard
        case withCard

        /// `hasCard` is asked of a built board only.
        public init(built: Bool, hasCard: @autoclosure () -> Bool) {
            self = !built ? .notBuilt : hasCard() ? .withCard : .withoutCard
        }

        var hasCard: Bool? {
            switch self {
            case .notBuilt: nil
            case .withoutCard: false
            case .withCard: true
            }
        }
    }

    /// The refusal for a path with no card on a built board of the list.
    public static func notOpen(_ path: String) -> String { "not an open doc: \(path)" }

    public static func find(path: String, boardIDs: [String], board: (String) -> Board) -> Outcome {
        let built = boardIDs.compactMap { id in board(id).hasCard.map { (id, $0) } }
        if let found = built.first(where: { $0.1 }) { return .card(boardID: found.0) }
        guard built.isEmpty, let first = boardIDs.first else { return .refuse(notOpen(path)) }
        return .refuse(
            "\(path) is on board \(first), which has not been shown since Tarmac started; show it once, then retry")
    }
}
