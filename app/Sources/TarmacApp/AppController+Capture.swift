import AppKit
import TarmacKit

extension AppController {
    /// A daemon `capture` (spec 2612.0002): the card for `path` on the first
    /// board of `boardIDs` that this app built, with no board switch, pan,
    /// zoom or focus.
    func handleCapture(reqID: UInt64, boardIDs: [String], path: String, budgetMs: UInt64) {
        let id = CardID.doc(DocPath(path))
        let plan = CapturePlan.find(path: path, boardIDs: boardIDs) { boardID in
            boards[boardID].flatMap { $0.didInitialRestore ? $0.view.card(id)?.docBody != nil : nil }
        }
        switch plan {
        case .refuse(let message):
            client.send(.captureErr(reqID: reqID, msg: message))
        case .card(let boardID):
            guard let card = boards[boardID]?.view.card(id), let body = card.docBody else { return }
            let capture = CardCapture(
                reqID: reqID, boardID: boardID, body: body, tile: card.worldFrame.rect.size, budgetMs: budgetMs,
                reply: { [client] in client.send($0) })
            let token = captures.opened(capture, boardID: boardID, path: path)
            capture.onEnd = { [weak self] in self?.captures.closed(token) }
            capture.start()
        }
    }

    /// A card's view left `boardID`: its captures end with no reply.
    func cardRemoved(_ id: CardID, from boardID: String) {
        guard case .doc(let path) = id else { return }
        for capture in captures.cardRemoved(boardID: boardID, path: path.string) { capture.abandon() }
    }
}
