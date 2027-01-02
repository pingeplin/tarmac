import CoreGraphics
import XCTest

@testable import TarmacKit

/// A fly is a 300 ms ease-in-out of zoom and center together.
final class BoardFlyTests: XCTestCase {
    private let fly = BoardFly(
        from: BoardViewport(zoom: 0.5, cx: 0, cy: 100),
        to: BoardViewport(zoom: 1.5, cx: 400, cy: -100)
    )

    func testAFlyLastsThreeHundredMilliseconds() {
        XCTAssertEqual(BoardFly.durationMs, 300)
    }

    func testTheEaseStartsAndEndsAtRestAndIsSymmetric() {
        XCTAssertEqual(BoardFly.easeInOutQuad(0), 0)
        XCTAssertEqual(BoardFly.easeInOutQuad(1), 1)
        XCTAssertEqual(BoardFly.easeInOutQuad(0.5), 0.5)
        XCTAssertEqual(BoardFly.easeInOutQuad(0.25), 0.125)
        XCTAssertEqual(BoardFly.easeInOutQuad(0.75), 0.875)
    }

    /// Either side of the midpoint the two halves give different values, which
    /// pins where one hands over to the other.
    func testShortOfTheMidpointTheEaseIsStillAccelerating() {
        XCTAssertEqual(BoardFly.easeInOutQuad(0.4), 0.32, accuracy: 1e-12)
    }

    func testPastTheMidpointTheEaseIsAlreadyDecelerating() {
        XCTAssertEqual(BoardFly.easeInOutQuad(0.6), 0.68, accuracy: 1e-12)
    }

    func testItStartsAtTheOrigin() {
        XCTAssertEqual(fly.viewport(atElapsedMs: 0), fly.from)
    }

    func testAQuarterOfTheWayThroughItHasCoveredAnEighth() {
        XCTAssertEqual(fly.viewport(atElapsedMs: 75), BoardViewport(zoom: 0.625, cx: 50, cy: 75))
    }

    func testHalfwayThroughItIsHalfwayThere() {
        XCTAssertEqual(fly.viewport(atElapsedMs: 150), BoardViewport(zoom: 1, cx: 200, cy: 0))
    }

    func testItLandsExactlyOnTheTarget() {
        XCTAssertEqual(fly.viewport(atElapsedMs: 300), fly.to)
    }

    /// A late frame must not overshoot or drift off the target.
    func testPastTheEndItStaysOnTheTarget() {
        XCTAssertEqual(fly.viewport(atElapsedMs: 900), fly.to)
    }

    func testBeforeTheStartItStaysAtTheOrigin() {
        XCTAssertEqual(fly.viewport(atElapsedMs: -16), fly.from)
    }

    func testItIsFinishedOnlyOnceTheFullDurationHasElapsed() {
        XCTAssertFalse(fly.isFinished(atElapsedMs: 0))
        XCTAssertFalse(fly.isFinished(atElapsedMs: 299.9))
        XCTAssertTrue(fly.isFinished(atElapsedMs: 300))
        XCTAssertTrue(fly.isFinished(atElapsedMs: 450))
    }

    // MARK: - Destinations

    func testAFlyToACardLandsOnItsCenterAtFullSize() {
        XCTAssertEqual(
            BoardFly.destination(showing: CGRect(x: 100, y: 200, width: 300, height: 100)),
            BoardViewport(zoom: 1, cx: 250, cy: 250)
        )
    }

    func testAFlyToACardOffTheDiagonalKeepsItsAxesApart() {
        XCTAssertEqual(
            BoardFly.destination(showing: CGRect(x: 100, y: 200, width: 300, height: 200)),
            BoardViewport(zoom: 1, cx: 250, cy: 300)
        )
    }

    // MARK: - Revealing a card

    /// A 1000 × 600 view at 100 %: the world from (0, 0) to (1000, 600).
    private let viewport = BoardViewport(zoom: 1, cx: 500, cy: 300)
    private let viewSize = CGSize(width: 1000, height: 600)

