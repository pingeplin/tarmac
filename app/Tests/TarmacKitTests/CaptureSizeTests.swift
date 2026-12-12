import CoreGraphics
import Foundation
import XCTest

@testable import TarmacKit

final class CaptureSizeTests: XCTestCase {
    func testAWholeCardGivesTwicePerPointOfItsBody() {
        let size = CaptureSize(tile: CGSize(width: 600, height: 400))
        XCTAssertEqual([size.width, size.height(view: CGSize(width: 598, height: 368))], [1196, 736])
    }

    /// 2612.0002 "Height follows the view's aspect": the 392 x 310 card
    /// (780 px wide) in the web view sizes measured at board zooms 0.25,
    /// 0.3, 0.45, 0.75, 0.5 and 1 on a 1x display.
    func testHeightFollowsTheViewsAspect() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let measured: [(CGSize, Int)] = [
            (CGSize(width: 98, height: 69), 549), (CGSize(width: 117, height: 83), 553),
            (CGSize(width: 176, height: 125), 554), (CGSize(width: 293, height: 208), 554),
            (CGSize(width: 195, height: 139), 556), (CGSize(width: 390, height: 278), 556),
        ]
        for (view, height) in measured {
            XCTAssertEqual(size.height(view: view), height, "\(view)")
            XCTAssertTrue(size.accepts(width: 780, height: height, view: view), "\(view)")
        }
    }

    /// 2612.0002 "Size bound is measured per view": a 780 x 549 picture of
    /// the 98 x 69 view (zoom 0.25) is 7 px off the body's 556 and is
    /// accepted; 1 px off the view's height is the bound.
    func testSizeBoundIsMeasuredPerView() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let view = CGSize(width: 98, height: 69)
        XCTAssertTrue(size.accepts(width: 780, height: 549, view: view), "the view's height")
        XCTAssertTrue(size.accepts(width: 780, height: 550, view: view), "1 px over")
        XCTAssertFalse(size.accepts(width: 780, height: 556, view: view), "the body's height")
        XCTAssertFalse(size.accepts(width: 780, height: 551, view: view), "2 px over")
        XCTAssertFalse(size.accepts(width: 778, height: 549, view: view), "2 px narrow")
        XCTAssertTrue(size.accepts(width: 780, height: 548, view: view), "1 px under")
        XCTAssertFalse(size.accepts(width: 780, height: 547, view: view), "2 px under")
        XCTAssertTrue(size.accepts(width: 781, height: 549, view: view), "1 px wide")
        XCTAssertFalse(size.accepts(width: 782, height: 549, view: view), "2 px wide")
    }

    /// 2612.0002 "Size bound is measured per view": the heights WebKit gave
    /// at board zoom 0.45, 0.6 and 0.75, each 1 px under the rule.
    func testTheMeasuredHeightsAreAccepted() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let measured: [(CGSize, Int)] = [
            (CGSize(width: 176, height: 125), 553), (CGSize(width: 234, height: 167), 556),
            (CGSize(width: 293, height: 208), 553),
        ]
        for (view, height) in measured {
            XCTAssertTrue(size.accepts(width: 780, height: height, view: view), "\(view)")
        }
    }

    /// 2612.0002 "Size bound is measured per view", on a 2x screen: WebKit
    /// gives scale x floor(point height), so a fraction of .75 or more is
    /// 2 px under round(W x aspect). Measured: a 390 x 278 view asked at 784
    /// gave 1568 x 1116 (558.85 points high); at 390.5 it gave 780 x 548.
    func testATwoTimesPictureFloorsItsPointHeight() {
        let wide = CaptureSize(tile: CGSize(width: 786, height: 310))
        let view = CGSize(width: 390, height: 278)
        XCTAssertTrue(wide.accepts(width: 1568, height: 1116, view: view, snapshotWidth: 784))
        XCTAssertFalse(wide.accepts(width: 1568, height: 1113, view: view, snapshotWidth: 784), "3 px under")
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        let small = CGSize(width: 98, height: 69)
        XCTAssertTrue(size.accepts(width: 780, height: 548, view: small, snapshotWidth: 390.5))
        XCTAssertTrue(size.accepts(width: 780, height: 548, view: small, snapshotWidth: 390))
    }

    /// 2612.0002 "Size bound is measured per view": a view with no width
    /// gives no height to accept, and no trap.
    func testAViewWithNoWidthAcceptsNoPicture() {
        let size = CaptureSize(tile: CGSize(width: 392, height: 310))
        XCTAssertFalse(size.accepts(width: 780, height: 0, view: .zero))
        XCTAssertFalse(size.accepts(width: 780, height: 556, view: CGSize(width: 0, height: 278)))
    }

    /// 2612.0002 "Capture size rounds a fractional card".
    func testCaptureSizeRoundsAFractionalCard() {
        let size = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        let body = CGSize(width: 598.4, height: 368.6)
        XCTAssertEqual([size.width, size.height(view: body)], [1197, 737], "W x H")
        XCTAssertEqual(size.snapshotWidth(scale: 1), 1197, "snapshotWidth at scale 1")
        XCTAssertEqual(size.snapshotWidth(scale: 2), 598.5, "snapshotWidth at scale 2")
        XCTAssertTrue(size.accepts(width: 1196, height: 738, view: body), "1196 x 738")
        XCTAssertTrue(size.accepts(width: 1197, height: 737, view: body), "1197 x 737")
        XCTAssertFalse(size.accepts(width: 1195, height: 737, view: body), "1195 x 737")
        XCTAssertFalse(size.accepts(width: 1197, height: 739, view: body), "1197 x 739")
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
    func testAppRefusesAnOversizedPicture() throws {
        let probe = 100_000
        guard case .send(let probed) = reply(png: Data(count: probe)) else { return XCTFail("a small picture") }
        let fits = Framing.maxFrameLength - (probed.count - probe)

        guard case .send(let payload) = reply(png: Data(count: fits)) else {
            return XCTFail("a reply of exactly the limit is refused")
        }
        XCTAssertEqual(payload.count, Framing.maxFrameLength)
        XCTAssertEqual(
            try Message.decode(payload: payload),
            .captureOK(
                reqID: 7, boardID: "board-12", png: Data(count: fits), width: 1196, height: 736, scale: 2,
                animating: true))

        XCTAssertEqual(reply(png: Data(count: fits + 1)), .refuse("the picture is too large (1196x736 px)"))
    }
}
