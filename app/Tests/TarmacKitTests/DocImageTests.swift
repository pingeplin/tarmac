import XCTest

@testable import TarmacKit

/// Spec 2609.0014: which markdown doc-card `<img src>` values name a local file,
/// and the absolute path each resolves to. The tarmac-card:// re-addressing
/// of a local image is a view concern and not part of this module.
final class DocImageTests: XCTestCase {
    private func path(_ src: String, in docPath: String = "/r/README.md") -> String? {
        DocImage.localPath(src: src, docPath: docPath)
    }

    /// "Relative image src joins the doc directory".
    func testRelativeSrcJoinsOntoTheDocsDirectoryWithDotSegmentsNormalized() {
        XCTAssertEqual(path("docs/images/logo.png"), "/r/docs/images/logo.png")
        XCTAssertEqual(path("./x.png"), "/r/x.png")
        XCTAssertEqual(path("../x.png"), "/x.png")
        XCTAssertEqual(path("a/./b/../c.png"), "/r/a/c.png")
        XCTAssertEqual(path("./x:y.png"), "/r/x:y.png")
    }

    /// "Absolute image src is normalized".
    func testAnAbsoluteSrcKeepsItsPathNormalized() {
        XCTAssertEqual(path("/abs/dir/x.png"), "/abs/dir/x.png")
        XCTAssertEqual(path("/abs/../x.png"), "/x.png")
    }

    /// "File URL src resolves like a local path".
    func testALocalFileURLsPathGoesThroughTheSameSteps() {
        XCTAssertEqual(path("file:///abs/x.png"), "/abs/x.png")
        XCTAssertEqual(path("file://localhost/abs/x.png"), "/abs/x.png")
        XCTAssertEqual(path("FILE:///abs/x.png"), "/abs/x.png")
        XCTAssertEqual(path("file:///abs/my%20pic.png#x"), "/abs/my pic.png")
        XCTAssertEqual(path("file:///abs/../x.png"), "/x.png")
    }

    /// "Non-local src is left unchanged".
    func testIsNilForAnythingButALocalFileReference() {
        let nonLocal = [
            "https://h/x.png", "HTTPS://h/x.png", "http://h/x.png", "ftp://h/x.png", " https://h/x.png",
            "data:image/png;base64,AAAA", "blob:http://localhost/u",
            "mailto:a@b.c", "tarmac-card://img/x", "x:y.png",
            "//h/x.png", "file://example.com/x.png", "file:/abs/x.png", "File:/abs/x.png", "file:abs/x.png",
            "", "   ", "#top",
        ]
        for src in nonLocal {
            XCTAssertNil(path(src), src.debugDescription)
        }
    }

    /// "Query and fragment are stripped from src".
    func testDropsEverythingFromTheFirstQuestionMarkOrHash() {
        XCTAssertEqual(path("x.png?raw=true#top"), "/r/x.png")
        XCTAssertEqual(path("/abs/x.png#frag"), "/abs/x.png")
    }

    /// "Percent-encoded src is decoded safely".
    func testDecodesEveryEscapeAfterTheStripFallingBackToTheWholeUndecodedPath() {
        XCTAssertEqual(path("my%20pic.png"), "/r/my pic.png")
        XCTAssertEqual(path("%E5%9C%96.png"), "/r/圖.png")
        XCTAssertEqual(path("a%23b.png"), "/r/a#b.png")
        XCTAssertEqual(path("a%3Fb.png"), "/r/a?b.png")
        XCTAssertEqual(path("100%.png"), "/r/100%.png")
        XCTAssertEqual(path("my%20pic%.png"), "/r/my%20pic%.png")
        XCTAssertEqual(path("%FF.png"), "/r/%FF.png", "an escape that is not valid UTF-8 keeps the whole path literal")
        // Classified relative before decoding; the empty segment stays, and POSIX reads // as /.
        XCTAssertEqual(path("%2Fx.png"), "/r//x.png")
    }

    /// "Doc directory is kept byte for byte".
    /// The second doc path carries only valid escapes: with the first one's stray
    /// %, a mutant that decodes the directory falls back to literal and still passes.
    func testKeepsTheDocsDirectoryByteForByteNeitherDecodedNorCutAtHashOrQuestionMark() {
        XCTAssertEqual(
            path("img/x.png", in: "/tmp/my docs 100%#?/圖表/README.md"),
            "/tmp/my docs 100%#?/圖表/img/x.png"
        )
        XCTAssertEqual(path("img/x.png", in: "/tmp/a%20b/README.md"), "/tmp/a%20b/img/x.png")
    }

