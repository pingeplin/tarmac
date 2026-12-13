import JavaScriptCore
import XCTest

@testable import TarmacKit

/// The HTML card host page's script as it ships
/// (`TarmacApp/Resources/Web/card-host.js`), run with a stand-in page: what it
/// carries from the card's document to the app, and what it cuts first. What
/// it posts is read the way the app reads it, through `CardConsole`.
final class CardHostScriptTests: XCTestCase {
    private var context: JSContext!

    private func script() throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(
            contentsOf: app.appendingPathComponent("Sources/TarmacApp/Resources/Web/card-host.js"), encoding: .utf8
        )
    }

    override func setUpWithError() throws {
        try setUpContext()
    }

    private func setUpContext() throws {
        context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail("the script threw: \(String(describing: error))") }
        context.evaluateScript(
            """
            var posted = [];
            var cardWindow = { posted: [], postMessage(message) { this.posted.push(message); } };
            var listener = null;
            var ownPosts = [];
            var window = {
              addEventListener(type, heard) { if (type === "message") listener = heard; },
              postMessage(message) { ownPosts.push(message); },
            };
            function deliverOwnPosts() { for (const data of ownPosts.splice(0)) listener({ source: window, data }); }
            var heardOfTheFrame = {};
            var card = {
              contentWindow: cardWindow,
              style: {},
              addEventListener(type, heard) { heardOfTheFrame[type] = heard; },
            };
            var document = { getElementById() { return card; } };
            var askedFrames = [];
            function requestAnimationFrame(drawn) { askedFrames.push(drawn); }
            function drawFrame() { for (const drawn of askedFrames.splice(0)) drawn(); }
            var webkit = { messageHandlers: { card: { postMessage(message) { posted.push(message); } } } };
            """)
        context.evaluateScript(try script())
    }

    /// What the script posts to the app for the message `data`, a JavaScript
    /// expression, arriving from `source`.
    private func carried(_ data: String, from source: String = "cardWindow") -> [Any] {
        context.evaluateScript("posted = []; listener({ source: \(source), data: \(data) }); posted").toArray() ?? []
    }

    private func entry(_ data: String) throws -> CardConsole.Entry {
        let bodies = carried(data)
        XCTAssertEqual(bodies.count, 1, data)
        guard case .console(let entry)? = CardConsole.parse(try XCTUnwrap(bodies.first)) else {
            throw XCTSkip("not carried as a console entry: \(data)")
        }
        return entry
    }

    /// The line the console shows for the entry `data`.
    private func line(_ data: String) throws -> String {
        var buffer = CardConsole.Buffer()
        buffer.push(try entry(data))
        return CardConsole.formatArgs(buffer.entries[0].args)
    }

    private func x(_ count: Int) -> String { String(repeating: "x", count: count) }

    // MARK: - carrying

    func testOnlyTheCardsOwnDocumentIsHeard() {
        XCTAssertEqual(carried("{ tarmac: 'escape' }", from: "{}").count, 0)
        XCTAssertEqual(carried("{ tarmac: 'escape' }").count, 1)
    }

    func testAShortConsoleEntryIsCarriedWhole() throws {
        XCTAssertEqual(
            try entry("{ tarmac: 'console', level: 'warn', args: ['a', 1, { k: [1, 2] }, null, true] }"),
            CardConsole.Entry(level: .warn, args: ["a", 1, ["k": [1, 2]], .null, true])
        )
    }

    func testTheOtherMessagesAreCarriedAsTheyCame() {
        XCTAssertEqual(carried("{ tarmac: 'escape' }").first.flatMap(CardConsole.parse), .escape)
        XCTAssertEqual(
            carried("{ tarmac: 'ready', meta: 'magnify' }").first.flatMap(CardConsole.parse), .ready(meta: "magnify")
        )
        XCTAssertEqual(carried("{ tarmac: 'ready', meta: null }").first.flatMap(CardConsole.parse), .ready(meta: nil))
    }

    /// 2610.0003 "Host page forwards a scrolled message": a scroll report is small, and crosses as it came.
    func testAScrollReportIsCarriedAsItCame() throws {
        let bodies = carried("{ tarmac: 'scrolled', offset: 120, visible: 840, total: 4800 }")
        XCTAssertEqual(bodies.count, 1)
        XCTAssertEqual(
            CardConsole.parse(try XCTUnwrap(bodies.first)),
            .scrolled(try XCTUnwrap(ScrollMetrics(offset: 120, visible: 840, total: 4800)))
        )
    }

    // MARK: - the app is told when the document is on screen (#213)

    private func load(_ source: String = "tarmac-card://doc/a.html?v=1", number: Int = 1) {
        context.evaluateScript("window.tarmacCard.load('\(source)', \(number))")
    }

    private func hear(_ data: String, from source: String = "cardWindow") {
        context.evaluateScript("listener({ source: \(source), data: \(data) })")
    }

    /// The frame's own `load` event, and then what the page posted to
    /// itself on it: what the document posted while it loaded was heard
    /// before, as for a document whose load waits for a subresource.
    private func frameLoaded() {
        frameLoadEvent()
        deliverOwnPosts()
    }

    /// The frame's own `load` event alone.
    private func frameLoadEvent() {
        context.evaluateScript("heardOfTheFrame.load && heardOfTheFrame.load({})")
    }

    /// What the page posted to itself, heard after every word the document
    /// posted before it.
    private func deliverOwnPosts() {
        context.evaluateScript("deliverOwnPosts()")
    }

    /// Lets the page draw `count` frames, and gives what it has posted to the
    /// app since the page was made.
    @discardableResult
    private func frames(_ count: Int) -> [NSDictionary] {
        context.evaluateScript("for (let i = 0; i < \(count); i++) drawFrame(); posted").toArray() as? [NSDictionary]
            ?? []
    }

    private let shown = shown(1)

    private static func shown(_ load: Int) -> NSDictionary { ["tarmac": "shown", "load": load] }

    /// The app keeps the web view out of sight until this. Two frames: the
    /// first is drawn with the document in it, and the word posted in the
    /// second reaches the app after that drawing has.
    func testTheAppIsToldTwoFramesAfterTheDocumentSaysItHasStarted() {
        load()
        hear("{ tarmac: 'started' }")
        XCTAssertEqual(frames(1), [])
        XCTAssertEqual(frames(1), [shown])
        XCTAssertEqual(frames(3), [shown])
    }

    func testOnlyTheFramesOwnDocumentStartsIt() {
        load()
        hear("{ tarmac: 'started' }", from: "{}")
        hear("{ tarmac: 'started' }", from: "window")
        XCTAssertEqual(frames(3), [])
    }

    /// What is served for a file that cannot be read carries no shim, and
    /// says nothing: no card stays out of sight.
    func testAFrameThatLoadedIsOnScreenThoughItsDocumentSaidNothing() {
        load()
        frameLoaded()
        XCTAssertEqual(shownWords(frames(1)), [])
        XCTAssertEqual(shownWords(frames(1)), [shown])
    }

    func testTheAppIsToldOnceForASource() {
        load()
        frameLoaded()
        hear("{ tarmac: 'started' }")
        frames(2)
        hear("{ tarmac: 'started' }")
        frameLoaded()
        XCTAssertEqual(shownWords(frames(3)), [shown])
    }

    private func shownWords(_ posted: [NSDictionary]) -> [NSDictionary] {
        posted.filter { $0["tarmac"] as? String == "shown" }
    }

    func testNothingIsToldBeforeTheFrameIsGivenASource() {
        frameLoaded()
        hear("{ tarmac: 'started' }")
        XCTAssertEqual(frames(3), [])
    }

    /// A file that changed is a new source. The document it replaces is still
    /// in the frame, and what it posts is not the new one's start.
    func testANewSourceIsToldOfAgainWhenItsOwnDocumentStarts() {
        load("tarmac-card://doc/a.html?v=1")
        hear("{ tarmac: 'started' }")
        frames(2)

        load("tarmac-card://doc/a.html?v=2", number: 2)
        hear("{ tarmac: 'ready', meta: null }")
        hear("{ tarmac: 'scrolled', offset: 0, visible: 10, total: 20 }")
        XCTAssertEqual(frames(3).filter { $0["tarmac"] as? String == "shown" }, [shown])

        hear("{ tarmac: 'started' }")
        XCTAssertEqual(frames(2).filter { $0["tarmac"] as? String == "shown" }, [shown, Self.shown(2)])
    }

    /// The app has covered the web view again for the new source: a word for
    /// the one it replaced would uncover a frame with no document in it.
    func testASourceReplacedBeforeItWasOnScreenIsNotToldOf() {
        load("tarmac-card://doc/a.html?v=1")
        hear("{ tarmac: 'started' }")
        frames(1)

        load("tarmac-card://doc/a.html?v=2", number: 2)
        XCTAssertEqual(frames(3), [])

        hear("{ tarmac: 'started' }")
        XCTAssertEqual(frames(2), [Self.shown(2)])
    }

    /// The app can have asked for a newer source than this page knows of, so
    /// the word carries the app's own number for the load and the app decides.
    func testTheWordNamesTheLoadWithTheAppsNumber() throws {
        load(number: 7)
        hear("{ tarmac: 'started' }")
        XCTAssertEqual(CardConsole.parse(try XCTUnwrap(frames(2).last)), .shown(load: 7))
    }

    /// The document a source replaced is still in the frame for a moment, and
    /// its shim can say `started` after the frame was given the new source.
    func testTheStartOfTheDocumentThatWasReplacedIsNotTheNewOnes() {
        load("tarmac-card://doc/a.html?v=1")
        load("tarmac-card://doc/a.html?v=2", number: 2)
        hear("{ tarmac: 'started', source: 'tarmac-card://doc/a.html?v=1' }")
        XCTAssertEqual(frames(3), [])

        hear("{ tarmac: 'started', source: 'tarmac-card://doc/a.html?v=2' }")
        XCTAssertEqual(frames(2), [Self.shown(2)])
    }

    /// A frame that is given the address it has again: the new document's
    /// start names that address, and it is this load's.
    func testTheSameAddressGivenAgainStillStarts() {
        load("tarmac-card://doc/a.html?v=1")
        hear("{ tarmac: 'started', source: 'tarmac-card://doc/a.html?v=1' }")
        frames(2)

        load("tarmac-card://doc/a.html?v=1", number: 2)
        hear("{ tarmac: 'started', source: 'tarmac-card://doc/a.html?v=1' }")
        XCTAssertEqual(frames(2).filter { $0["tarmac"] as? String == "shown" }, [shown, Self.shown(2)])
    }

    /// A start that names no address, by leaving the key out or by null, is
    /// refused for no source: the frame's first source replaced nothing.
    func testAStartWithNoAddressCounts() {
        load()
        hear("{ tarmac: 'started', source: null }")
        XCTAssertEqual(frames(2), [shown])
    }

    /// Only the source that was replaced is refused: a start that names
    /// another address, or none, still counts, so no card stays out of sight.
    func testAStartThatNamesAnAddressThePageDoesNotKnowStillCounts() {
        load("tarmac-card://doc/a.html?v=1")
        load("tarmac-card://doc/a.html?v=2", number: 2)
        hear("{ tarmac: 'started', source: 'tarmac-card://doc/A.HTML?v=2' }")
        XCTAssertEqual(frames(2), [Self.shown(2)])
    }

    /// The start is for the host page alone, and that the document is on
    /// screen is the host page's to say: neither crosses from the card.
    func testACardsStartIsNotCarriedAndItCannotSayItIsOnScreen() {
        XCTAssertEqual(carried("{ tarmac: 'started' }").count, 0)
        XCTAssertEqual(carried("{ tarmac: 'started', more: 'x' }").count, 0)
        XCTAssertEqual(carried("{ tarmac: 'shown' }").count, 0)
        load()
        hear("{ tarmac: 'shown' }")
        XCTAssertEqual(frames(3), [])
    }

    // MARK: - the cut

    func testTheScriptCutsAtTheLineCapTheAppKeeps() throws {
        let regex = try NSRegularExpression(pattern: #"const lineCap = (\d+);"#)
        let text = try script()
        let match = try XCTUnwrap(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)))
        XCTAssertEqual(Int(text[try XCTUnwrap(Range(match.range(at: 1), in: text))]), CardConsole.lineCap)
    }

    /// Receiving a megabyte string costs the app's main thread ten
    /// milliseconds, and a card can send hundreds: the string is cut in the
    /// page, and the line shown is the one the app would have cut itself.
    func testALongStringIsCutBeforeItCrosses() throws {
        let cut = try entry("{ tarmac: 'console', level: 'log', args: ['x'.repeat(5000), 'tail'] }")
        XCTAssertEqual(cut.args, [.string(x(1000))])
        XCTAssertEqual(cut.dropped, 4005)
        XCTAssertEqual(
            try line("{ tarmac: 'console', level: 'log', args: ['x'.repeat(5000), 'tail'] }"),
            x(1000) + "… (+4005 more)"
        )
    }

    /// Kept characters and the count in the mark always add up to the line the
    /// card logged.
    func testTheMarkCountsAllThatWasCut() throws {
        let cases: [(args: String, shown: String)] = [
            ("['x'.repeat(998), 'yyyy']", x(998) + " y… (+3 more)"),
            ("['x'.repeat(999), 'yy']", x(999) + "… (+3 more)"),
            ("['x'.repeat(1000), 'y']", x(1000) + "… (+2 more)"),
            ("['x'.repeat(1001)]", x(1000) + "… (+1 more)"),
            ("['x'.repeat(1000)]", x(1000)),
            ("['x'.repeat(996), 12345, true]", x(996) + " 123… (+7 more)"),
        ]
        for (args, shown) in cases {
            XCTAssertEqual(try line("{ tarmac: 'console', level: 'log', args: \(args) }"), shown, args)
        }
    }

    func testManyArgsAreCutToOneLine() throws {
        let cut = try entry("{ tarmac: 'console', level: 'log', args: Array(5000).fill('ab') }")
        let kept = CardConsole.formatArgs(cut.args)
        XCTAssertLessThanOrEqual(kept.count, 1000)
        XCTAssertLessThanOrEqual(cut.args.count, 334)
        XCTAssertEqual(kept.count + cut.dropped, 5000 * 3 - 1)
        XCTAssertTrue(kept.hasPrefix("ab ab ab"))
    }

    func testAnArgThatIsNotAStringIsCutAsItsJSONText() throws {
        let cut = try entry("{ tarmac: 'console', level: 'log', args: [{ a: 'y'.repeat(3000) }] }")
        XCTAssertEqual(cut.args, [.string("{\"a\":\"" + String(repeating: "y", count: 994))])
        XCTAssertEqual(cut.dropped, 3008 - 1000)
    }

    /// What is cut is counted as JavaScript counts a string's length, without
    /// walking it: an emoji past the cut counts for two.
    func testTheCutNeverSplitsASurrogatePair() throws {
        let cut = try entry("{ tarmac: 'console', level: 'log', args: ['a'.repeat(999) + '😀😀'] }")
        XCTAssertEqual(cut.args, [.string(String(repeating: "a", count: 999) + "😀")])
        XCTAssertEqual(cut.dropped, 2)
    }

    func testAStringOfPairsShorterThanTheLineIsKeptWhole() throws {
        let cut = try entry("{ tarmac: 'console', level: 'log', args: ['😀'.repeat(600)] }")
        XCTAssertEqual(cut.args, [.string(String(repeating: "😀", count: 600))])
        XCTAssertEqual(cut.dropped, 0)
    }

    /// The count is the page's, not the card's: the card's own `dropped`, and
    /// anything else it adds to the entry, stays behind.
    func testTheCardCannotSayHowMuchWasCut() throws {
        let bodies = carried("{ tarmac: 'console', level: 'log', args: ['a'], dropped: 99999, more: 'x' }")
        let body = try XCTUnwrap(bodies.first as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["tarmac", "level", "args", "dropped"])
        XCTAssertEqual(body["dropped"] as? Int, 0)
    }

    // MARK: - what is not carried

    func testALargeMessageThatIsNoConsoleEntryIsNotCarried() {
        for data in [
            "{ tarmac: 'ready', meta: 'x'.repeat(5000) }", "'x'.repeat(5000)", "{ junk: Array(5000).fill(1) }",
            "{ tarmac: 'console', level: 'x'.repeat(5000), args: [] }", "{ tarmac: 'console', args: 'x'.repeat(5000) }",
        ] {
            XCTAssertEqual(carried(data).count, 0, data)
        }
    }

    func testAMessageThatIsNotAnObjectIsNotCarried() {
        for data in ["'escape'", "42", "null", "undefined", "true"] {
            XCTAssertEqual(carried(data).count, 0, data)
        }
    }

    /// `JSON.stringify` refuses a BigInt and a cycle; so does the bridge.
    func testAMessageThatCannotBeMeasuredIsNotCarried() {
        XCTAssertEqual(carried("{ tarmac: 'console', level: 'log', args: [1n] }").count, 0)
        XCTAssertEqual(carried("(function () { const a = { tarmac: 'ready' }; a.meta = a; return a; })()").count, 0)
    }

    /// What an uncut arg takes of the line is its length in UTF-16 units.
    func testAnArgOfPairsThatFillsTheLineLeavesNoRoomForTheNext() throws {
        let bodies = carried("{ tarmac: 'console', level: 'log', args: ['😀'.repeat(500), 'tail'] }")
        guard case .console(let entry)? = CardConsole.parse(try XCTUnwrap(bodies.first)) else {
            return XCTFail("not an entry")
        }
        XCTAssertEqual(entry.args, [.string(String(repeating: "😀", count: 500))])
        XCTAssertEqual(entry.dropped, 5)
    }

    func testAnEntryWithAnUndefinedArgIsStillCarried() {
        XCTAssertEqual(carried("{ tarmac: 'console', level: 'log', args: [undefined, 'a'] }").count, 1)
    }

    /// `{"tarmac":"ready","meta":""}` is 28 characters.
    func testAMessageOfExactlyAThousandCharactersIsCarriedAndOneMoreIsNot() {
        XCTAssertEqual(carried("{ tarmac: 'ready', meta: 'x'.repeat(972) }").count, 1)
        XCTAssertEqual(carried("{ tarmac: 'ready', meta: 'x'.repeat(973) }").count, 0)
    }

    // MARK: - the first ready of a load is stamped (2611.0002)

    private let sourceA = "tarmac-card://doc/a.html?v=1"
    private let sourceB = "tarmac-card://doc/a.html?v=2"

    /// What the app gets for a `ready` from the frame, as a dictionary.
    private func ready(_ fields: String) -> [NSDictionary] {
        carried("{ tarmac: 'ready', meta: null, data: 'stats.json', \(fields) }") as? [NSDictionary] ?? []
    }

    private func stamped(_ load: Int) -> NSDictionary {
        ["tarmac": "ready", "meta": NSNull(), "data": "stats.json", "load": load]
    }

    private let unstamped: NSDictionary = ["tarmac": "ready", "meta": NSNull(), "data": "stats.json"]

    /// "First ready carries the load number".
    func testTheFirstReadyOfALoadCarriesItsNumber() throws {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        let bodies = ready("source: '\(sourceA)'")
        XCTAssertEqual(bodies, [stamped(3)])
        XCTAssertEqual(
            CardConsole.parse(try XCTUnwrap(bodies.first)), .ready(meta: nil, data: "stats.json", load: 3)
        )
    }

    /// "Second ready carries no load number".
    func testALaterReadyOfTheLoadCarriesNone() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)'"), [stamped(3)])
        XCTAssertEqual(ready("source: '\(sourceA)'"), [unstamped])
        // The frame's `load` event comes after the shim's `ready`, and a
        // card can say `started` again: neither starts the load anew.
        frameLoaded()
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)'"), [unstamped])
    }

    /// "Frame supplied load number is never trusted".
    func testACardCannotNameALoad() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)', load: 99"), [stamped(3)])
        XCTAssertEqual(ready("source: '\(sourceA)', load: 99"), [unstamped])
    }

    /// "Long source is dropped and big ready refused".
    /// The source is the page's alone and is not measured: a long path must
    /// not cost a card its `ready`. A `ready` the page drops for its size does
    /// not use up the stamp.
    func testTheSourceIsNotMeasuredAndADroppedReadyLeavesTheStamp() throws {
        let sized = """
            (() => {
              const ready = { tarmac: 'ready', meta: '', data: null };
              ready.meta = 'x'.repeat(%d - JSON.stringify(ready).length);
              ready.source = %@;
              return ready;
            })()
            """
        load(sourceA, number: 1)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        let atTheBound = carried(String(format: sized, 1000, "'s'.repeat(2000)"))
        let body = try XCTUnwrap(atTheBound.first as? [String: Any])
        XCTAssertEqual(atTheBound.count, 1)
        XCTAssertEqual(body["load"] as? Int, 1)
        XCTAssertNil(body["source"])
        XCTAssertEqual((body["meta"] as? String)?.count, 1000 - #"{"tarmac":"ready","meta":"","data":null}"#.count)

        load(sourceB, number: 2)
        hear("{ tarmac: 'started', source: '\(sourceB)' }")
        XCTAssertEqual(carried(String(format: sized, 1001, "'\(sourceB)'")).count, 0)
        XCTAssertEqual(ready("source: '\(sourceB)'"), [stamped(2)])
    }

    /// "Ready from the old document has no load".
    /// The document of the load before is still in the frame until the new
    /// one starts, and its `ready` names no file.
    func testAReadyBeforeTheNewDocumentStartsIsNotStamped() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        load(sourceB, number: 4)
        XCTAssertEqual(ready("more: 1"), [["tarmac": "ready", "meta": NSNull(), "data": "stats.json", "more": 1]])
        hear("{ tarmac: 'started', source: '\(sourceB)' }")
        XCTAssertEqual(ready("source: '\(sourceB)'"), [stamped(4)])
    }

    /// "Ready with old source has no load".
    /// The frame's `load` event names no document: the one it replaced can
    /// still speak after it.
    /// A frame that loaded, whose document said nothing before the word
    /// this page posts itself on that `load`, was served without the shim,
    /// so this page says the load's `ready` (spec 2612.0002).
    func testTheReplacedDocumentsReadyCannotTakeTheStamp() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        frameLoaded()
        load(sourceB, number: 4)
        frameLoaded()
        XCTAssertEqual(
            (context.evaluateScript("posted").toArray() as? [NSDictionary])?.filter { $0["bare"] != nil },
            [["tarmac": "ready", "meta": NSNull(), "data": NSNull(), "bare": true, "load": 4]])
        XCTAssertEqual(ready("source: '\(sourceA)'"), [unstamped])
    }

    /// "Ready before any load has no load".
    func testNoReadyIsStampedBeforeALoadIsAsked() {
        frameLoaded()
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)'"), [unstamped])
        load(sourceA, number: 1)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)'"), [stamped(1)])
    }

    /// "Data call posts text to the frame".
    func testTheDataTextIsPostedIntoTheFrame() {
        let text = #"{"s":"\"</script>${x}\u2028"}"#
        context.setObject(text, forKeyedSubscript: "text" as NSString)
        context.evaluateScript("window.tarmacCard.data(text)")
        XCTAssertEqual(
            context.evaluateScript("cardWindow.posted").toArray() as? [NSDictionary],
            [["tarmac": "data", "text": text]]
        )
    }

    /// 2611.0003 "Events call posts one batch message": the texts of one flush go into the frame as one message.
    func testTheEventTextsArePostedIntoTheFrameAsOneMessage() {
        let texts = ["1", "2", #"{"s":"\"</script>"}"#]
        context.setObject(texts, forKeyedSubscript: "texts" as NSString)
        context.evaluateScript("window.tarmacCard.events(texts)")
        XCTAssertEqual(
            context.evaluateScript("cardWindow.posted").toArray() as? [NSDictionary],
            [["tarmac": "events", "texts": texts]]
        )
    }
    // MARK: - a capture (spec 2612.0002)

    /// 2612.0002 "Host relays capture messages to the frame".
    func testHostRelaysCaptureMessagesToTheFrame() throws {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        let messages: [CardHostMessage] = [
            .capture(open: true, drawn: false), .tick(within: 984, round: 2), .preSnapshot, .ask(within: 1000, id: 7),
        ]
        for message in messages { context.evaluateScript("window.tarmacCard.post(\(message.json))") }
        let expected = try messages.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.json.utf8)) as? NSDictionary)
        }
        XCTAssertEqual(
            context.evaluateScript("cardWindow.posted").toArray() as? [NSDictionary], expected,
            "Host relays capture messages to the frame: into the frame")

        let report = "tarmac: 'report', frame: true, timer: false, animation: false"
        XCTAssertEqual(
            carried("{ \(report), source: '\(sourceA)', load: 99 }") as? [NSDictionary],
            [["tarmac": "report", "frame": true, "timer": false, "animation": false, "load": 3]],
            "Host relays capture messages to the frame: the report")
        XCTAssertEqual(
            carried("{ \(report), ask: 7, source: '\(sourceA)' }") as? [NSDictionary],
            [["tarmac": "report", "ask": 7, "frame": true, "timer": false, "animation": false, "load": 3]],
            "Answer goes to the ask with its id: the host page carries it")
        XCTAssertEqual(
            carried("{ \(report), round: 12, source: '\(sourceA)' }") as? [NSDictionary],
            [["tarmac": "report", "round": 12, "frame": true, "timer": false, "animation": false, "load": 3]],
            "Report of a tick before the window does not end it: the host page carries the round")
    }

    /// 2612.0002 "Host relays capture messages to the frame": the document
    /// that was replaced cannot report for the new load.
    func testTheReplacedDocumentsReportIsNotCarried() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        frameLoaded()
        load(sourceB, number: 4)
        frameLoaded()
        let report = "tarmac: 'report', ask: 2, frame: false, timer: false, animation: true"
        XCTAssertEqual(carried("{ \(report), source: '\(sourceA)' }").count, 0)
        XCTAssertEqual(
            carried("{ \(report), source: '\(sourceB)' }") as? [NSDictionary],
            [["tarmac": "report", "ask": 2, "frame": false, "timer": false, "animation": true, "load": 4]])
    }

    // MARK: - the load a word is of (spec 2612.0002, slice 3)

    private let sourceC = "tarmac-card://doc/a.html?v=3"
    private let reportFields = "tarmac: 'report', frame: false, timer: false, animation: false"

    /// What the app takes from each word of the document at `from`, as it
    /// parses it: a report, a first `ready` and an end of load.
    private func words(from: String) -> [CardConsole.Message?] {
        [
            carried("{ \(reportFields), source: '\(from)' }").first.flatMap(CardConsole.parse),
            carried("{ tarmac: 'ready', meta: null, data: 'stats.json', source: '\(from)' }").first.flatMap(
                CardConsole.parse),
            carried("{ tarmac: 'loaded', source: '\(from)', load: 99 }").first.flatMap(CardConsole.parse),
        ]
    }

    private func loadOf(_ message: CardConsole.Message?) -> Int? {
        switch message {
        case .report(_, _, _, let load)?, .loaded(let load)?: load
        case .ready(_, _, let load, _)?: load
        default: nil
        }
    }

    /// 2612.0002 "Old document report is not the new load's": the same
    /// address loaded again, a new address, and a third load asked for
    /// before the second commits.
    func testOldDocumentReportIsNotTheNewLoads() throws {
        let cases: [(name: String, asks: [(String, Int)])] = [
            ("the same address", [(sourceA, 4)]),
            ("a new address", [(sourceB, 4)]),
            ("a third load before the second commits", [(sourceB, 4), (sourceC, 5)]),
        ]
        for (name, asks) in cases {
            try setUpContext()
            load(sourceA, number: 3)
            hear("{ tarmac: 'started', source: '\(sourceA)' }")
            for (source, number) in asks { load(source, number: number) }
            let newest = asks.last!.1
            for (index, word) in words(from: sourceA).enumerated() {
                XCTAssertNotEqual(loadOf(word), newest, "\(name): word \(index) took the new load")
            }
        }
    }

    /// 2612.0002 "Old document report is not the new load's": the first
    /// document's start that comes late, after two more loads were asked for,
    /// is not the newest one's, and leaves it its stamp.
    func testALateStartOfTheFirstDocumentIsNotTheThirdLoads() {
        load(sourceA, number: 3)
        load(sourceB, number: 4)
        load(sourceC, number: 5)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertNil(loadOf(words(from: sourceA)[1]), "no stamp for the first document's ready")
        hear("{ tarmac: 'started', source: '\(sourceC)' }")
        XCTAssertEqual(loadOf(words(from: sourceC)[1]), 5)
    }

    /// 2612.0002 "Settle needs end of load and fonts": the end of a load is
    /// tagged with the load of the document that sent it, never one the card
    /// names.
    func testTheEndOfALoadIsTaggedWithItsLoad() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(
            carried("{ tarmac: 'loaded', source: '\(sourceA)', load: 99 }") as? [NSDictionary],
            [["tarmac": "loaded", "load": 3]])
        XCTAssertEqual(carried("{ tarmac: 'loaded', source: '\(sourceA)' }", from: "{}").count, 0)
    }

    /// 2612.0002 "Page without the shim settles on frame load".
    func testPageWithoutTheShimSettlesOnFrameLoad() {
        load(sourceA, number: 3)
        frameLoaded()
        XCTAssertEqual(
            context.evaluateScript("posted").toArray() as? [NSDictionary],
            [
                ["tarmac": "ready", "meta": NSNull(), "data": NSNull(), "bare": true, "load": 3],
                ["tarmac": "loaded", "load": 3],
            ])
        XCTAssertEqual(
            (context.evaluateScript("posted").toArray() ?? []).compactMap(CardConsole.parse),
            [.ready(meta: nil, data: nil, load: 3, bare: true), .loaded(load: 3)])
    }

    /// A frame `load` after the new document said that it started tells of
    /// no source again.
    func testAFrameLoadAfterTheNewStartTellsOfNoSourceAgain() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        frames(2)
        load(sourceB, number: 4)
        hear("{ tarmac: 'started', source: '\(sourceB)' }")
        frames(2)
        frameLoaded()
        XCTAssertEqual(shownWords(frames(3)), [Self.shown(3), Self.shown(4)])
    }

    /// A document whose shim spoke ends its own load: the frame's `load`
    /// event, which comes before its fonts are in, says nothing for it.
    func testAFrameLoadOfADocumentWithTheShimSaysNoMore() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        frameLoaded()
        XCTAssertEqual(
            (context.evaluateScript("posted").toArray() as? [NSDictionary])?.filter {
                $0["tarmac"] as? String != "shown"
            }, [])
    }

    // MARK: - the frame's load event, as WebKit fires it (spec 2612.0002)

    /// What the page has posted to the app, but the word that the document
    /// is on screen.
    private func postedWords() -> [NSDictionary] {
        (context.evaluateScript("posted").toArray() as? [NSDictionary] ?? []).filter {
            $0["tarmac"] as? String != "shown"
        }
    }

    private func bare(_ load: Int) -> [NSDictionary] {
        [
            ["tarmac": "ready", "meta": NSNull(), "data": NSNull(), "bare": true, "load": load],
            ["tarmac": "loaded", "load": load],
        ]
    }

    /// A document whose load ends in the task that parsed it: the frame's
    /// `load` event comes before its shim's `started` and `ready`
    /// (measured). The load is the shim's to end, and its `ready` names its
    /// data file.
    func testAFrameLoadBeforeTheShimsWordsLeavesTheLoadToTheShim() {
        load(sourceA, number: 3)
        frameLoadEvent()
        XCTAssertEqual(postedWords(), [])
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)'"), [stamped(3)])
        context.evaluateScript("posted = []")
        deliverOwnPosts()
        XCTAssertEqual(postedWords(), [])
        XCTAssertEqual(loadOf(words(from: sourceA)[2]), 3)
    }

    /// A new source stops the old document's load, so a frame `load` is the
    /// document's of the source last given (measured): the review's three
    /// loads, each frame `load` after its own source.
    func testEachFrameLoadIsOfTheSourceLastGiven() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        load(sourceB, number: 4)
        context.evaluateScript("posted = []")
        frameLoaded()
        XCTAssertEqual(postedWords(), bare(4))
        load(sourceC, number: 5)
        frameLoadEvent()
        hear("{ tarmac: 'started', source: '\(sourceC)' }")
        XCTAssertEqual(ready("source: '\(sourceC)'"), [stamped(5)])
        context.evaluateScript("posted = []")
        deliverOwnPosts()
        XCTAssertEqual(postedWords(), [])
        XCTAssertEqual(loadOf(words(from: sourceC)[2]), 5)
    }

    /// Two new sources before a frame `load`: the one `load` that comes is
    /// the newest document's, with no shim or with one.
    func testAFrameLoadAfterTwoNewSourcesIsTheNewestOnes() throws {
        for shim in [false, true] {
            try setUpContext()
            load(sourceA, number: 3)
            hear("{ tarmac: 'started', source: '\(sourceA)' }")
            load(sourceB, number: 4)
            load(sourceC, number: 5)
            context.evaluateScript("posted = []")
            frameLoadEvent()
            if shim {
                hear("{ tarmac: 'started', source: '\(sourceC)' }")
                XCTAssertEqual(ready("source: '\(sourceC)'"), [stamped(5)])
                context.evaluateScript("posted = []")
            }
            deliverOwnPosts()
            XCTAssertEqual(postedWords(), shim ? [] : bare(5), "shim: \(shim)")
            XCTAssertEqual(shownWords(frames(2)), [Self.shown(5)], "shim: \(shim)")
        }
    }

    /// Only this page's own post is the word of a frame `load`: a document
    /// that posts the load's number takes nothing, with the shim or without.
    func testTheCardsDocumentCannotSayThatItsFrameLoaded() throws {
        for shim in [false, true] {
            try setUpContext()
            load(sourceA, number: 3)
            hear("{ tarmac: 'started', source: '\(sourceA)' }")
            load(sourceB, number: 4)
            context.evaluateScript("posted = []")
            hear("4")
            XCTAssertEqual(postedWords(), [], "shim: \(shim)")
            XCTAssertEqual(shownWords(frames(2)), [], "shim: \(shim)")
            if shim {
                hear("{ tarmac: 'started', source: '\(sourceB)' }")
                XCTAssertEqual(ready("source: '\(sourceB)'"), [stamped(4)])
            } else {
                frameLoaded()
                XCTAssertEqual(postedWords(), bare(4))
            }
        }
    }

    /// Only the host page says a load's document has no shim: a document's
    /// own `ready` that says `bare` goes on without it.
    func testTheCardsDocumentCannotSayItHasNoShim() {
        load(sourceA, number: 3)
        hear("{ tarmac: 'started', source: '\(sourceA)' }")
        XCTAssertEqual(ready("source: '\(sourceA)', bare: true"), [stamped(3)])
    }

    /// The host page's bare `ready` is the first of its load: a later
    /// `ready` of that load names no load.
    func testAReadyAfterTheBareOneOfItsLoadCarriesNone() {
        load(sourceA, number: 3)
        frameLoaded()
        XCTAssertEqual(postedWords(), bare(3))
        XCTAssertEqual(ready("source: '\(sourceA)'"), [unstamped])
    }

    /// A frame `load` whose source was replaced before the page heard its
    /// document's words says nothing for either load.
    func testAFrameLoadOfASourceReplacedBeforeItsWordsAreInSaysNothing() {
        load(sourceA, number: 3)
        frameLoadEvent()
        load(sourceB, number: 4)
        deliverOwnPosts()
        XCTAssertEqual(postedWords(), [])
        XCTAssertEqual(shownWords(frames(2)), [])
        hear("{ tarmac: 'started', source: '\(sourceB)' }")
        XCTAssertEqual(ready("source: '\(sourceB)'"), [stamped(4)])
    }
}
