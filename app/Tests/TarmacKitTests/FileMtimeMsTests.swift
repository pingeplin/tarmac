import Foundation
import XCTest

@testable import TarmacKit

final class FileMtimeMsTests: XCTestCase {
    /// 2612.0002 "Mtime in ms matches the daemon rule".
    func testMtimeInMsMatchesTheDaemonRule() {
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: 1_700_000_000, tv_nsec: 123_999_000)), 1_700_000_000_123)
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: -1, tv_nsec: 999_500_000)), 0, "0.0005 s before 1970")
        let pastLimit = Int(UInt64.max / 1000) + 1
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: pastLimit, tv_nsec: 0)), 0, "past the u64 ms limit")
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: Int.max, tv_nsec: 999_999_999)), 0, "the largest time")
        XCTAssertEqual(
            FileMtimeMs.of(timespec(tv_sec: Int(UInt64.max / 1000), tv_nsec: 615_999_999)), UInt64.max,
            "the last ms that fits")
    }

    /// 2612.0002 "Gone doc refuses": a capture's stat of the doc gives its
    /// mtime by the rule, and nothing for a file that is not there.
    func testTheStatOfAFileGivesItsMtimeAndNoneForNoFile() throws {
        let directory = NSTemporaryDirectory() + "tarmac-mtime-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let file = directory + "/doc.html"
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data()))
        var times = [
            timespec(tv_sec: 1_700_000_000, tv_nsec: 0), timespec(tv_sec: 1_700_000_000, tv_nsec: 123_999_000),
        ]
        XCTAssertEqual(utimensat(AT_FDCWD, file, &times, 0), 0)
        XCTAssertEqual(FileMtimeMs.ofFile(atPath: file), 1_700_000_000_123)
        XCTAssertNil(FileMtimeMs.ofFile(atPath: directory + "/gone.html"))
    }

    /// Any stat failure is "gone" (spec 2612.0002, *Decisions after slice
    /// 3*): a file in a directory it may not search gives nothing, as no file
    /// does.
    func testAStatThatFailsForNoPermissionGivesNothing() throws {
        let directory = NSTemporaryDirectory() + "tarmac-mtime-\(UUID().uuidString)"
        let closed = directory + "/closed"
        try FileManager.default.createDirectory(atPath: closed, withIntermediateDirectories: true)
        let file = closed + "/doc.html"
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data()))
        XCTAssertEqual(chmod(closed, 0), 0)
        addTeardownBlock {
            chmod(closed, 0o755)
            try? FileManager.default.removeItem(atPath: directory)
        }
        var info = stat()
        XCTAssertEqual(stat(file, &info), -1)
        XCTAssertEqual(errno, EACCES, "the stat fails for no permission")
        XCTAssertNil(FileMtimeMs.ofFile(atPath: file))
    }
}
