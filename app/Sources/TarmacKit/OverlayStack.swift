/// The overlays stacked over the board, and which covers which. Cases are in
/// the order `desktop/src/App.tsx` mounts them, which is what breaks a tie.
///
/// The status bar is not here: it sits below the board area, not over it. Nor
/// are the pills that could not clear a card, which go inside the board, under
/// its cards.
public enum OverlayStack: CaseIterable, Sendable {
    case zoomControl, minimap, hints, toasts, switcher, inbox, update

    /// The overlay's `z-index` in `desktop/src/theme/chrome.css`. The switcher's
    /// veil (79) and panel (80) are one view here. The inbox panel (2611.0013)
    /// has none either: over the pills, the zoom control and the minimap,
    /// under the toasts and the switcher. Nor has the update panel (2612.0006):
    /// over the zoom control, under the inbox.
    public var zIndex: Int {
        switch self {
        case .zoomControl, .minimap: return 50
        case .hints: return 40
        case .toasts: return 70
        case .switcher: return 80
        case .inbox: return 60
        case .update: return 55
        }
    }

    /// The corner chrome drawn over the pills, which the pills keep clear of.
    /// The inbox narrows the pills' area instead; the switcher covers the
    /// whole board.
    public static var pillChrome: [OverlayStack] {
        backToFront.filter { $0.isCorner && $0.zIndex > hints.zIndex }
    }

    private var isCorner: Bool {
        switch self {
        case .zoomControl, .minimap, .update, .toasts: true
        case .hints, .switcher, .inbox: false
        }
    }

    public static var backToFront: [OverlayStack] {
        allCases.enumerated()
            .sorted { ($0.element.zIndex, $0.offset) < ($1.element.zIndex, $1.offset) }
            .map(\.element)
    }
}
