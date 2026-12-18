import AppKit
import TarmacKit

extension AppController {
    /// A `term_secret` push (spec 2612.0004): the card's mark, and a toast when
    /// a wait starts on a card that is not in view. Neither moves focus or the
    /// view.
    func handleTermSecret(termID: String, waiting: String?) {
        let found = anySession(termID)
        let notice = secretWaits.note(termID: termID, waiting: waiting) {
            guard let (s, board) = found else { return .unknown }
            return .of(
                activeBoard: board.boardID == activeBoardID,
                card: board.view.card(.term(termID))?.worldFrame.rect,
                viewport: board.view.viewportWorldRect,
                title: s.label,
                board: board.name ?? board.boardID)
        }
        // A terminal's clear can come after its exit: its request ends when
        // the exit cancels it. A dead card shows no mark either way.
        if let (_, board) = found, let card = board.view.card(.term(termID)) {
            card.header.setSecretMark(card.dead ? nil : notice.mark)
        }
        if let title = notice.toast {
            rootView.toasts.show(icon: SecretWaits.icon, title: title, bodyLines: [])
        }
    }

    /// The daemon resends the open waits at once after the hello (its restore
    /// first); a wait shown before the drop that is not resent by then ended,
    /// so its next start toasts again.
    func forgetSecretWaitsShownBefore() {
        let link = secretWaits.link
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.secretResendWindow) { [weak self] in
            self?.secretWaits.resendEnded(link: link)
        }
    }

    private static let secretResendWindow: TimeInterval = 5

    /// The link dropped: every mark goes, and the daemon resends the waits
    /// still open once the app is back.
    func secretsLostConnection() {
        secretWaits.linkDropped()
        for board in boards.values {
            for termID in board.sessions.keys {
                board.view.card(.term(termID))?.header.setSecretMark(nil)
            }
        }
    }
}
