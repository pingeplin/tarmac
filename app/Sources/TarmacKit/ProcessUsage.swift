import Darwin

/// What a process uses, read in one call. It reads this process and any other
/// of the same user with no entitlement (spec 2611.0004).
public struct ProcessUsage: Equatable, Sendable {
    /// The physical footprint in bytes: the figure Activity Monitor and `top`
    /// show as memory, not the resident size.
    public let footprint: UInt64
    /// The energy used since the process started, in nanojoules. Apple does
    /// not document what it counts. Nil where macOS counts none, as in a
    /// virtual machine.
    public let energyNJ: UInt64?

    public init(footprint: UInt64, energyNJ: UInt64?) {
        self.footprint = footprint
        self.energyNJ = energyNJ
    }

    /// Nil when the call fails: no such process, or another user's.
    public static func of(_ pid: Int32) -> ProcessUsage? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { return nil }
        return ProcessUsage(
            footprint: info.ri_phys_footprint, energyNJ: info.ri_energy_nj > 0 ? info.ri_energy_nj : nil
        )
    }
}
