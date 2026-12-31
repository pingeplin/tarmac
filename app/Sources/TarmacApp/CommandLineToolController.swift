import AppKit
import TarmacKit

/// *Install Command Line Tool…* (spec 2612.0007): runs what `CommandLineTool`
/// decides. The password window belongs to a child process, so the terminals go on.
@MainActor
final class CommandLineToolController: NSObject, NSMenuItemValidation {
    static let installAction = #selector(install(_:))

    private let bundle = Bundle.main.bundlePath
    private let say: (CommandLineTool.Message?) -> Void
    private let showWindow: () -> Void
    private var isRunning = false

    init(say: @escaping (CommandLineTool.Message?) -> Void, showWindow: @escaping () -> Void) {
        self.say = say
        self.showWindow = showWindow
        super.init()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        !isRunning
    }

    @objc func install(_ sender: Any?) {
        showWindow()
        let refusal = CommandLineTool.refusal(bundle: bundle, home: NSHomeDirectory()) {
            CommandLineTool.look(at: CommandLineTool.path)
        }
        say(refusal)
        guard refusal == nil else { return }
        isRunning = true
        Task {
            let stderr = await makeLink()
            isRunning = false
            say(
                CommandLineTool.result(
                    found: CommandLineTool.look(at: CommandLineTool.path), bundle: bundle, stderr: stderr))
        }
    }

    private func makeLink() async -> String {
        let (target, folder) = (CommandLineTool.target(bundle: bundle), CommandLineTool.folder)
        let own = await Self.run("/bin/sh", ["-c", CommandLineTool.shellText, "sh", target, folder])
        guard own.status == CommandLineTool.needsPassword, let app = Bundle.main.executablePath else {
            return own.stderr
        }
        return await Self.run(app, [CommandLineTool.askArgument]).stderr
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async -> (status: Int32, stderr: String)
    {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let stderr = Pipe()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                // Ends with the app: the second process waits for that (`main.swift`).
                process.standardInput = Pipe()
                process.standardOutput = FileHandle.nullDevice
                process.standardError = stderr
                do { try process.run() } catch { return done.resume(returning: (-1, "")) }
                let said = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                done.resume(returning: (process.terminationStatus, said))
            }
        }
    }
}