    /// "Whitespace around src is trimmed".
    func testTrimsASCIIWhitespaceFromBothEndsFirst() {
        XCTAssertEqual(path("  x.png  "), "/r/x.png")
        XCTAssertEqual(path("\tx.png\n"), "/r/x.png")
        XCTAssertEqual(path("\u{0C}x.png\r"), "/r/x.png")
        // VT is not one of the five trimmed characters (a general trim would strip it).
        XCTAssertEqual(path("\u{0B}x.png"), "/r/\u{0B}x.png")
    }

    /// "Src climbing past root stops at root".
    func testNeverClimbsAboveTheRoot() {
        XCTAssertEqual(path("../../x.png"), "/x.png")
        XCTAssertEqual(path("../../../x.png"), "/x.png")
    }

    /// `\r\n` and a slash followed by a combining mark are each ONE Character in
    /// Swift, so a Character-wise trim or split would miss them; the rules read
    /// Unicode scalars, as the UTF-16 originals did.
    func testReadsScalarsNotCharacters() {
        XCTAssertEqual(path("\r\nx.png\r\n"), "/r/x.png")
        XCTAssertEqual(path("a/\u{0301}b/../c.png"), "/r/a/c.png")
    }

    /// `^[A-Za-z][A-Za-z0-9+.-]*:` — a scheme may carry digits, `+`, `.` and `-`
    /// after its first letter, and a first character that is not a letter starts a
    /// relative path, colon or not.
    func testSchemeGrammar() {
        for src in ["a+b:x.png", "a.b:x.png", "a-b:x.png", "x9:x.png", "A:x.png", "a:"] {
            XCTAssertNil(path(src), src)
        }
        XCTAssertEqual(path("1a:x.png"), "/r/1a:x.png")
        XCTAssertEqual(path("+a:x.png"), "/r/+a:x.png")
        XCTAssertEqual(path(".a:x.png"), "/r/.a:x.png")
        XCTAssertEqual(path("-a:x.png"), "/r/-a:x.png")
        XCTAssertEqual(path("a_b:x.png"), "/r/a_b:x.png", "an underscore is not a scheme character")
    }

    // MARK: - src: the address a doc-card image is loaded from

    /// "Non-local src is left unchanged".
    func testANonLocalSrcIsLeftAsWritten() {
        for src in [
            "https://h/x.png", "data:image/png;base64,AAAA", "//h/x.png", "file://example.com/x.png", "", "#top",
        ] {
            XCTAssertEqual(DocImage.src(src, docPath: "/r/README.md", mtimeMs: 1234), src, src)
        }
    }

    /// "Image URL carries encoded path and mtime".
    func testALocalSrcIsTheImgHostWithOneEncodedSegmentThenTheChangeTime() {
        let docPath = "/tmp/my docs 100%#?/圖表/README.md"
        XCTAssertEqual(
            DocImage.src("img/x.png", docPath: docPath, mtimeMs: 1234),
            "tarmac-card://img/%2Ftmp%2Fmy%20docs%20100%25%23%3F%2F%E5%9C%96%E8%A1%A8%2Fimg%2Fx.png?v=1234"
        )
        XCTAssertTrue(DocImage.src("img/x.png", docPath: docPath, mtimeMs: nil).hasSuffix("?v=0"))
    }

    /// "Same image inputs give the same URL".
    func testTheSameInputsGiveTheSameURL() {
        XCTAssertEqual(
            DocImage.src("img/x.png", docPath: "/r/README.md", mtimeMs: 1_700_000_000_000),
            DocImage.src("img/x.png", docPath: "/r/README.md", mtimeMs: 1_700_000_000_000)
        )
    }
}

/// Spec 2612.0001: each local URL of a `srcset` is re-addressed by the rule of
/// `src`, and the `docImages` message is answered by attribute.
final class DocImageSrcsetTests: XCTestCase {
    private func img(_ path: String) -> String {
        CardURL.src(path: path, mtimeMs: 5, host: .img)
    }

    private func srcset(_ value: String) -> String {
        DocImage.srcset(value, docPath: "/r/README.md", mtimeMs: 5)
    }

    private func address(_ body: Any) -> [String] {
        DocImage.address(body, docPath: "/r/README.md", mtimeMs: 5)
    }

