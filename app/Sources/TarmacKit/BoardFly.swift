import CoreGraphics

/// A fly: the board's viewport eased from one place to another over a fixed
/// time. The caller owns the clock and asks where the viewport is at a given
/// elapsed time, so an interrupted fly simply stops being asked.
public struct BoardFly: Equatable, Sendable {
    public static let durationMs: Double = 300

    public let from: BoardViewport
    public let to: BoardViewport

    public init(from: BoardViewport, to: BoardViewport) {
        self.from = from
        self.to = to
    }

    public static func easeInOutQuad(_ t: Double) -> Double {
        t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) * (-2 * t + 2) / 2
    }

    public func viewport(atElapsedMs elapsedMs: Double) -> BoardViewport {
        if isFinished(atElapsedMs: elapsedMs) { return to }
        let k = Self.easeInOutQuad(max(0, elapsedMs / Self.durationMs))
        return BoardViewport(
            zoom: from.zoom + (to.zoom - from.zoom) * k,
            cx: from.cx + (to.cx - from.cx) * k,
            cy: from.cy + (to.cy - from.cy) * k
        )
    }

    public func isFinished(atElapsedMs elapsedMs: Double) -> Bool {
        elapsedMs >= Self.durationMs
    }

    /// Where a fly to a card lands: on the card's center, at 100 %.
    public static func destination(showing card: CGRect) -> BoardViewport {
        BoardViewport(zoom: 1, cx: card.midX, cy: card.midY)
    }

    /// Where a fly that brings a whole card on screen lands: the shortest pan
    /// from `viewport`, at its zoom. On an axis where the card is bigger than
    /// the view, its left or top edge goes to the view's. Nil when the card is
    /// already fully on screen, or when the board has no size yet.
    public static func destination(
        revealing card: CGRect, from viewport: BoardViewport, viewSize: CGSize
    ) -> BoardViewport? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let target = BoardViewport(
            zoom: viewport.zoom,
            cx: center(viewport.cx, span: viewSize.width / viewport.zoom, revealing: card.minX...card.maxX),
            cy: center(viewport.cy, span: viewSize.height / viewport.zoom, revealing: card.minY...card.maxY)
        )
        return target == viewport ? nil : target
    }

    /// One axis of `destination(revealing:from:viewSize:)`, in world units.
    private static func center(
        _ center: CGFloat, span: CGFloat, revealing card: ClosedRange<CGFloat>
    ) -> CGFloat {
        let low = card.lowerBound + span / 2
        let high = card.upperBound - span / 2
        // `low` is applied last, so it wins when the card is longer than the span.
        return min(low, max(high, center))
    }
}
