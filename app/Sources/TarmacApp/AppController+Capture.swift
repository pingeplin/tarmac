import AppKit
import TarmacKit

extension AppController {
    /// A daemon `capture` (spec 2612.0002): the card for `path` on the first
    /// board of `boardIDs` that this app built, with no board switch, pan,
    /// zoom or focus.
    func handleCapture(reqID: UInt64, boardIDs: [String], path: String, budgetMs: UInt64) {
        let id = CardID.doc(DocPath(path))
        let plan = CapturePlan.find(path: path, boardIDs: boardIDs) { boardID in
            let board = boards[boardID]
            return CapturePlan.Board(
                built: board?.didInitialRestore == true, hasCard: board?.view.card(id)?.docBody != nil)
        }
        switch plan {
        case .refuse(let message):
            client.send(.captureErr(reqID: reqID, msg: message))
        case .card(let boardID):
            guard let card = boards[boardID]?.view.card(id), let body = card.docBody else {
                client.send(.captureErr(reqID: reqID, msg: CapturePlan.notOpen(path)))
                return
            }
            let capture = CardCapture(
                reqID: reqID, boardID: boardID, path: path, body: body, tile: card.worldFrame.rect.size,
                budgetMs: budgetMs,
                bringUp: { [weak self] mtimeMs in self?.bringUp(path: path, mtimeMs: mtimeMs, on: boardID) },
                reply: { [client] in client.send($0) })
            let token = captures.opened(capture, boardID: boardID, path: path)
            capture.onEnd = { [weak self] in self?.captures.closed(token) }
            capture.start()
        }
    }

    /// A capture found the card behind its file: a board that is not active
    /// had no `file_event` for it. That board takes the change time as from
    /// one, and the card loads its document again even at the address it has.
    private func bringUp(path: String, mtimeMs: UInt64, on boardID: String) {
        guard let board = boards[boardID], let card = takeChangeTime(path: path, mtimeMs: mtimeMs, on: board)
        else { return }
        card.htmlBody?.bringUp(mtimeMs: mtimeMs)
    }

    /// A card's view left `boardID`: its captures end with no reply.
    func cardRemoved(_ id: CardID, from boardID: String) {
        guard case .doc(let path) = id else { return }
        for capture in captures.cardRemoved(boardID: boardID, path: path.string) { capture.abandon() }
    }
}
