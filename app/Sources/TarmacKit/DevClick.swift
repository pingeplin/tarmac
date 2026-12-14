/// The controls `tarmac dev click` can name (spec 2611.0015 D16, narrowed by
/// 2612.0003): a closed set, owned by the app as it owns `key` combos. The CLI
/// sends a name as it is, so one definition decides which names exist.
public enum DevClick {
    /// A control as the model that draws it names it; `rawValue` is its wire
    /// name.
    public enum Control: String, CaseIterable, Equatable, Sendable {
        /// The header's `resume` chip.
        case resumeChip = "resume_chip"
    }

    /// What a terminal card shows now, from the model that draws it.
    public static func present(chip: ResumeHeaderChip.Model?) -> [Control] {
        chip == nil ? [] : [.resumeChip]
    }

    /// `click`'s reply, read after the UI settled: what the click was, and the
    /// two facts of `focus`'s reply. The caller reads the rest with `snapshot`.
    public static func reply(
        card: String, control: Control, selectedCard: String?, keyboardFocus: DevSnapshot.KeyboardFocus
    ) -> JSONValue {
        guard
            case .object(var fields) = DevSnapshot.focusReply(selectedCard: selectedCard, keyboardFocus: keyboardFocus)
        else { return .null }
        fields["card"] = .string(card)
        fields["control"] = .string(control.rawValue)
        return .object(fields)
    }
}
