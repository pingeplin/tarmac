import XCTest

@testable import TarmacKit

/// Spec 2612.0007.
final class CommandLineToolTests: XCTestCase {
    private typealias Tool = CommandLineTool

    private static let app = "/Applications/Tarmac.app"
    private static let home = "/Users/someone"
    private static let ours = Tool.Found.link(to: "/Applications/Tarmac.app/Contents/MacOS/tarmac")
    private static let old = Tool.Found.link(to: "/old/Tarmac.app/Contents/MacOS/tarmac")
    private static let noSpace =
        "0:99: execution error: ln: /usr/local/bin/tarmac: No space left on device (1)\n"

    private func refusal(_ found: Tool.Found, bundle: String = app) -> Tool.Message? {
        Tool.refusal(bundle: bundle, home: Self.home) { found }
    }

    // MARK: Before anything is made

    func testAnAppOutsideApplicationsIsToldToMove() {
        for bundle in [
            "/Volumes/Tarmac/Tarmac.app", "/private/var/folders/x/T/AppTranslocation/1/d/Tarmac.app",
            "/Users/someone/tarmac/dist/Tarmac.app", "/ApplicationsOld/Tarmac.app",
            "/Users/someone/ApplicationsOld/Tarmac.app", "/Users/other/Applications/Tarmac.app",
        ] {
            let message = Tool.refusal(bundle: bundle, home: Self.home) {
                XCTFail("looked at the disk for \(bundle)")
                return .nothing
            }
            XCTAssertEqual(message, .notInApplications, bundle)
        }
    }

    func testAnAppInApplicationsMayLink() {
        for bundle in [
            Self.app, "/Applications/Tools/Tarmac.app", "/Users/someone/Applications/Tarmac.app",
            "/applications/Tarmac.app",
        ] {
            XCTAssertNil(refusal(.nothing, bundle: bundle), bundle)
        }
    }

    func testOurOwnLinkIsAlreadyInstalled() {
        XCTAssertEqual(refusal(Self.ours), .alreadyInstalled)
        XCTAssertEqual(
            refusal(
                .link(to: "/Applications/Tarmac 2.app/Contents/MacOS/tarmac"), bundle: "/Applications/Tarmac 2.app"),
            .alreadyInstalled)
    }

    func testALinkIntoAnotherTarmacIsReplaced() {
        XCTAssertNil(refusal(Self.old))
        XCTAssertNil(refusal(Self.ours, bundle: "/Users/someone/Applications/Tarmac.app"))
    }

    func testAnythingElseIsLeftAlone() {
        for found: Tool.Found in [
            .other, .link(to: "/opt/homebrew/Caskroom/tarmac/0.27.0/tarmac"),
            .link(to: "/x/NotTarmac.app/Contents/MacOS/tarmac"),
        ] {
            XCTAssertEqual(refusal(found), .blocked)
        }
    }

    // MARK: Afterwards

    private func result(_ found: Tool.Found, _ stderr: String) -> Tool.Message? {
        Tool.result(found: found, bundle: Self.app, stderr: stderr)
    }

    func testALinkThatIsThereCountsAsInstalledWhateverTheCommandSaid() {
        for stderr in ["", "0:17: execution error: User canceled. (-128)\n", Self.noSpace] {
            XCTAssertEqual(result(Self.ours, stderr), .installed)
        }
    }

    func testARefusedPasswordSaysNothing() {
        for found in [Tool.Found.nothing, Self.old, .other] {
            XCTAssertNil(result(found, "0:17: execution error: User canceled. (-128)\n"))
        }
        XCTAssertNotNil(result(.nothing, "ln: (-128) x: No space left on device (1)"))
    }

    func testAFailureGivesTheReasonOfMacOS() {
        for (stderr, reason) in [
            (Self.noSpace, "No space left on device."),
            ("ln: /usr/local/bin//tarmac: File exists\n", "File exists."),
            ("0:9: execution error: Not allowed. (-60007)", "Not allowed."),
            ("0:19: execution error: 發生類型-60007的錯誤。 (-60007)\n", "發生類型-60007的錯誤。"),
            ("0:9: execution error: Stop! (1)", "Stop!"), ("0:9: execution error: 停！ (1)", "停！"),
            ("0:9: execution error: Why? (1)", "Why?"), ("0:9: execution error: 為什麼？ (1)", "為什麼？"),
            ("", "The command failed."), ("\n", "The command failed."),
        ] {
            for found in [Tool.Found.nothing, Self.old, .other] {
                XCTAssertEqual(result(found, stderr), .failed(reason))
            }
        }
    }

