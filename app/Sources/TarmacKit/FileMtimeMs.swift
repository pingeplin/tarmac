import Foundation

/// A file's mtime in ms since the epoch, by the daemon's rule (`epoch_ms`,
/// `boards.rs`): truncated to the ms, 0 before 1970 or past `UInt64` ms
/// (spec 2612.0002).
public enum FileMtimeMs {
    public static func of(_ time: timespec) -> UInt64 {
        of(seconds: Int(time.tv_sec), nanoseconds: Int(time.tv_nsec))
    }

    public static func of(seconds: Int, nanoseconds: Int) -> UInt64 {
        guard seconds >= 0, nanoseconds >= 0 else { return 0 }
        let (whole, over) = UInt64(seconds).multipliedReportingOverflow(by: 1000)
        let (ms, past) = whole.addingReportingOverflow(UInt64(nanoseconds / 1_000_000))
        return over || past ? 0 : ms
    }

    /// The file's mtime by the rule, or nil when `stat` fails: no file, or
    /// none it may see. Blocks; call it off the main thread.
    public static func ofFile(atPath path: String) -> UInt64? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return of(info.st_mtimespec)
    }
}
