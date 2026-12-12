import XCTest

@testable import TarmacKit

/// A markdown card's reads of its file and the renders of its page, as a
/// capture's settle reads them (spec 2612.0002).
final class MarkdownReadsTests: XCTestCase {
    private let path = "/w/doc.md"

    private func bytes(_ text: String) -> Result<Data, any Error> { .success(Data(text.utf8)) }

    /// A card whose page is up and that rendered "# A" as read 1 on page 1.
    private func shown() -> MarkdownReads {
        var reads = MarkdownReads()
        reads.pageLoading()
        reads.pageLoaded()
        let read = reads.read(capture: false)
        XCTAssertEqual(reads.ended(read, .init(bytes("# A"), path: path)), .render("# A"))
        reads.rendered(read: read, page: 1)
        return reads
    }

    /// 2612.0002 "Markdown read equal to last is not rendered": the reads'
    /// half. The capture's read of the text the page has renders nothing and
    /// ends; the render it waits for is the one of the read it equals.
    func testACapturesReadOfTheShownTextRendersNothing() {
        var reads = shown()
        let capture = reads.read(capture: true)
        XCTAssertEqual(reads.ended(capture, .init(bytes("# A"), path: path)), .same)
        XCTAssertEqual(reads.settle.ended, capture)
        XCTAssertEqual(reads.settle.shown, 1)
        XCTAssertTrue(reads.settle.rendered)

        let other = reads.read(capture: true)
        XCTAssertEqual(reads.ended(other, .init(bytes("# B"), path: path)), .render("# B"))
        XCTAssertEqual(reads.settle.shown, other)
        XCTAssertFalse(reads.settle.rendered, "its render has not ended")
        reads.rendered(read: other, page: 1)
        XCTAssertTrue(reads.settle.rendered)

        let change = reads.read(capture: false)
        XCTAssertEqual(
            reads.ended(change, .init(bytes("# B"), path: path)), .render("# B"), "a change renders as today")
    }

    /// A render that is still running when the capture's equal read ends is
    /// the one the settle waits for.
    func testAnEqualReadWaitsForTheRenderStillRunning() {
        var reads = MarkdownReads()
        reads.pageLoading()
        reads.pageLoaded()
        let first = reads.read(capture: false)
        _ = reads.ended(first, .init(bytes("# A"), path: path))
        let capture = reads.read(capture: true)
        XCTAssertEqual(reads.ended(capture, .init(bytes("# A"), path: path)), .same)
        XCTAssertFalse(reads.settle.rendered)
        reads.rendered(read: first, page: 1)
        XCTAssertTrue(reads.settle.rendered)
    }

    /// A read that a later one replaced is dropped, and the later one's end
    /// is what the capture's read waits for.
    func testALaterReadEndsTheCapturesRead() {
        var reads = shown()
        let capture = reads.read(capture: true)
        let change = reads.read(capture: false)
        XCTAssertEqual(reads.settle.asked, change)
        XCTAssertEqual(reads.ended(change, .init(bytes("# C"), path: path)), .render("# C"))
        XCTAssertEqual(reads.ended(capture, .init(bytes("# B"), path: path)), .stale)
        XCTAssertEqual(reads.settle.ended, change)
    }

    /// 2612.0002 "Gone doc refuses": the reads' half. Only the capture's
    /// read finds the file gone; a change's read shows why, as today.
    func testACapturesReadOfNoFileIsGone() {
        var reads = shown()
        let none: Result<Data, any Error> = .failure(FileBytes.ReadError(code: ENOENT))
        let capture = reads.read(capture: true)
        XCTAssertEqual(reads.ended(capture, .init(none, path: path)), .gone)
        XCTAssertEqual(reads.settle.gone, capture)
        XCTAssertEqual(reads.settle.shown, 1, "the page keeps what it shows")

        let change = reads.read(capture: false)
        guard case .render(let note) = reads.ended(change, .init(none, path: path)) else { return XCTFail("no render") }
        XCTAssertTrue(note.contains("could not read \(path)"))
    }

