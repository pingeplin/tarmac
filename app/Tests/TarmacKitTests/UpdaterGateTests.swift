import XCTest

@testable import TarmacKit

final class UpdaterGateTests: XCTestCase {
    func testOnlyAnUnpinnedReleaseBuildUpdatesItself() {
        XCTAssertTrue(UpdaterGate.allows(channel: .release, env: ["HOME": "/Users/me", "TARMAC_TERM_ID": "t1"]))
        XCTAssertFalse(UpdaterGate.allows(channel: .dev, env: [:]))
        for name in ["TARMAC_SOCKET", "TARMAC_STATE", "TARMAC_CONFIG_DIR", "TARMAC_DEV_SOCKET", "TARMAC_DAEMON"] {
            XCTAssertFalse(UpdaterGate.allows(channel: .release, env: [name: "/tmp/x"]), name)
            XCTAssertTrue(UpdaterGate.allows(channel: .release, env: [name: ""]), "an empty \(name) is unset")
        }
    }
}
