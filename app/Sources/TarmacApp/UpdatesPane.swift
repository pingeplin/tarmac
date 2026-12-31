import AppKit

/// The Updates pane of the Settings window (spec 2612.0006): one switch, which
/// is Sparkle's own setting. Without an updater it is off and disabled.
@MainActor
final class UpdatesPane: NSObject {
    private let updates: UpdateController
    private let daily = NSSwitch()
    private(set) lazy var view = makeView()

    init(updates: UpdateController) {
        self.updates = updates
    }

    func reload() {
        daily.isEnabled = updates.checksDaily != nil
        daily.state = updates.checksDaily == true ? .on : .off
    }

    @objc private func toggle(_ sender: NSSwitch) {
        updates.checksDaily = sender.state == .on
        reload()
    }

    private func makeView() -> NSView {
        reload()
        daily.target = self
        daily.action = #selector(toggle(_:))
        daily.setAccessibilityLabel("Check for updates daily")
        let help = NSTextField(labelWithString: "No update is downloaded until you press Update.")
        help.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        help.textColor = .secondaryLabelColor
        let text = NSStackView(views: [NSTextField(labelWithString: "Check for updates daily"), help])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        let row = NSStackView()
        row.addView(text, in: .leading)
        row.addView(daily, in: .trailing)
        return SettingsGroup.box(holding: row)
    }
}
