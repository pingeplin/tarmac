import CoreGraphics
import Foundation
import XCTest

@testable import TarmacKit

final class CaptureSizeTests: XCTestCase {
    func testAWholeCardGivesTwicePerPointOfItsBody() {
        let size = CaptureSize(tile: CGSize(width: 600, height: 400))
        XCTAssertEqual([size.width, size.height], [1196, 736])
    }

    /// 2612.0002 "Capture size rounds a fractional card".
    func testCaptureSizeRoundsAFractionalCard() {
        let size = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        XCTAssertEqual([size.width, size.height], [1197, 737], "W x H")
        XCTAssertEqual(size.snapshotWidth(scale: 1), 1197, "snapshotWidth at scale 1")
        XCTAssertEqual(size.snapshotWidth(scale: 2), 598.5, "snapshotWidth at scale 2")
        XCTAssertTrue(size.accepts(width: 1196, height: 738), "1196 x 738")
        XCTAssertTrue(size.accepts(width: 1197, height: 737), "1197 x 737")
        XCTAssertFalse(size.accepts(width: 1195, height: 737), "1195 x 737")
        XCTAssertFalse(size.accepts(width: 1197, height: 739), "1197 x 739")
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
