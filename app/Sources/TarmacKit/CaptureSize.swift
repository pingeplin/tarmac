import CoreGraphics
import Foundation

/// The size of a capture's picture (spec 2612.0002): 2 px for each point of
/// the card's body, whatever the board zoom and the screen.
public struct CaptureSize: Equatable, Sendable {
    public static let pixelsPerPoint = 2

    /// W × H, the picture's target size in pixels.
    public let width: Int
    public let height: Int

    /// For a card whose tile is `tile` in board points.
    public init(tile: CGSize) {
        let body = CardBox.body(of: tile).size
        width = Int((body.width * CGFloat(Self.pixelsPerPoint)).rounded())
        height = Int((body.height * CGFloat(Self.pixelsPerPoint)).rounded())
    }

    /// The `snapshotWidth` that gives W pixels at a backing `scale`.
    public func snapshotWidth(scale: Double) -> Double { Double(width) / scale }

    /// WebKit derives the height from the rect's aspect, so either side can
    /// come out 1 px off.
    public func accepts(width: Int, height: Int) -> Bool {
        abs(width - self.width) <= 1 && abs(height - self.height) <= 1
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