    private func reveal(_ card: CGRect) -> BoardViewport? {
        BoardFly.destination(revealing: card, from: viewport, viewSize: viewSize)
    }

    func testRevealingACardFullyOnScreenMovesNothing() {
        XCTAssertNil(reveal(CGRect(x: 100, y: 100, width: 400, height: 300)))
    }

    func testRevealingACardThatTouchesTheEdgesFromInsideMovesNothing() {
        XCTAssertNil(reveal(CGRect(x: 0, y: 0, width: 1000, height: 600)))
    }

    func testRevealingACardCutAtTheRightPansOnlyUntilItsRightEdgeShows() {
        XCTAssertEqual(
            reveal(CGRect(x: 700, y: 100, width: 400, height: 300)), BoardViewport(zoom: 1, cx: 600, cy: 300))
    }

    func testRevealingACardCutAtTheLeftPansOnlyUntilItsLeftEdgeShows() {
        XCTAssertEqual(
            reveal(CGRect(x: -50, y: 100, width: 400, height: 300)), BoardViewport(zoom: 1, cx: 450, cy: 300))
    }

    func testRevealingACardCutAtTheBottomPansOnlyUntilItsBottomEdgeShows() {
        XCTAssertEqual(
            reveal(CGRect(x: 100, y: 350, width: 400, height: 300)), BoardViewport(zoom: 1, cx: 500, cy: 350))
    }

    func testRevealingACardCutAtTheTopPansOnlyUntilItsTopEdgeShows() {
        XCTAssertEqual(
            reveal(CGRect(x: 100, y: -20, width: 400, height: 300)), BoardViewport(zoom: 1, cx: 500, cy: 280))
    }

    func testRevealingACardFarOffScreenPansOnBothAxes() {
        XCTAssertEqual(
            reveal(CGRect(x: 5000, y: -4000, width: 400, height: 300)),
            BoardViewport(zoom: 1, cx: 4900, cy: -3700))
    }

    /// On screen the view covers 2000 × 1200 of the world at 50 %.
    func testRevealingKeepsTheZoomAndMeasuresTheViewInWorldUnits() {
        let halved = BoardViewport(zoom: 0.5, cx: 500, cy: 300)
        XCTAssertNil(
            BoardFly.destination(
                revealing: CGRect(x: 1100, y: 100, width: 400, height: 300), from: halved, viewSize: viewSize))
        XCTAssertEqual(
            BoardFly.destination(
                revealing: CGRect(x: 1200, y: 100, width: 400, height: 300), from: halved, viewSize: viewSize),
            BoardViewport(zoom: 0.5, cx: 600, cy: 300))
    }

    func testRevealingACardWiderThanTheViewShowsItsLeftEdge() {
        XCTAssertEqual(
            reveal(CGRect(x: 200, y: 100, width: 1200, height: 300)), BoardViewport(zoom: 1, cx: 700, cy: 300))
        XCTAssertEqual(
            reveal(CGRect(x: -100, y: 100, width: 1200, height: 300)), BoardViewport(zoom: 1, cx: 400, cy: 300))
    }

    func testRevealingACardTallerThanTheViewShowsItsTopEdge() {
        XCTAssertEqual(
            reveal(CGRect(x: 100, y: 200, width: 400, height: 700)), BoardViewport(zoom: 1, cx: 500, cy: 500))
        XCTAssertEqual(
            reveal(CGRect(x: 100, y: -50, width: 400, height: 700)), BoardViewport(zoom: 1, cx: 500, cy: 250))
    }

    func testRevealingOnABoardWithNoSizeMovesNothing() {
        XCTAssertNil(
            BoardFly.destination(
                revealing: CGRect(x: 100, y: 100, width: 400, height: 300), from: viewport, viewSize: .zero))
    }
}
