/// What the update panel shows (spec 2612.0006). The app draws it as it is.
public struct UpdatePanel: Equatable, Sendable {
    public enum Progress: Equatable, Sendable {
        case moving
        case fraction(Double)
    }

    public enum Button: String, Sendable {
        case update, later, skip, cancel, ok

        public var title: String {
            switch self {
            case .update: "Update"
            case .later: "Later"
            case .skip: "Skip This Version"
            case .cancel: "Cancel"
            case .ok: "OK"
            }
        }

        /// Drawn stronger than the others.
        public var isMain: Bool { self == .update || self == .ok }
    }

    public struct Link: Equatable, Sendable {
        public let title: String
        public let url: String

        private static let releases = "https://github.com/pingeplin/tarmac/releases"

        static func whatsNew(_ version: String) -> Link {
            Link(title: "What's new ↗", url: "\(releases)/tag/v\(version)")
        }

        static let downloadPage = Link(title: "Download page ↗", url: "\(releases)/latest")
    }

    public var title: String
    public var body: String?
    public var progress: Progress?
    public var detail: String?
    /// Shown as code.
    public var path: String?
    public var buttons: [Button] = []
    public var link: Link?
}
