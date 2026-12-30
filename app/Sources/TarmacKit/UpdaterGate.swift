/// Whether this launch may update itself (spec 2612.0006): only the installed
/// app. The app that an update relaunches does not inherit these variables, so
/// a pinned one would come back on the installed app's daemon and replace it.
public enum UpdaterGate {
    static let pins = ["TARMAC_SOCKET", "TARMAC_STATE", "TARMAC_CONFIG_DIR", "TARMAC_DEV_SOCKET", "TARMAC_DAEMON"]

    public static func allows(channel: ChannelPaths.Channel, env: [String: String]) -> Bool {
        channel == .release && pins.allSatisfy { env[$0]?.isEmpty ?? true }
    }
}
