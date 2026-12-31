/// The one panel at the board's bottom left (spec 2612.0007, D10): what the update
/// shows, or a message of the command line tool over it.
public struct SharedPanel: Sendable {
    public var message: CommandLineTool.Message?

    public init() {}

    public func panel(over update: UpdatePanel?) -> UpdatePanel? { message?.panel ?? update }

    /// Whether the press was the message's OK; the update must not get it then.
    public mutating func takes(_ button: UpdatePanel.Button) -> Bool {
        defer { message = nil }
        return message != nil
    }
}