    /// "One local candidate is re-addressed".
    func testOneLocalCandidateIsReAddressed() {
        XCTAssertEqual(srcset("assets/logo-dark.svg"), img("/r/assets/logo-dark.svg"))
    }

    /// "Descriptors are kept".
    func testDescriptorsAreKept() {
        XCTAssertEqual(srcset("a.png 1x, b.png 2x"), "\(img("/r/a.png")) 1x, \(img("/r/b.png")) 2x")
        XCTAssertEqual(srcset("a.png 480w"), "\(img("/r/a.png")) 480w")
    }

    /// "Non-local candidates are left as written".
    func testNonLocalCandidatesAreLeftAsWritten() {
        XCTAssertEqual(srcset("https://h/x.png 2x, a.png"), "https://h/x.png 2x, \(img("/r/a.png"))")
    }

    /// "A comma inside a data URL stays".
    func testACommaInsideADataURLStays() {
        XCTAssertEqual(
            srcset("data:image/png;base64,AA,BB 1x, a.png 2x"),
            "data:image/png;base64,AA,BB 1x, \(img("/r/a.png")) 2x"
        )
    }

    /// "Trailing commas after a URL are dropped".
    func testTrailingCommasAfterAURLAreDropped() {
        XCTAssertEqual(srcset("a.png,, b.png"), "\(img("/r/a.png")), \(img("/r/b.png"))")
        XCTAssertEqual(srcset("https://h/x.png,"), "https://h/x.png")
    }

    /// "A comma with no space stays in the URL".
    func testACommaWithNoSpaceStaysInTheURL() {
        XCTAssertEqual(srcset("a.png,b.png"), img("/r/a.png,b.png"))
    }

    /// "A comma in parentheses stays in the descriptor".
    func testACommaInParenthesesStaysInTheDescriptor() {
        XCTAssertEqual(srcset("a.png x(1, 2), b.png"), "\(img("/r/a.png")) x(1, 2), \(img("/r/b.png"))")
    }

    /// "Parentheses do not nest".
    func testParenthesesDoNotNest() {
        XCTAssertEqual(srcset("a.png x((1), b.png"), "\(img("/r/a.png")) x((1), \(img("/r/b.png"))")
    }

    /// "An unclosed parenthesis runs to the end".
    func testAnUnclosedParenthesisRunsToTheEnd() {
        XCTAssertEqual(srcset("a.png x(1, b.png"), "\(img("/r/a.png")) x(1, b.png")
    }

    /// "Whitespace around candidates is dropped".
    func testWhitespaceAroundCandidatesIsDropped() {
        XCTAssertEqual(srcset("\n a.png 2x ,\tb.png "), "\(img("/r/a.png")) 2x, \(img("/r/b.png"))")
    }

    /// "An empty srcset stays empty".
    func testAnEmptySrcsetStaysEmpty() {
        for value in ["", "   ", " , ,"] {
            XCTAssertEqual(srcset(value), "", value.debugDescription)
        }
    }

    /// "A space or comma in a name cannot split a candidate".
    func testASpaceOrCommaInANameCannotSplitACandidate() {
        let once = srcset("my%20logo.svg 2x, a%2Cb.svg")
        XCTAssertEqual(once, "\(img("/r/my logo.svg")) 2x, \(img("/r/a,b.svg"))")
        XCTAssertEqual(srcset(once), once)
    }

    /// "Each value is answered by its attribute".
    func testEachValueIsAnsweredByItsAttribute() {
        XCTAssertEqual(
            address([["src", "a.png"], ["srcset", "b.png 2x"], ["src", "my logo.png"]]),
            [img("/r/a.png"), "\(img("/r/b.png")) 2x", img("/r/my logo.png")]
        )
    }

    /// "An unknown attribute is answered as given".
    func testAnUnknownAttributeIsAnsweredAsGiven() {
        XCTAssertEqual(address([["href", "a.png"]]), ["a.png"])
    }

    /// "An entry that is not a pair of strings is answered with an empty value".
    func testAnEntryThatIsNotAPairOfStringsIsAnsweredWithAnEmptyValue() {
        let body: [Any] = ["a.png", ["src"], [1, 2], ["src", "a.png", "x"], ["src", "b.png"]]
        XCTAssertEqual(address(body), ["", "", "", "", img("/r/b.png")])
    }

    /// "A body that is not a list is answered with nothing".
    func testABodyThatIsNotAListIsAnsweredWithNothing() {
        XCTAssertEqual(address(42), [])
        XCTAssertEqual(address("a.png"), [])
    }
}
