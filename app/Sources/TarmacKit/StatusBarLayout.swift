/// Who gives way in the status bar.
public enum StatusBarLayout {
    /// The width of the link's text: a long reason gives way to the update mark.
    public static func linkWidth(text: Double, room: Double, gap: Double, mark: Double?) -> Double {
        let taken = mark.map { gap + $0 } ?? 0
        return min(text, max(0, room - taken))
    }
}
