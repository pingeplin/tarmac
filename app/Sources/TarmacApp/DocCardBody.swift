import AppKit
import TarmacKit
import WebKit

/// The body of a doc card: a markdown doc or an HTML card, by the doc's path.
@MainActor
protocol DocCardBody: NSView {
    /// Shows the doc as it is on disk now. `lastChangedMs` is its change time
    /// as the daemon last reported it.
    func refresh(lastChangedMs: UInt64?)

    func setBoardZoom(_ zoom: CGFloat)

    /// The card's chrome around the body has been laid out again.
    func placementChanged()

    /// Where the doc is scrolled to, or nil once what it reported is gone: a
    /// reload, a web process that terminated.
    var onScrollChanged: ((ScrollMetrics?) -> Void)? { get set }

    /// The height, in the body's own units, that an overlay of its own hides
    /// at its bottom; the scroll thumb's track ends above it.
    var scrollCover: CGFloat { get }
    var onScrollCoverChanged: (() -> Void)? { get set }

    /// Scrolls the doc to `offset`, in the unit of the metrics it reports.
    func scroll(to offset: Double)

    /// The pid of the web content process that draws the doc, nil when it is
    /// not known (`WKWebView.webProcessID`).
    var webProcessID: Int32? { get }

    /// The web view whose picture a capture takes (spec 2612.0002).
    var captureView: WKWebView { get }

    /// The number of the current load: the card document's for an HTML
    /// card, its page's for a markdown card (spec 2612.0002).
    var loads: Int { get }
}

@MainActor
enum DocCardBodies {
    static func make(path: String) -> any DocCardBody {
        switch DocKind(path: path) {
        case .markdown: return DocWebView(path: path)
        case .html: return HTMLCardView(path: path)
        }
    }
}
