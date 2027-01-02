import CoreGraphics

/// Where a terminal card goes when nothing has placed it yet.
public enum TermPlacement {
    /// The cascade step of geometry-less restored terminals.
    public static let cascadeDX: CGFloat = 43
    public static let cascadeDY: CGFloat = 40

    /// A new terminal: the first free ring slot around the prime terminal (the
    /// boot frame when nothing is prime), the same rule a fresh doc follows. It
    /// takes the size of the terminal it is placed beside, so a size the user
    /// chose carries on.
    public static func newTerminalFrame(prime: CGRect?, existing: [CGRect]) -> CGRect {
        let beside = prime ?? Placement.termFrame
        return Placement.firstFreeSlot(owner: beside, existing: existing, size: beside.size)
    }

    /// The frame of the `index`-th restored terminal tile that carries no
    /// geometry: the boot frame, one cascade step per tile before it.
    public static func restoredFrame(index: Int) -> CGRect {
        Placement.termFrame.offsetBy(
            dx: CGFloat(index) * cascadeDX, dy: CGFloat(index) * cascadeDY
        )
    }
}
