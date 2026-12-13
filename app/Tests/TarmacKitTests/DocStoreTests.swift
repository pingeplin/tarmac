import XCTest

@testable import TarmacKit

@MainActor
final class DocStoreTests: XCTestCase {
    private func doc(
        _ path: String,
        via: String = "cli",
        repo: String? = nil,
        repoRoot: String? = nil,
        repoColor: Int? = nil,
        read: Bool = false,
        lastChangedMs: UInt64? = nil,
        lastOpenedMs: UInt64? = nil
    ) -> RestoreDoc {
        RestoreDoc(
            path: path, via: via, repo: repo, repoRoot: repoRoot, repoColor: repoColor,
            read: read, lastChangedMs: lastChangedMs, lastOpenedMs: lastOpenedMs
        )
    }

    // MARK: - Order

    func testRestoreKeepsTheDaemonsOrderAndDedupes() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md"), doc("/r/b.md"), doc("/r/a.md"), doc("/r/c.md")])
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md", "/r/b.md", "/r/c.md"])
    }

    func testDocOpenedAppendsNewAndNeverMovesExisting() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md"), doc("/r/b.md")])

        XCTAssertTrue(store.applyDocOpened(doc("/r/c.md")))
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md", "/r/b.md", "/r/c.md"])

        // Re-open updates in place, keeps the slot.
        XCTAssertFalse(store.applyDocOpened(doc("/r/a.md", read: false, lastOpenedMs: 99)))
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md", "/r/b.md", "/r/c.md"])
        XCTAssertEqual(store.doc(for: "/r/a.md")?.lastOpenedMs, 99)
    }

    func testFileEventForUnregisteredPathIsIgnored() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md")])
        var fired = false
        store.onChange = { fired = true }
        store.applyFileEvent(path: "/r/ghost.md", mtimeMs: 1)
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md"])
        XCTAssertFalse(fired)
    }

    // MARK: - Read state

    func testReopenedDocCarriesDaemonReadState() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md", read: true)])
        // A cli re-open re-arms unread (daemon-decided; the entry is the truth).
        store.applyDocOpened(doc("/r/a.md", read: false))
        XCTAssertEqual(store.doc(for: "/r/a.md")?.read, false)
    }

    func testFileEventDoesNotTouchRead() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md", read: true)])
        store.applyFileEvent(path: "/r/a.md", mtimeMs: 7)
        XCTAssertEqual(store.doc(for: "/r/a.md")?.read, true)
        XCTAssertEqual(store.doc(for: "/r/a.md")?.lastChangedMs, 7)
    }

    // MARK: - Close

    func testRemoveDropsTheDocAndItsSlot() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md"), doc("/r/b.md"), doc("/r/c.md")])
        var changes = 0
        store.onChange = { changes += 1 }
        store.remove("/r/b.md")
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md", "/r/c.md"])
        XCTAssertNil(store.doc(for: "/r/b.md"))
        XCTAssertEqual(store.doc(for: "/r/c.md")?.path, "/r/c.md")
        XCTAssertEqual(changes, 1)
    }

    func testRemovingAnUnknownDocChangesNothing() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.md")])
        var changes = 0
        store.onChange = { changes += 1 }
        store.remove("/r/zzz.md")
        XCTAssertEqual(store.docs.map(\.path), ["/r/a.md"])
        XCTAssertEqual(changes, 0)
    }

    // MARK: - Re-open

    /// A re-open that names no repo, owner or change time keeps what the doc had.
    func testAReopenKeepsWhatTheNewEntryLeavesOut() {
        let store = DocStore()
        var first = doc("/r/a.md", repo: "api", repoRoot: "/r", repoColor: 2, lastChangedMs: 77)
        first.termID = "t1"
        store.applyDocOpened(first)
        store.applyDocOpened(doc("/r/a.md", via: "user"))
        let kept = store.doc(for: "/r/a.md")
        XCTAssertEqual(kept?.repo, "api")
        XCTAssertEqual(kept?.repoRoot, "/r")
        XCTAssertEqual(kept?.repoColor, 2)
        XCTAssertEqual(kept?.termID, "t1")
        XCTAssertEqual(kept?.lastChangedMs, 77)
        XCTAssertEqual(kept?.via, "user")
    }

    func testAReopenTakesWhatTheNewEntryCarries() {
        let store = DocStore()
        var first = doc("/r/a.md", repoColor: 2, lastChangedMs: 77)
        first.termID = "t1"
        store.applyDocOpened(first)
        var second = doc("/r/a.md", repoColor: 3, lastChangedMs: 99)
        second.termID = "t2"
        store.applyDocOpened(second)
        let kept = store.doc(for: "/r/a.md")
        XCTAssertEqual(kept?.repoColor, 3)
        XCTAssertEqual(kept?.termID, "t2")
        XCTAssertEqual(kept?.lastChangedMs, 99)
    }

    // MARK: - Two forms of one name (spec 2611.0034)

    private let nfc = "/v/\u{e9}/a.md"
    private let nfd = "/v/e\u{301}/a.md"

    private func stored(_ store: DocStore, _ path: String) -> RestoreDoc? {
        store.docs.first { Array($0.path.utf8) == Array(path.utf8) }
    }

    func testRestoreKeepsBothFormsAsTwoDocs() {
        let store = DocStore()
        store.applyRestore([doc(nfc), doc(nfd)])
        XCTAssertEqual(store.docs.count, 2)
        XCTAssertEqual(store.doc(for: nfc).map { Array($0.path.utf8) }, Array(nfc.utf8))
        XCTAssertEqual(store.doc(for: nfd).map { Array($0.path.utf8) }, Array(nfd.utf8))
    }

    func testOpenInTheOtherFormIsANewDoc() {
        let store = DocStore()
        store.applyRestore([doc(nfc)])
        XCTAssertTrue(store.applyDocOpened(doc(nfd)))
        XCTAssertEqual(store.docs.count, 2)
    }

    func testFileEventGoesOnlyToItsOwnForm() {
        let store = DocStore()
        store.applyRestore([doc(nfd, lastChangedMs: 1), doc(nfc, lastChangedMs: 1)])
        store.applyFileEvent(path: nfd, mtimeMs: 42)
        XCTAssertEqual(stored(store, nfd)?.lastChangedMs, 42)
        XCTAssertEqual(stored(store, nfc)?.lastChangedMs, 1)
    }

    func testCloseRemovesOnlyItsOwnForm() {
        let store = DocStore()
        store.applyRestore([doc(nfd), doc(nfc)])
        store.remove(nfd)
        XCTAssertEqual(store.docs.map { Array($0.path.utf8) }, [Array(nfc.utf8)])
    }

    // MARK: - A capture's bring-up (spec 2612.0002)

    private func address(_ store: DocStore, _ path: String) -> String {
        CardURL.src(path: path, mtimeMs: store.doc(for: path)?.lastChangedMs)
    }

    /// 2612.0002 "HTML card that missed a change reloads once": the store's
    /// half. The capture takes M2 as a `file_event` would; the `file_event`
    /// with M2 that comes later gives the same address, so no new load.
    func testACaptureBringUpAndTheLaterFileEventGiveOneAddress() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.html", lastChangedMs: 1)])
        store.applyFileEvent(path: "/r/a.html", mtimeMs: 2)
        let broughtUp = address(store, "/r/a.html")
        store.applyFileEvent(path: "/r/a.html", mtimeMs: 2)
        XCTAssertEqual(address(store, "/r/a.html"), broughtUp)
        XCTAssertEqual(broughtUp, CardURL.src(path: "/r/a.html", mtimeMs: 2))
    }

    /// 2612.0002 "Re-open with an older mtime reloads".
    func testReopenWithAnOlderMtimeReloads() {
        let store = DocStore()
        store.applyRestore([doc("/r/a.html", lastChangedMs: 1)])
        store.applyFileEvent(path: "/r/a.html", mtimeMs: 2)
        let captured = address(store, "/r/a.html")
        store.applyDocOpened(doc("/r/a.html", lastChangedMs: 1))
        let reopened = address(store, "/r/a.html")
        XCTAssertNotEqual(reopened, captured, "one more load")
        store.applyFileEvent(path: "/r/a.html", mtimeMs: 2)
        XCTAssertNotEqual(address(store, "/r/a.html"), reopened, "and one more")
    }
}
