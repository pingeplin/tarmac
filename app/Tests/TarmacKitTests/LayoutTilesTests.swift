import CoreGraphics
import XCTest

@testable import TarmacKit

/// The board ↔ layout-tile codec: `build` (persist) and `parse` (restore), and
/// their round trip — the contract that a board survives a restart.
final class LayoutTilesTests: XCTestCase {
    private func term(
        _ termID: String, x: CGFloat, dead: Bool = false, z: Double = 0, lostToRestart: Bool = false
    ) -> LayoutTiles.TermInput {
        LayoutTiles.TermInput(
            termID: termID, frame: CGRect(x: x, y: 80, width: 470, height: 330), z: z, dead: dead,
            lostToRestart: lostToRestart
        )
    }

    private func doc(_ path: String, x: CGFloat, attached: Bool = true, z: Double = 1) -> LayoutTiles.DocInput {
        LayoutTiles.DocInput(
            path: path, frame: CGRect(x: x, y: 80, width: 392, height: 310), z: z, attached: attached
        )
    }

    // MARK: - build

    func testEmitsTermTilesWithTermIDAndIntegerZAndExcludesDeadTerminals() {
        let tiles = LayoutTiles.build(terms: [term("t1", x: 80), term("t2", x: 600, dead: true)], docs: [])
        XCTAssertEqual(
            tiles,
            [LayoutTile(kind: "term", x: 80, y: 80, w: 470, h: 330, z: 0, termID: "t1")]
        )
        XCTAssertNil(tiles.first?.path)
    }

    /// Spec 2612.0003 "Restart-lost tile stays in the saved layout" (D13).
    func testRestartLostTileStaysInTheSavedLayout() {
        let tiles = LayoutTiles.build(
            terms: [
                term("a", x: 80), term("b", x: 600, dead: true, lostToRestart: true), term("c", x: 1200, dead: true),
            ],
            docs: []
        )
        XCTAssertEqual(
            tiles,
            [
                LayoutTile(kind: "term", x: 80, y: 80, w: 470, h: 330, z: 0, termID: "a"),
                LayoutTile(kind: "term", x: 600, y: 80, w: 470, h: 330, z: 0, termID: "b"),
            ]
        )
    }

    /// Spec 2612.0003 "Self-exited dead tile is not saved".
    func testSelfExitedDeadTileIsNotSaved() {
        let tiles = LayoutTiles.build(terms: [term("a", x: 80), term("c", x: 600, dead: true)], docs: [])
        XCTAssertEqual(tiles.map(\.termID), ["a"])
    }

    func testRoundsZToAnInteger() {
        XCTAssertEqual(LayoutTiles.build(terms: [term("t1", x: 0, z: 2.7)], docs: []).first?.z, 3)
    }

    func testRoundsAZTieTowardPositiveInfinityLikeTheDesktopBoardDid() {
        XCTAssertEqual(LayoutTiles.build(terms: [term("t1", x: 0, z: -2.5)], docs: []).first?.z, -2)
    }

    func testClampsACorruptOutOfRangeZSoItCannotTruncate() {
        let huge = LayoutTiles.build(terms: [term("t1", x: 0, z: 1.7e308)], docs: [])
        XCTAssertEqual(huge.first?.z, 2_000_000_000)
        let tiny = LayoutTiles.build(terms: [term("t1", x: 0, z: -1.7e308)], docs: [])
        XCTAssertEqual(tiny.first?.z, -2_000_000_000)
        let infinite = LayoutTiles.build(terms: [term("t1", x: 0, z: .infinity)], docs: [])
        XCTAssertEqual(infinite.first?.z, 2_000_000_000)
    }

    func testANaNZPersistsAsZeroRatherThanTrapping() {
        XCTAssertEqual(LayoutTiles.build(terms: [term("t1", x: 0, z: .nan)], docs: []).first?.z, 0)
    }

    func testEmitsBoardDocTilesWithLooseAsNotAttachedSortedByPath() {
        let tiles = LayoutTiles.build(terms: [], docs: [doc("/b.md", x: 600), doc("/a.md", x: 600, attached: false)])
        XCTAssertEqual(tiles.map(\.path), ["/a.md", "/b.md"])
        XCTAssertEqual(tiles.map(\.loose), [true, false])
        XCTAssertEqual(tiles.map(\.kind), ["doc", "doc"])
    }