    /// A capture's read asked while a change's read is out makes that one
    /// stale, so it answers for both: it finds the file gone for the capture
    /// and shows why on the card, as the change's read would.
    func testACapturesReadAnswersForTheChangesReadItReplaced() {
        var reads = shown()
        let none: Result<Data, any Error> = .failure(FileBytes.ReadError(code: ENOENT))
        let change = reads.read(capture: false)
        let capture = reads.read(capture: true)
        guard case .render(let note) = reads.ended(capture, .init(none, path: path)) else {
            return XCTFail("the card shows no note")
        }
        XCTAssertTrue(note.contains("could not read \(path)"))
        XCTAssertEqual(reads.settle.gone, capture)
        XCTAssertEqual(reads.ended(change, .init(none, path: path)), .stale)

        let text = reads.read(capture: false)
        let equal = reads.read(capture: true)
        XCTAssertEqual(reads.ended(equal, .init(bytes("# A"), path: path)), .render("# A"), "a change renders as today")
        XCTAssertEqual(reads.ended(text, .init(bytes("# A"), path: path)), .stale)
    }

    /// A change's read asked while the capture's read is out answers for the
    /// capture too: it finds the file gone for it, so the capture refuses
    /// and does not take a picture of the note.
    func testAChangesReadThatReplacedTheCapturesFindsTheFileGone() {
        var reads = shown()
        let none: Result<Data, any Error> = .failure(FileBytes.ReadError(code: ENOENT))
        let capture = reads.read(capture: true)
        let change = reads.read(capture: false)
        guard case .render(let note) = reads.ended(change, .init(none, path: path)) else {
            return XCTFail("the card shows no note")
        }
        XCTAssertTrue(note.contains("could not read \(path)"))
        XCTAssertEqual(reads.settle.gone, change)
        XCTAssertEqual(reads.ended(capture, .init(none, path: path)), .stale)
    }

    /// A change's read asked after the capture's read ended finds the file
    /// gone too: the settle refuses on the latest read, whoever asked it.
    func testAChangesReadAfterTheCapturesFindsTheFileGone() {
        var reads = shown()
        let capture = reads.read(capture: true)
        XCTAssertEqual(reads.ended(capture, .init(bytes("# A"), path: path)), .same)
        let change = reads.read(capture: false)
        guard case .render = reads.ended(change, .init(.failure(FileBytes.ReadError(code: ENOENT)), path: path)) else {
            return XCTFail("the card shows no note")
        }
        XCTAssertEqual(reads.settle.gone, change)
    }

    /// A capture's read that replaced another capture's read is still the
    /// capture's alone: it renders no equal text and shows no gone file.
    func testACapturesReadThatReplacedACapturesReadIsTheCapturesAlone() {
        var reads = shown()
        _ = reads.read(capture: true)
        let equal = reads.read(capture: true)
        XCTAssertEqual(reads.ended(equal, .init(bytes("# A"), path: path)), .same)

        _ = reads.read(capture: true)
        let gone = reads.read(capture: true)
        XCTAssertEqual(reads.ended(gone, .init(.failure(FileBytes.ReadError(code: ENOENT)), path: path)), .gone)
        XCTAssertEqual(reads.settle.shown, 1, "the page keeps what it shows")
    }

    /// A render is of a page: one that ends after the page was loaded again
    /// is not the new page's, which renders the text it is given.
    func testARenderIsOfItsPage() {
        var reads = shown()
        reads.pageLoading()
        XCTAssertFalse(reads.settle.pageUp)
        XCTAssertEqual(reads.settle.page, 2)
        reads.pageLoaded()
        reads.rendered(read: 1, page: 1)
        XCTAssertFalse(reads.settle.rendered, "the old page's render")
        reads.rendered(read: 1, page: 2)
        XCTAssertTrue(reads.settle.rendered)
    }
}
