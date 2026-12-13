/// What the host tells an HTML card's document, as `card_shim.js` reads it.
/// Each is a state the shim applies as given; none asks a question.
public enum CardHostMessage: Equatable, Sendable {
    /// The root zoom the document is laid out at.
    case zoom(Double)
    /// Whether the card is culled. Re-sending the same value changes nothing.
    case cull(Bool)
    /// Where the root is scrolled to, in the document's own units: the scroll
    /// thumb is being dragged.
    case scrollTo(Double)
    /// The CSS properties for the user's fonts, which the root takes as given.
    case fonts(CardFontVariables)
    /// Whether a capture is open (spec 2612.0002), and whether the current
    /// load has been on screen.
    case capture(open: Bool, drawn: Bool)
    /// One hand-run round; the report says whether a timer is due within
    /// `within` ms, and carries `round`.
    case tick(within: Double, round: Int)
    /// A snapshot is next.
    case preSnapshot
    /// Report now, with a timer due within `within` ms counted; the report
    /// carries `id`.
    case ask(within: Double, id: Int)

    /// The message as a JSON object, which is also a JavaScript literal.
    public var json: String {
        switch self {
        case .zoom(let z):
            return #"{"tarmac":"zoom","z":\#(z.javaScriptString)}"#
        case .cull(let culled):
            return #"{"tarmac":"cull","culled":\#(culled)}"#
        case .scrollTo(let y):
            return #"{"tarmac":"scrollTo","y":\#(y.javaScriptString)}"#
        case .fonts(let fonts):
            return #"{"tarmac":"fonts","vars":\#(fonts.json)}"#
        case .capture(let open, let drawn):
            return #"{"tarmac":"capture","open":\#(open),"drawn":\#(drawn)}"#
        case .tick(let within, let round):
            return #"{"tarmac":"tick","within":\#(within.javaScriptString),"round":\#(round)}"#
        case .preSnapshot:
            return #"{"tarmac":"preSnapshot"}"#
        case .ask(let within, let id):
            return #"{"tarmac":"ask","within":\#(within.javaScriptString),"id":\#(id)}"#
        }
    }
}