    func testDocPathsSortByUTF16CodeUnitLikeTheDesktopBoardDid() {
        // U+FF5E sorts above U+1F600 by UTF-16 code unit (0xFF5E > 0xD83D) but below it by scalar.
        let tiles = LayoutTiles.build(terms: [], docs: [doc("/\u{1F600}.md", x: 0), doc("/\u{FF5E}.md", x: 0)])
        XCTAssertEqual(tiles.map(\.path), ["/\u{1F600}.md", "/\u{FF5E}.md"])
    }

    func testOrdersTermsFirstThenBoardDocs() {
        let tiles = LayoutTiles.build(terms: [term("t1", x: 80)], docs: [doc("/d.md", x: 600)])
        XCTAssertEqual(tiles.map(\.kind), ["term", "doc"])
    }

    func testNeverEmitsShelfTiles() {
        let tiles = LayoutTiles.build(terms: [term("t1", x: 80)], docs: [doc("/d.md", x: 600)])
        XCTAssertTrue(tiles.allSatisfy { $0.shelf == nil })
    }

    // MARK: - parse

    func testSplitsTermAndBoardDocTiles() {
        let parsed = LayoutTiles.parse([
            LayoutTile(kind: "term", x: 80, y: 80, w: 470, h: 330, z: 0, termID: "t1"),
            LayoutTile(kind: "doc", path: "/a.md", x: 600, y: 80, w: 392, h: 310, z: 1, loose: false),
        ])
        XCTAssertEqual(
            parsed.terms,
            [LayoutTiles.ParsedTerm(termID: "t1", frame: CGRect(x: 80, y: 80, width: 470, height: 330), z: 0)]
        )
        XCTAssertEqual(
            parsed.docs,
            [
                LayoutTiles.ParsedDoc(
                    path: "/a.md", frame: CGRect(x: 600, y: 80, width: 392, height: 310), z: 1, attached: true
                )
            ]
        )
    }

    func testDropsLegacyShelfTilesSilently() {
        let parsed = LayoutTiles.parse([LayoutTile(kind: "doc", path: "/parked.md", loose: true, shelf: true)])
        XCTAssertEqual(parsed.docs, [])
    }

