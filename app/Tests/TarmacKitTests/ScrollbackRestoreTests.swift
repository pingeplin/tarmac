import XCTest

@testable import TarmacKit

@MainActor
final class ScrollbackRestoreTests: XCTestCase {
    /// #618: output shown before the reply is fed as live output, and the
    /// queries in the daemon's replayed ring are answered into the shell. The
    /// wait is longer than the 2 s limit that the hold once had.
    func testAReplyThatIsLateIsStillTheOnlyThingDelivered() async throws {
        let ring = Data("history".utf8)
        var delivered: [ScrollbackGate.Release] = []
        let restore = ScrollbackRestore(request: { _ in }, deliver: { _, release in delivered.append(release) })
        restore.mount("t1")
        restore.output("t1", ring)

        try await Task.sleep(for: .milliseconds(2200))
        restore.reply("t1", ring)

        XCTAssertEqual(delivered, [.replace(ring)])
    }
}
