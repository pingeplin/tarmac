import Foundation
import Sparkle
import TarmacKit

/// Sparkle's calls, as events of `UpdateNotice`, and the user's presses, as
/// answers to Sparkle (spec 2612.0006, D6). Every block of Sparkle's is called
/// once; only a press on Update answers *install*.
@MainActor
final class UpdateDriver: NSObject, SPUUserDriver {
    /// Tells the notice of an event and gives back what it became.
    private let tell: (UpdateNotice.Event) -> UpdateNotice

    /// The answer to the update that the panel offers.
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var cancellation: (() -> Void)?
    /// Cancel was pressed before Sparkle gave the block for it.
    private var cancelled = false

    init(tell: @escaping (UpdateNotice.Event) -> UpdateNotice) {
        self.tell = tell
    }

    /// A press on a button of the panel. The notice hears of it first, because
    /// an answer can call back at once.
    func press(_ button: UpdatePanel.Button) {
        switch button {
        case .update:
            _ = tell(.accepted)
            reply(.install)
        case .later:
            _ = tell(.later)
            reply(.dismiss)
        case .skip:
            _ = tell(.skipped)
            reply(.skip)
        case .cancel:
            _ = tell(.cancelled)
            cancelled = cancellation == nil
            cancellation.take()?()
        case .ok:
            _ = tell(.closed)
        }
    }

    /// A Cancel is good for the session it was pressed in.
    func sessionEnded() {
        cancelled = false
        cancellation = nil
        answer = nil
    }

    private func reply(_ choice: SPUUserUpdateChoice) {
        answer.take()?(choice)
    }

    private func offerCancel(_ block: @escaping () -> Void) {
        if cancelled {
            cancelled = false
            block()
        } else {
            cancellation = block
        }
    }

    // MARK: SPUUserDriver

    /// `SUEnableAutomaticChecks` in `Info.plist` answers this one.
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        offerCancel(cancellation)
    }

    /// A find that the panel does not offer is dismissed at once: held, it would
    /// stop the daily check (D2).
    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        cancellation = nil
        let found = UpdateNotice.Event.found(
            version: appcastItem.displayVersionString, byUser: state.userInitiated)
        if tell(found).isOffering { answer = reply } else { reply(.dismiss) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    /// The delegate's `updaterDidNotFindUpdate` tells the notice, because it
    /// speaks for a background check too.
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        _ = tell(.failed(codes: UpdateNotice.codes(of: error as NSError)))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        offerCancel(cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        _ = tell(.downloadExpects(expectedContentLength))
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        _ = tell(.downloadReceived(length))
    }

    func showDownloadDidStartExtractingUpdate() {
        cancellation = nil
        _ = tell(.unpacking)
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    /// Update was the consent (D5). After a Cancel that came too late, *skip*
    /// drops the staged update; the version itself is not skipped.
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(tell(.unpacking).isInstalling ? .install : .skip)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void
    ) {
        _ = tell(.unpacking)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        answer = nil
        cancellation = nil
        _ = tell(.dismissed)
    }

    func showUpdateInFocus() {}
}
