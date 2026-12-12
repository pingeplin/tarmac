import CoreGraphics
import Foundation

/// The size of a capture's picture (spec 2612.0002): 2 px for each point of
/// the card's body across, whatever the board zoom and the screen. WebKit
/// takes the height from the web view's aspect, which `ScreenSpaceHost` snaps
/// to whole pixels, so the height is the view's, not the body's.
public struct CaptureSize: Equatable, Sendable {
    public static let pixelsPerPoint = 2

    /// W, the picture's target width in pixels.
    public let width: Int

    /// For a card whose tile is `tile` in board points.
    public init(tile: CGSize) {
        width = Int((CardBox.body(of: tile).size.width * CGFloat(Self.pixelsPerPoint)).rounded())
    }

    /// The height of a W-wide picture of a web view of `view`'s aspect; none
    /// for a view with no area, which no picture matches.
    public func height(view: CGSize) -> Int? {
        guard view.width > 0, view.height > 0 else { return nil }
        return Int((CGFloat(width) * view.height / view.width).rounded())
    }

    /// The `snapshotWidth` that gives W pixels at a backing `scale`.
    public func snapshotWidth(scale: Double) -> Double { Double(width) / scale }

    /// Either side may come out 1 px off W and the height WebKit gives for
    /// `snapshotWidth` (W at 1x when none is named): scale x floor(point
    /// height), the scale being the image's pixels per whole point of width.
    /// On 2x that floor is up to 2 px under round(W x aspect) (measured).
    public func accepts(width: Int, height: Int, view: CGSize, snapshotWidth: Double? = nil) -> Bool {
        guard self.height(view: view) != nil else { return false }
        let points = snapshotWidth ?? Double(self.width)
        let scale = max(1, (Double(width) / points.rounded(.down)).rounded())
        let expected = Int(scale * (points * view.height / view.width).rounded(.down))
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
        /// The app-leg `capture_ok` payload, which fits in one frame.
        case send(Data)
        case refuse(String)
    }

    /// The app-leg reply, refused when its payload is over the frame limit:
    /// it carries `req_id` as well as `board_id`, so it is the larger leg.
    public static func reply(
        reqID: UInt64, boardID: String, png: Data, width: Int, height: Int, animating: Bool
    ) -> Reply {
        let payload = Message.captureOK(
            reqID: reqID, boardID: boardID, png: png, width: width, height: height, scale: pixelsPerPoint,
            animating: animating
        ).encodedPayload()
        guard payload.count <= Framing.maxFrameLength else {
            return .refuse("the picture is too large (\(width)x\(height) px)")
        }
        return .send(payload)
    }
}
