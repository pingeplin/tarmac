import AppKit
import TarmacKit

extension AppController {
    /// A `term_secret` push (spec 2612.0004): the card's mark, and a toast when
    /// a wait starts on a card that is not in view. Neither moves focus or the
    /// view.
    func handleTermSecret(termID: String, waiting: String?) {
        let previous = secretWaits[termID]
        secretWaits[termID] = waiting
        let notice = SecretWaitNotice.notice(previous: previous, waiting: waiting, place: secretPlace(of: termID))
        if let (_, board) = anySession(termID) {
            board.view.card(.term(termID))?.header.setSecretMark(notice.mark)
        }
        if let title = notice.toast {
            rootView.toasts.show(icon: SecretWaitNotice.icon, title: title, bodyLines: [])
        }
    }

    /// The mark of `termID`'s card, for a card that is built after its wait began.
    func secretMark(of termID: String) -> String? {
        SecretWaitNotice.notice(previous: nil, waiting: secretWaits[termID], place: .inView).mark
    }

    private func secretPlace(of termID: String) -> SecretWaitNotice.Place {
        guard let (s, board) = anySession(termID) else { return .unknown }
        if board.boardID == activeBoardID, let card = board.view.card(.term(termID)),
            SecretWaitNotice.isInView(card: card.worldFrame.rect, viewport: board.view.viewportWorldRect)
        {
            return .inView
        }
        let name = boardMetas.first { $0.boardID == board.boardID }?.name ?? board.boardID
        return .outOfView(title: s.label, board: name)
    }
}