    func testEachMessageHasTheApprovedText() {
        let path = "/usr/local/bin/tarmac"
        for (message, title, body, shown) in [
            (.installed, "The tarmac command is installed.", "Open a new terminal window to use it.", path),
            (.alreadyInstalled, "The tarmac command is already installed.", nil, path),
            (
                .blocked, "The tarmac command was not installed.",
                "/usr/local/bin/tarmac already exists and is not Tarmac's. It was not changed.", nil
            ),
            (
                .notInApplications, "Move Tarmac to the Applications folder first.",
                "Then choose Install Command Line Tool… again.", nil
            ),
            (
                .failed("No space left on device."), "The tarmac command could not be installed.",
                "macOS said: No space left on device.", nil
            ),
        ] as [(Tool.Message, String, String?, String?)] {
            XCTAssertEqual(message.panel, UpdatePanel(title: title, body: body, path: shown, buttons: [.ok]))
        }
    }

    // MARK: On a real disk

    private var root: URL!
    private var folder: String { root.appendingPathComponent("bin").path }
    private var link: String { folder + "/tarmac" }
    private let target = "/Applications/Tarmac.app/Contents/MacOS/tarmac"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try run("/bin/chmod", ["-R", "u+rwx", root.path])
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @discardableResult
    private func make(_ target: String? = nil, umask: String = "022") throws -> Int32 {
        try run(
            "/bin/sh",
            ["-c", "umask \(umask); exec /bin/sh -c \"$@\"", "sh", Tool.shellText, "sh", target ?? self.target, folder]
        )
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    private func makeLink(to old: String) throws {
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: old)
    }

