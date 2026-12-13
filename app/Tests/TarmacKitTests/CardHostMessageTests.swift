import XCTest

@testable import TarmacKit

/// The host → shim messages of an HTML card (`card_shim.js` message listener)
/// and the cull polarity that feeds one of them (spec 2609.0002 "Cull message polarity matches visibility").
final class CardHostMessageTests: XCTestCase {
    func testZoomCarriesTheFactorAsZ() {
        XCTAssertEqual(CardHostMessage.zoom(3).json, #"{"tarmac":"zoom","z":3}"#)
        XCTAssertEqual(CardHostMessage.zoom(1.5).json, #"{"tarmac":"zoom","z":1.5}"#)
    }

    /// The shim acts only on a real boolean, so the payload must not be 0/1.
    func testCullCarriesARealBoolean() {
        XCTAssertEqual(CardHostMessage.cull(true).json, #"{"tarmac":"cull","culled":true}"#)
        XCTAssertEqual(CardHostMessage.cull(false).json, #"{"tarmac":"cull","culled":false}"#)
    }

    /// 2610.0004 "ScrollTo host message encodes y".
    func testScrollToCarriesThePositionAsY() {
        XCTAssertEqual(CardHostMessage.scrollTo(300).json, #"{"tarmac":"scrollTo","y":300}"#)
        XCTAssertEqual(CardHostMessage.scrollTo(132.5).json, #"{"tarmac":"scrollTo","y":132.5}"#)
    }

    /// 2610.0010 "Fonts host message has the exact JSON".
    func testFontsCarriesTheVariablesUnderVars() throws {
        let fonts = CardFontVariables(interfaceFamily: nil, documentFamily: nil, documentSize: 14)
        let json = CardHostMessage.fonts(fonts).json
        XCTAssertEqual(json, #"{"tarmac":"fonts","vars":"# + fonts.json + "}")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(object["tarmac"] as? String, "fonts")
    }

    /// 2612.0002 "Host messages for a capture encode", and the ask's id of
    /// "Answer goes to the ask with its id".
    func testHostMessagesForACaptureEncode() throws {
        XCTAssertEqual(
            CardHostMessage.capture(open: true, drawn: false).json, #"{"tarmac":"capture","open":true,"drawn":false}"#)
        XCTAssertEqual(
            CardHostMessage.capture(open: false, drawn: true).json, #"{"tarmac":"capture","open":false,"drawn":true}"#)
        XCTAssertEqual(CardHostMessage.tick(within: 984, round: 3).json, #"{"tarmac":"tick","within":984,"round":3}"#)
        XCTAssertEqual(CardHostMessage.tick(within: 12.5, round: 4).json, #"{"tarmac":"tick","within":12.5,"round":4}"#)
        XCTAssertEqual(CardHostMessage.preSnapshot.json, #"{"tarmac":"preSnapshot"}"#)
        XCTAssertEqual(CardHostMessage.ask(within: 1000, id: 7).json, #"{"tarmac":"ask","within":1000,"id":7}"#)
        for message in [
            CardHostMessage.capture(open: true, drawn: true), .tick(within: 1, round: 1), .preSnapshot,
            .ask(within: 1, id: 1),
        ] {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(message.json.utf8)) as? [String: Any])
            XCTAssertNotNil(object["tarmac"] as? String, message.json)
        }
    }

    /// 2610.0004 "ScrollTo host message encodes y".
    /// 2610.0002 "Card host message has only zoom and cull", as 2610.0004 and 2610.0010 leave it: the wheel is the
    /// web view's, not a message, and a held thumb says where the root goes.
    /// 2612.0002 adds the four capture messages. Another case does not compile here.
    func test2610_0004S10TheHostSaysAZoomACullOrAScrollTo() {
        func names(_ message: CardHostMessage) -> String {
            switch message {
            case .zoom: "zoom"
            case .cull: "cull"
            case .scrollTo: "scrollTo"
            case .fonts: "fonts"
            case .capture: "capture"
            case .tick: "tick"
            case .preSnapshot: "preSnapshot"
            case .ask: "ask"
            }
        }
        XCTAssertEqual(names(.zoom(3)), "zoom")
        XCTAssertEqual(names(.cull(true)), "cull")
        XCTAssertEqual(names(.scrollTo(0)), "scrollTo")
        XCTAssertEqual(
            names(.fonts(CardFontVariables(interfaceFamily: nil, documentFamily: nil, documentSize: 14))), "fonts")
    }

    // MARK: - cull polarity (2609.0002)

    /// 2609.0002 "Cull message polarity matches visibility".
    func testACulledCardIsOneThatIsNotVisible() {
        XCTAssertEqual(CardHostMessage.cull(CardCull.isCulled(visible: false)), .cull(true))
        XCTAssertEqual(CardHostMessage.cull(CardCull.isCulled(visible: true)), .cull(false))
    }
}
