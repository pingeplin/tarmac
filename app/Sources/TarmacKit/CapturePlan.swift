/// Which card a capture takes (spec 2612.0002): the one on the first board
/// of the daemon's list that the app has built in this session and that has
/// a card for the path.
public enum CapturePlan {
    public enum Outcome: Equatable, Sendable {
        case card(boardID: String)
        case refuse(String)
    }

    /// `card(board)` is nil for a board not built in this session, else
    /// whether it has a card for `path`.
    public static func find(path: String, boardIDs: [String], card: (String) -> Bool?) -> Outcome {
        let built = boardIDs.compactMap { id in card(id).map { (id, $0) } }
        if let found = built.first(where: { $0.1 }) { return .card(boardID: found.0) }
        guard built.isEmpty, let first = boardIDs.first else { return .refuse("not an open doc: \(path)") }
        return .refuse(
            "\(path) is on board \(first), which has not been shown since Tarmac started; show it once, then retry")
    }
}
