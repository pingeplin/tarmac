import Foundation

/// What the user sees of an update (spec 2612.0006): the mark in the status bar
/// and the one panel. It takes the user's presses and the updater's reports as
/// events and knows nothing of the updater itself. An event that has no meaning
/// in the present phase changes nothing.
public struct UpdateNotice: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// *Check for Updates…* or a click on the mark.
        case asked
        /// The updater now starts the check that was asked for.
        case checkStarted
        case found(version: String, byUser: Bool)
        case notFound
        case accepted, later, skipped, cancelled, closed
        case downloadExpects(UInt64)
        case downloadReceived(UInt64)
        case unpacking
        /// `codes`: see `codes(of:)`.
        case failed(codes: [Int])
        /// The updater closes what it showed.
        case dismissed
        /// The updater has no session open any more.
        case sessionEnded
    }

    private enum Phase: Equatable {
        case closed
        /// `kept`: the check waits until the updater has no session open. Until
        /// then every report belongs to the session before.
        case checking(kept: Bool)
        case available
        case downloading(received: UInt64, expected: UInt64)
        case installing
        case latest
        case failed(Failure)
    }

    private enum Failure {
        case feedSilent, feedUnverified, download, unverified, install
    }

    private let current: String
    private var newer: String?
    private var phase = Phase.closed

    public init(current: String) {
        self.current = current
    }

    /// A check that was asked for waits for its start.
    public var keepsRequest: Bool { phase == .checking(kept: true) }

    /// The panel waits for Update, Later or Skip.
    public var isOffering: Bool { phase == .available }

    /// The user pressed Update and did not cancel: the one consent to restart.
    public var isInstalling: Bool { phase == .installing }

    /// The user cancelled a check or a download of the session that is still open.
    /// Sparkle can give the block that cancels after the press.
    public private(set) var isCancelled = false

    public var mark: String? { newer.map { "↑ \($0) available" } }

    public mutating func handle(_ event: Event) {
        switch event {
        case .found(let version, _): newer = version
        case .notFound: newer = nil
        case .skipped where isOffering: newer = nil
        default: break
        }
        switch event {
        case .cancelled where phase == .checking(kept: false) || isDownloading: isCancelled = true
        case .checkStarted, .sessionEnded: isCancelled = false
        default: break
        }
        phase = next(event) ?? phase
    }

    private var isDownloading: Bool {
        if case .downloading = phase { true } else { false }
    }

    private func next(_ event: Event) -> Phase? {
        switch (phase, event) {
        case (.closed, .asked), (.latest, .asked), (.failed, .asked): .checking(kept: true)
        case (.checking(kept: true), .checkStarted): .checking(kept: false)
        case (.checking(kept: false), .found(_, byUser: true)): .available
        case (.checking(kept: false), .notFound): .latest
        case (.available, .accepted): .downloading(received: 0, expected: 0)
        case (.available, .later), (.available, .skipped): .closed
        case (.downloading(let received, _), .downloadExpects(let size)):
            .downloading(received: received, expected: size)
        case (.downloading(let received, let expected), .downloadReceived(let size)):
            .downloading(received: received + size, expected: expected)
        case (.downloading, .unpacking): .installing
        case (.checking, .cancelled), (.downloading, .cancelled): .closed
        case (.latest, .closed), (.failed, .closed): .closed
        case (.checking(kept: false), .failed(let codes)): .failed(Self.checkFailure(codes))
        case (.downloading, .failed): .failed(.download)
        case (.installing, .failed(let codes)): .failed(Self.isSignature(codes) ? .unverified : .install)
        case (.checking(kept: false), .dismissed), (.available, .dismissed), (.downloading, .dismissed),
            (.installing, .dismissed):
            .closed
        default: nil
        }
    }
}

// MARK: - Errors

extension UpdateNotice {
    /// Sparkle's codes in an error and in those under it, the outermost first.
    public static func codes(of error: NSError) -> [Int] {
        let under = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(codes) ?? []
        return (error.domain == "SUSparkleErrorDomain" ? [error.code] : []) + under
    }

    /// `SUSignatureError` and `SUValidationError`.
    private static func isSignature(_ codes: [Int]) -> Bool {
        codes.contains(3001) || codes.contains(3002)
    }