    func testAGeometryLessTileIsM1AndANilTermIDIsLegacy() {
        let parsed = LayoutTiles.parse([LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/m1.md")])
        XCTAssertEqual(parsed.terms, [LayoutTiles.ParsedTerm(termID: nil, frame: nil, z: 0)])
        XCTAssertEqual(parsed.docs, [LayoutTiles.ParsedDoc(path: "/m1.md", frame: nil, z: 0, attached: true)])
    }

    func testATileMissingAnyOneGeometryKeyHasNoFrame() {
        let partial = LayoutTile(kind: "term", x: 1, y: 2, w: 3, termID: "t1")
        XCTAssertNil(LayoutTiles.parse([partial]).terms.first?.frame)
    }

    func testADocTileWithLooseTrueIsDetached() {
        let parsed = LayoutTiles.parse([LayoutTile(kind: "doc", path: "/x.md", x: 0, y: 0, w: 1, h: 1, loose: true)])
        XCTAssertEqual(parsed.docs.first?.attached, false)
    }

    func testSkipsUnknownKindsAndPathlessDocTiles() {
        let parsed = LayoutTiles.parse([
            LayoutTile(kind: "frame"),
            LayoutTile(kind: "doc"),
            LayoutTile(kind: "term", termID: "t1"),
        ])
        XCTAssertEqual(parsed.terms.count, 1)
        XCTAssertEqual(parsed.docs, [])
    }

    // MARK: - round trip

    func testRoundTripPreservesTermIDsFramesAndDocAttachment() {
        let terms = [term("t1", x: 80), term("t2", x: 600)]
        let docs = [doc("/a.md", x: 1100, attached: true), doc("/b.md", x: 1100, attached: false)]
        let parsed = LayoutTiles.parse(LayoutTiles.build(terms: terms, docs: docs))

        XCTAssertEqual(parsed.terms.map(\.termID), ["t1", "t2"])
        XCTAssertEqual(parsed.terms.first?.frame, terms[0].frame)
        XCTAssertEqual(parsed.docs.first { $0.path == "/a.md" }?.attached, true)
        XCTAssertEqual(parsed.docs.first { $0.path == "/b.md" }?.attached, false)
        XCTAssertEqual(parsed.docs.first { $0.path == "/a.md" }?.frame, docs[0].frame)
    }

    /// 2606.0012 "Terminal z survives save and load".
    func testTermTileZSurvivesTheRoundTrip() {
        let parsed = LayoutTiles.parse(LayoutTiles.build(terms: [term("t1", x: 0, z: 7)], docs: []))
        XCTAssertEqual(parsed.terms.first?.z, 7)
    }

    /// 2606.0012 "Doc z survives save and load".
    func testDocTileZSurvivesTheRoundTrip() {
        let parsed = LayoutTiles.parse(LayoutTiles.build(terms: [], docs: [doc("/c.md", x: 0, z: 5)]))
        XCTAssertEqual(parsed.docs.first?.z, 5)
    }

    func testADocTileMarkedShelfFalseIsKept() {
        let parsed = LayoutTiles.parse([
            LayoutTile(kind: "doc", path: "/a.md", x: 1, y: 2, w: 3, h: 4, shelf: false)
        ])
        XCTAssertEqual(
            parsed.docs,
            [LayoutTiles.ParsedDoc(path: "/a.md", frame: CGRect(x: 1, y: 2, width: 3, height: 4), z: 0, attached: true)]
        )
    }

    func testATileMissingAnySingleGeometryKeyHasNoFrame() {
        let missing: [LayoutTile] = [
            LayoutTile(kind: "term", y: 2, w: 3, h: 4, termID: "t"),
            LayoutTile(kind: "term", x: 1, w: 3, h: 4, termID: "t"),
            LayoutTile(kind: "term", x: 1, y: 2, h: 4, termID: "t"),
            LayoutTile(kind: "term", x: 1, y: 2, w: 3, termID: "t"),
        ]
        for tile in missing {
            XCTAssertNil(LayoutTiles.parse([tile]).terms.first?.frame, "\(tile)")
        }
        let complete = LayoutTile(kind: "term", x: 1, y: 2, w: 3, h: 4, termID: "t")
        XCTAssertEqual(LayoutTiles.parse([complete]).terms.first?.frame, CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    // MARK: - 2611.0024: a doc tile keeps its sidebar's choice

    private typealias Stored = DocSidebar.Stored

    private let sidebars: [(String, Stored)] = [
        ("/a.md", Stored(width: 300.5, open: false)),
        ("/b.md", Stored(open: true)),
        ("/c.md", Stored()),
    ]

    private func docs(_ sidebars: [(String, Stored)]) -> [LayoutTiles.DocInput] {
        sidebars.map { path, sidebar in
            LayoutTiles.DocInput(
                path: path, frame: CGRect(x: 600, y: 80, width: 1280, height: 310), z: 1, attached: true,
                sidebar: sidebar
            )
        }
    }

    /// "Build writes sidebar keys on doc tiles".
    func testBuildWritesEachDocsSidebarAndNoneOnATerm() {
        let tiles = LayoutTiles.build(terms: [term("t1", x: 80)], docs: docs(sidebars))
        let keys = tiles.map { [$0.sidebarW.map { "\($0)" } ?? "nil", $0.sidebarOpen.map { "\($0)" } ?? "nil"] }
        XCTAssertEqual(keys, [["nil", "nil"], ["300.5", "false"], ["nil", "true"], ["nil", "nil"]])
        XCTAssertEqual(tiles.map(\.kind), ["term", "doc", "doc", "doc"])
    }

    /// "Layout parse reads keys and drops bad width".
    func testParseChecksADocTilesSidebarAndIgnoresATermTiles() {
        let tiles = [
            LayoutTile(kind: "doc", path: "/a.md", sidebarW: 300.5, sidebarOpen: false),
            LayoutTile(kind: "doc", path: "/b.md", sidebarW: 1000, sidebarOpen: true),
            LayoutTile(kind: "doc", path: "/c.md"),
        ]
        XCTAssertEqual(
            LayoutTiles.parse(tiles).docs.map(\.sidebar),
            [Stored(width: 300.5, open: false), Stored(open: true), Stored()]
        )
        let bare = LayoutTile(kind: "term", x: 1, y: 2, w: 3, h: 4, z: 5, termID: "t")
        var keyed = bare
        keyed.sidebarW = 300
        keyed.sidebarOpen = false
        XCTAssertEqual(LayoutTiles.parse([keyed]).terms, LayoutTiles.parse([bare]).terms)
    }

    /// "Parse of build keeps each doc's own sidebar".
    func testARoundTripKeepsEachDocsSidebar() {
        let parsed = LayoutTiles.parse(LayoutTiles.build(terms: [], docs: docs(sidebars)))
        XCTAssertEqual(parsed.docs.map(\.path), sidebars.map(\.0))
        XCTAssertEqual(parsed.docs.map(\.sidebar), sidebars.map(\.1))
    }
}
