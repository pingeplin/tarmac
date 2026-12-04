import Foundation
import TarmacKit
import XCTest

final class LogLineTests: XCTestCase {
    func testALineArrivesWithTheTarmacPrefix() throws {
        let pipe = Pipe()
        LogLine.write("hello", to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(text, "tarmac: hello\n")
    }

    /// Ignores SIGPIPE as the app does; at its default it would end the test
    /// runner whatever the write does.
    func testAReaderThatHasGoneDoesNotEndTheWriter() throws {
        let previous = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, previous) }
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        LogLine.write("nobody reads this", to: pipe.fileHandleForWriting)
    }
}
