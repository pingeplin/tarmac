import CoreGraphics
import Foundation

/// The size of a capture's picture (spec 2612.0002): 2 px for each point of
/// the card's body across, whatever the board zoom and the screen. WebKit
/// takes the height from the aspect of the snapshot's rect, the web view's
/// bounds floored to whole points, so the height is the view's, not the body's.
public struct CaptureSize: Equatable, Sendable {
    public static let pixelsPerPoint = 2

    /// W, the picture's target width in pixels.
    public let width: Int

    /// For a card whose tile is `tile` in board points.
    public init(tile: CGSize) {
        width = Int((CardBox.body(of: tile).size.width * CGFloat(Self.pixelsPerPoint)).rounded())
    }

    /// The `snapshotWidth` that gives W pixels at a backing `scale`.
    public func snapshotWidth(scale: Double) -> Double { Double(width) / scale }

    /// The rect a snapshot names: the view's bounds floored to whole points.
    /// The page lays out in floor(view) CSS px, so a larger rect shows a strip
    /// of page background (half points are not enough on 2x; measured).
    public static func snapshotRect(bounds: CGSize) -> CGSize {
        CGSize(width: bounds.width.rounded(.down), height: bounds.height.rounded(.down))
    }

    /// The height WebKit gives a `width`-px picture of `rect` (the whole-point
    /// rect the snapshot names) at `snapshotWidth`: d x floor(snapshotWidth x
    /// rect height / rect width), d being the image's pixels per whole point
    /// of width (measured: the window's scale, and out of a window the scale of
    /// the display the view was last in a window on). None for a rect with no area.
    public static func height(width: Int, rect: CGSize, snapshotWidth: Double) -> Int? {
        let points = snapshotWidth.rounded(.down)
        guard rect.width > 0, rect.height > 0, points > 0 else { return nil }
        let scale = max(1, (Double(width) / points).rounded())
        return Int(scale * (snapshotWidth * rect.height / rect.width).rounded(.down))
    }

    /// Either side may come out 1 px off W and `height(width:rect:snapshotWidth:)` for its width.
    public func accepts(width: Int, height: Int, rect: CGSize, snapshotWidth: Double) -> Bool {
        guard let expected = Self.height(width: width, rect: rect, snapshotWidth: snapshotWidth) else { return false }
        return abs(width - self.width) <= 1 && abs(height - expected) <= 1
    }

    /// The backing scale a capture starts from: the card's window's, else the
    /// main screen's, else 2. A wrong guess costs one retake (`scale(imageWidth:snapshotWidth:)`).
    public static func backingScale(window: Double?, screen: Double?) -> Double { window ?? screen ?? 2 }

    /// The scale an image of `imageWidth` pixels shows for `snapshotWidth`.
    public static func scale(imageWidth: Int, snapshotWidth: Double) -> Double {
        Double(imageWidth) / snapshotWidth
    }

    public enum Reply: Equatable, Sendable {
        /// The app-leg `capture_ok`, which fits in one frame.
        case send(Message)
        case refuse(String)
    }

    /// The app-leg reply, refused when its payload is over the frame limit:
    /// it carries `req_id` as well as `board_id`, so it is the larger leg.
    /// The size is counted with no PNG in it, the PNG's own bytes and the
    /// head a `bin 32` gives them over an empty `bin 8`: exact for a PNG
    /// near the limit, 2 or 3 bytes over for one of under 64 KiB.
    public static func reply(
        reqID: UInt64, boardID: String, png: Data, width: Int, height: Int, animating: Bool
    ) -> Reply {
        func message(_ png: Data) -> Message {
            .captureOK(
                reqID: reqID, boardID: boardID, png: png, width: width, height: height, scale: pixelsPerPoint,
                animating: animating)
        }
        guard message(Data()).encodedPayload().count + 3 + png.count <= Framing.maxFrameLength else {
            return .refuse("the picture is too large (\(width)x\(height) px)")
        }
        return .send(message(png))
    }
}
