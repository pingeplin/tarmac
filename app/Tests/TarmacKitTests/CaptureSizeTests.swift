import CoreGraphics
import Foundation
import XCTest

@testable import TarmacKit

final class CaptureSizeTests: XCTestCase {
    func testAWholeCardGivesTwicePerPointOfItsBody() {
        let size = CaptureSize(tile: CGSize(width: 600, height: 400))
        XCTAssertEqual(size.width, 1196)
        XCTAssertEqual(CaptureSize.height(width: 1196, rect: CGSize(width: 598, height: 368), snapshotWidth: 1196), 736)
    }

    /// 2612.0002 "Height follows the view's aspect": the 392 x 310 card
    /// (780 px wide) in the web view sizes measured at board zooms 0.25,
    /// 0.3, 0.45, 0.75, 0.5 and 1 on a 1x display, at `snapshotWidth` 780.
    func testHeightFollowsTheViewsAspect() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let measured: [(CGSize, Int)] = [
            (CGSize(width: 98, height: 69), 549), (CGSize(width: 117, height: 83), 553),
            (CGSize(width: 176, height: 125), 553), (CGSize(width: 293, height: 208), 553),
            (CGSize(width: 195, height: 139), 556), (CGSize(width: 390, height: 278), 556),
        ]
        for (rect, height) in measured {
            XCTAssertEqual(CaptureSize.height(width: 780, rect: rect, snapshotWidth: 780), height, "\(rect)")
            XCTAssertTrue(size.accepts(width: 780, height: height, rect: rect, snapshotWidth: 780), "\(rect)")
        }
    }

    /// 2612.0002 "Size bound is measured per view": a 780 x 549 picture of
    /// the 98 x 69 view (zoom 0.25) is 7 px off the body's 556 and is
    /// accepted; 1 px off the view's height is the bound.
    func testSizeBoundIsMeasuredPerView() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let view = CGSize(width: 98, height: 69)
        XCTAssertTrue(size.accepts(width: 780, height: 549, rect: view, snapshotWidth: 780), "the view's height")
        XCTAssertTrue(size.accepts(width: 780, height: 550, rect: view, snapshotWidth: 780), "1 px over")
        XCTAssertFalse(size.accepts(width: 780, height: 556, rect: view, snapshotWidth: 780), "the body's height")
        XCTAssertFalse(size.accepts(width: 780, height: 551, rect: view, snapshotWidth: 780), "2 px over")
        XCTAssertFalse(size.accepts(width: 778, height: 549, rect: view, snapshotWidth: 780), "2 px narrow")
        XCTAssertTrue(size.accepts(width: 780, height: 548, rect: view, snapshotWidth: 780), "1 px under")
        XCTAssertFalse(size.accepts(width: 780, height: 547, rect: view, snapshotWidth: 780), "2 px under")
        XCTAssertTrue(size.accepts(width: 781, height: 549, rect: view, snapshotWidth: 780), "1 px wide")
        XCTAssertFalse(size.accepts(width: 782, height: 549, rect: view, snapshotWidth: 780), "2 px wide")
    }

    /// 2612.0002 "Size bound is measured per view": the heights WebKit gave
    /// at board zoom 0.45, 0.6 and 0.75, each 1 px under the rule.
    func testTheMeasuredHeightsAreAccepted() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let measured: [(CGSize, Int)] = [
            (CGSize(width: 176, height: 125), 553), (CGSize(width: 234, height: 167), 556),
            (CGSize(width: 293, height: 208), 553),
        ]
        for (rect, height) in measured {
            XCTAssertTrue(size.accepts(width: 780, height: height, rect: rect, snapshotWidth: 780), "\(rect)")
        }
    }

    /// 2612.0002 "Size bound is measured per view", on a 2x screen: WebKit
    /// gives scale x floor(point height), so a fraction of .75 or more is
    /// 2 px under round(W x aspect). Measured: a 390 x 278 view asked at 784
    /// gave 1568 x 1116 (558.85 points high); at 390.5 it gave 780 x 548.
    func testATwoTimesPictureFloorsItsPointHeight() {
        let wide = CaptureSize(tile: CGSize(width: 786, height: 310))
        let view = CGSize(width: 390, height: 278)
        XCTAssertTrue(wide.accepts(width: 1568, height: 1116, rect: view, snapshotWidth: 784))
        XCTAssertFalse(wide.accepts(width: 1568, height: 1113, rect: view, snapshotWidth: 784), "3 px under")
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let small = CGSize(width: 98, height: 69)
        XCTAssertTrue(size.accepts(width: 780, height: 548, rect: small, snapshotWidth: 390.5))
        XCTAssertTrue(size.accepts(width: 780, height: 548, rect: small, snapshotWidth: 390))
    }

    /// 2612.0002 "Size bound is measured per view": the pictures stand-alone
    /// probes 4 and 5 measured, for the whole-point rect of the view: W ±1
    /// wide and d x floor(snapshotWidth x rect height / rect width) high, d
    /// being 2 in a 2x window. Out of a window the probes' view gave d 1, in
    /// probe 5 after a shot in a 2x window; in the app d followed the last
    /// window.
    func testMeasuredPicturesAreAccepted() {
        let rows: [(tile: CGFloat, rect: CGSize, snapshotWidth: Double, picture: (Int, Int), label: String)] = [
            (99, CGSize(width: 97, height: 69), 194, (194, 138), "1x, a 97.5 x 69.5 view"),
            (392, CGSize(width: 390, height: 278), 780, (780, 556), "1x, a 390 x 278.75 view"),
            (786, CGSize(width: 390, height: 278), 784, (1568, 1116), "2x window"),
            (392, CGSize(width: 98, height: 69), 390, (780, 548), "2x window, d 2"),
            (392.5, CGSize(width: 98, height: 69), 390.5, (780, 548), "2x window, odd W 781"),
            (392, CGSize(width: 98, height: 69), 780, (780, 549), "out of a window on a 2x Mac, the retake"),
        ]
        for row in rows {
            let size = CaptureSize(tile: CGSize(width: row.tile, height: 310))
            XCTAssertTrue(
                size.accepts(
                    width: row.picture.0, height: row.picture.1, rect: row.rect, snapshotWidth: row.snapshotWidth),
                row.label)
        }
    }

    /// Out of a window on a 2x Mac a guess of 2 asks for 390 and gets
    /// 390 x 274 (measured), the wrong width, and 2 px off the floor is refused.
    func testMeasuredPicturesOffTheRuleAreRefused() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let rect = CGSize(width: 98, height: 69)
        XCTAssertFalse(size.accepts(width: 390, height: 274, rect: rect, snapshotWidth: 390), "the wrong width")
        let wide = CaptureSize(tile: CGSize(width: 786, height: 310))
        let view = CGSize(width: 390, height: 278)
        XCTAssertFalse(wide.accepts(width: 1568, height: 1118, rect: view, snapshotWidth: 784), "round, 2 px over")
        XCTAssertFalse(wide.accepts(width: 1568, height: 1114, rect: view, snapshotWidth: 784), "2 px under")
    }

    /// 2612.0002 "Size bound is measured per view": a view with no width
    /// gives no height to accept, and no trap.
    func testAViewWithNoWidthAcceptsNoPicture() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        XCTAssertFalse(size.accepts(width: 780, height: 0, rect: .zero, snapshotWidth: 780))
        XCTAssertFalse(size.accepts(width: 780, height: 556, rect: CGSize(width: 0, height: 278), snapshotWidth: 780))
        XCTAssertFalse(size.accepts(width: 780, height: 0, rect: CGSize(width: 98, height: 0), snapshotWidth: 780))
        XCTAssertFalse(size.accepts(width: 1, height: 1, rect: CGSize(width: 98, height: 69), snapshotWidth: 0.5))
    }

    /// 2612.0002 "Left board capture reaches the edges": the snapshot names
    /// the view's bounds floored to whole points, on 1x and on 2x alike.
    func testTheSnapshotRectIsTheViewsWholePoints() {
        XCTAssertEqual(
            CaptureSize.snapshotRect(bounds: CGSize(width: 97.5, height: 69.5)), CGSize(width: 97, height: 69))
        XCTAssertEqual(
            CaptureSize.snapshotRect(bounds: CGSize(width: 390, height: 278.75)), CGSize(width: 390, height: 278))
        XCTAssertEqual(CaptureSize.snapshotRect(bounds: CGSize(width: 0.5, height: 69)), CGSize(width: 0, height: 69))
    }

    /// 2612.0002 "Capture size rounds a fractional card": the body's view
    /// of 598.4 x 368.6 pt is snapped as its whole-point rect, 598 x 368.
    func testCaptureSizeRoundsAFractionalCard() {
        let size = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        let rect = CGSize(width: 598, height: 368)
        XCTAssertEqual(size.width, 1197, "W")
        XCTAssertEqual(CaptureSize.height(width: 1197, rect: rect, snapshotWidth: 1197), 736, "H")
        XCTAssertEqual(size.snapshotWidth(scale: 1), 1197, "snapshotWidth at scale 1")
        XCTAssertEqual(size.snapshotWidth(scale: 2), 598.5, "snapshotWidth at scale 2")
        XCTAssertTrue(size.accepts(width: 1196, height: 737, rect: rect, snapshotWidth: 1197), "1196 x 737")
        XCTAssertTrue(size.accepts(width: 1197, height: 736, rect: rect, snapshotWidth: 1197), "1197 x 736")
        XCTAssertFalse(size.accepts(width: 1195, height: 736, rect: rect, snapshotWidth: 1197), "1195 x 736")
        XCTAssertFalse(size.accepts(width: 1197, height: 738, rect: rect, snapshotWidth: 1197), "1197 x 738")
    }

    /// 2612.0002 "Scale is taken from the image".
    func testScaleIsTakenFromTheImage() {
        let size = CaptureSize(tile: CGSize(width: 600, height: 400))
        let first = size.snapshotWidth(scale: 1)
        XCTAssertEqual(first, 1196)

        let scale = CaptureSize.scale(imageWidth: 2392, snapshotWidth: first)

        XCTAssertEqual(scale, 2, "the scale")
        XCTAssertEqual(size.snapshotWidth(scale: scale), 598, "the next snapshotWidth")
    }

    private func reply(png: Data) -> CaptureSize.Reply {
        CaptureSize.reply(reqID: 7, boardID: "board-12", png: png, width: 1196, height: 736, animating: true)
    }

    /// The scale is the window's, else the main screen's, else 2.
    func testTheBackingScaleFallsBackToTwo() {
        XCTAssertEqual(CaptureSize.backingScale(window: 1, screen: 2), 1)
        XCTAssertEqual(CaptureSize.backingScale(window: nil, screen: 1), 1)
        XCTAssertEqual(CaptureSize.backingScale(window: nil, screen: nil), 2)
    }

    /// 2612.0002 "App refuses an oversized picture".
    func testAppRefusesAnOversizedPicture() {
        let probe = 100_000
        guard case .send(let probed) = reply(png: Data(count: probe)) else { return XCTFail("a small picture") }
        let fits = Framing.maxFrameLength - (probed.encodedPayload().count - probe)

        guard case .send(let message) = reply(png: Data(count: fits)) else {
            return XCTFail("a reply of exactly the limit is refused")
        }
        XCTAssertEqual(message.encodedPayload().count, Framing.maxFrameLength)
        XCTAssertEqual(
            message,
            .captureOK(
                reqID: 7, boardID: "board-12", png: Data(count: fits), width: 1196, height: 736, scale: 2,
                animating: true))

        XCTAssertEqual(reply(png: Data(count: fits + 1)), .refuse("the picture is too large (1196x736 px)"))
    }
}