    private static func checkFailure(_ codes: [Int]) -> Failure {
        // SUAppcastParseError: a changed feed arrives as this one.
        if isSignature(codes) || codes.contains(1000) { return .feedUnverified }
        // The app runs from a disk image or a translocated path.
        if codes.contains(1003) || codes.contains(1005) { return .install }
        return .feedSilent
    }
}

// MARK: - The panel

extension UpdateNotice {
    /// Nil while the panel is closed.
    public func panel(runningTerminals: Int) -> UpdatePanel? {
        let version = newer ?? ""
        return switch phase {
        case .closed: nil
        case .checking: UpdatePanel(title: "Checking for updates", progress: .moving, buttons: [.cancel])
        case .available:
            UpdatePanel(
                title: "Tarmac \(version) is available", body: Self.restartText(runningTerminals),
                buttons: [.update, .later, .skip], link: .whatsNew(version))
        case .downloading(let received, let expected):
            UpdatePanel(
                title: "Downloading Tarmac \(version)", progress: Self.progress(received, of: expected),
                detail: Self.detail(received, of: expected), buttons: [.cancel])
        case .installing: UpdatePanel(title: "Installing. Tarmac will restart.", progress: .moving)
        case .latest: UpdatePanel(title: "Tarmac \(current) is the latest version.", buttons: [.ok])
        case .failed(let failure): panel(failure)
        }
    }

    private static func restartText(_ terminals: Int) -> String {
        switch terminals {
        case 0: "Updating restarts Tarmac."
        case 1:
            "Updating restarts Tarmac and your 1 running terminal. It reopens in its last folder, "
                + "and an agent that recorded a resume command resumes."
        default:
            "Updating restarts Tarmac and your \(terminals) running terminals. They reopen in their last folder, "
                + "and an agent that recorded a resume command resumes."
        }
    }

    private static func progress(_ received: UInt64, of expected: UInt64) -> UpdatePanel.Progress {
        expected == 0 ? .moving : .fraction(min(1, Double(received) / Double(expected)))
    }

    private static func detail(_ received: UInt64, of expected: UInt64) -> String {
        func megabytes(_ bytes: UInt64) -> String { "\(Int((Double(bytes) / 1_000_000).rounded())) MB" }
        return expected == 0
            ? megabytes(received) : "\(megabytes(min(received, expected))) of \(megabytes(expected))"
    }

    private func panel(_ failure: Failure) -> UpdatePanel {
        let (title, body, link): (String, String, UpdatePanel.Link?) =
            switch failure {
            case .feedSilent:
                (
                    "Could not check for updates",
                    "The update feed did not answer. Check your connection and try again.", nil
                )
            case .feedUnverified:
                ("Could not check for updates", "The update feed could not be verified, so it was not used.", nil)
            case .download:
                ("The download failed", "Nothing was installed. Your terminals are still running.", nil)
            case .unverified:
                (
                    "The update was not installed", "Tarmac could not verify that this update is genuine.",
                    .downloadPage
                )
            case .install:
                ("The update could not be installed", "You still have Tarmac \(current).", .downloadPage)
            }
        return UpdatePanel(title: title, body: body, buttons: [.ok], link: link)
    }
}

// MARK: - Dev builds

extension UpdateNotice {
    /// One state by its name (`TARMAC_DEV_UPDATE`), for a look at its screen in a
    /// build that has no updater.
    public static func dev(_ state: String, current: String) -> UpdateNotice? {
        let checking: [Event] = [.asked, .checkStarted]
        let offered = checking + [.found(version: "0.30.0", byUser: true)]
        let downloading = offered + [.accepted]
        let installing = downloading + [.unpacking]
        let received = Event.downloadReceived(13_000_000)
        let states: [String: [Event]] = [
            "mark": [.found(version: "0.30.0", byUser: false)],
            "checking": checking,
            "available": offered,
            "downloading": downloading + [.downloadExpects(31_000_000), received],
            "downloading-unknown": downloading + [received],
            "installing": installing,
            "latest": checking + [.notFound],
            "error-feed": checking + [.failed(codes: [2001])],
            "error-feed-verify": checking + [.failed(codes: [1000])],
            "error-download": downloading + [.failed(codes: [2001])],
            "error-verify": installing + [.failed(codes: [4005, 3002])],
            "error-install": installing + [.failed(codes: [4005])],
        ]
        return states[state].map { events in
            var notice = UpdateNotice(current: current)
            for event in events { notice.handle(event) }
            return notice
        }
    }
}