    private func entries(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path).sorted()
    }

    func testWhatIsAtThePathIsReadWithoutFollowingIt() throws {
        XCTAssertEqual(Tool.look(at: link), .nothing, "a missing folder")
        try Data().write(to: URL(fileURLWithPath: folder))
        XCTAssertEqual(Tool.look(at: link), .nothing, "a file in the folder's place")
        try FileManager.default.removeItem(atPath: folder)
        try makeFolder()
        XCTAssertEqual(Tool.look(at: link), .nothing)
        try Data().write(to: URL(fileURLWithPath: link))
        XCTAssertEqual(Tool.look(at: link), .other)
        for old in [link + ".real", "/nowhere/工具"] {
            try? FileManager.default.removeItem(atPath: link)
            try Data().write(to: URL(fileURLWithPath: link + ".real"))
            try makeLink(to: old)
            XCTAssertEqual(Tool.look(at: link), .link(to: old))
        }
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: false)
        XCTAssertEqual(Tool.look(at: link), .other)
        try run("/bin/chmod", ["000", folder])
        XCTAssertEqual(Tool.look(at: link), .other, "a folder that may not be searched")
    }

    private static let oddBundles = [
        "/Applications/Tarmac.app", "/Applications/A p'p\"s/$(id)/Tarmac.app", "/Applications/工具/Tarmac.app",
    ]

    func testTheLinkIsMadeWithItsExactTarget() throws {
        try makeFolder()
        for bundle in Self.oddBundles {
            XCTAssertEqual(try make(Tool.target(bundle: bundle)), 0)
            XCTAssertEqual(Tool.look(at: link), .link(to: bundle + "/Contents/MacOS/tarmac"))
        }
    }

    func testThePasswordWindowSaysWhatIsInstalled() {
        XCTAssertTrue(
            Tool.privilegedScript.contains(
                """
                with prompt "Tarmac wants to install the tarmac command in /usr/local/bin." with administrator privileges
                """), Tool.privilegedScript)
    }

    func testRootLinksOnlyTheToolOfAnAppInApplications() {
        XCTAssertEqual(
            Tool.rootArguments(bundle: Self.app, home: Self.home), [Tool.shellText, target, "/usr/local/bin"])
        XCTAssertNotNil(Tool.rootArguments(bundle: "/Users/someone/Applications/Tarmac.app", home: Self.home))
        XCTAssertNil(Tool.rootArguments(bundle: "/Users/someone/tarmac/dist/Tarmac.app", home: Self.home))
    }

    /// The privileged step, less the words that ask for the password; without them in the
    /// script it must not run, because a password window would open.
    private func makeByScript(_ target: String) throws -> String {
        let words = " with administrator privileges"
        _ = try XCTUnwrap(Tool.privilegedScript.range(of: words), Tool.privilegedScript)
        return Tool.run(
            Tool.privilegedScript.replacingOccurrences(of: words, with: ""), [Tool.shellText, target, folder])
    }

    func testTheTargetSurvivesTheWayThroughTheScript() throws {
        try makeFolder()
        for bundle in Self.oddBundles {
            XCTAssertEqual(try makeByScript(Tool.target(bundle: bundle)), "")
            XCTAssertEqual(Tool.look(at: link), .link(to: bundle + "/Contents/MacOS/tarmac"))
        }
    }

    func testAFailureOfTheScriptGivesItsReason() throws {
        try makeFolder()
        try Data().write(to: URL(fileURLWithPath: link))
        XCTAssertEqual(result(.other, try makeByScript(target)), .failed("File exists."))
        let refused = Tool.run("error number -128", [])
        XCTAssertTrue(refused.hasSuffix("(-128)"), refused)
        XCTAssertNil(result(.nothing, refused))
        let broken = Tool.run("on on", [])
        XCTAssertGreaterThan(broken.count, " (-2741)".count, broken)
    }

    func testALinkIntoAnotherTarmacIsReplacedOnTheDisk() throws {
        try makeFolder()
        try makeLink(to: "/old/Tarmac.app/Contents/MacOS/tarmac")
        XCTAssertEqual(try make(), 0)
        XCTAssertEqual(Tool.look(at: link), .link(to: target))
        XCTAssertEqual(try entries(folder), ["tarmac"])
    }

    func testAnythingElseStays() throws {
        try makeFolder()
        let elsewhere = root.appendingPathComponent("elsewhere").path
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)

        for old in ["/opt/homebrew/Caskroom/tarmac/0.27.0/tarmac", "/x/NotTarmac.app/Contents/MacOS/tarmac", elsewhere]
        {
            try makeLink(to: old)
            XCTAssertFalse([0, Tool.needsPassword].contains(try make()), old)
            XCTAssertEqual(Tool.look(at: link), .link(to: old))
            XCTAssertEqual(try entries(folder), ["tarmac"])
            try FileManager.default.removeItem(atPath: link)
        }
        XCTAssertEqual(try entries(elsewhere), [])

        try Data("mine".utf8).write(to: URL(fileURLWithPath: link))
        XCTAssertFalse([0, Tool.needsPassword].contains(try make()))
        XCTAssertEqual(try String(contentsOfFile: link, encoding: .utf8), "mine")
        try FileManager.default.removeItem(atPath: link)

        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: false)
        try Data().write(to: URL(fileURLWithPath: link + "/file"))
        XCTAssertFalse([0, Tool.needsPassword].contains(try make()))
        XCTAssertEqual(try entries(link), ["file"])
    }

    func testOnlyTheFolderAsksForAPassword() throws {
        try makeFolder()
        try makeLink(to: "/old/Tarmac.app/Contents/MacOS/tarmac")
        try run("/bin/chmod", ["555", folder])
        XCTAssertEqual(try make(), Tool.needsPassword)
        XCTAssertEqual(Tool.look(at: link), Self.old)

        try run("/bin/chmod", ["755", folder])
        try FileManager.default.removeItem(atPath: folder)
        try run("/bin/chmod", ["555", root.path])
        XCTAssertEqual(try make(), Tool.needsPassword)
        XCTAssertEqual(try entries(root.path), [])
    }

    func testAMissingFolderIsMadeReadableForEveryone() throws {
        let deep = root.appendingPathComponent("local/bin").path
        XCTAssertEqual(
            try run("/bin/sh", ["-c", "umask 077; exec /bin/sh -c \"$@\"", "sh", Tool.shellText, "sh", target, deep]), 0
        )
        for path in [deep, root.appendingPathComponent("local").path] {
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o755, path)
        }
        XCTAssertEqual(Tool.look(at: deep + "/tarmac"), .link(to: target))
    }
}
