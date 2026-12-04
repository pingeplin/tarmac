import Foundation

/// The app's own output: one `tarmac: `-prefixed line.
public enum LogLine {
    /// Drops the line, never raises, when the reader has gone (EPIPE, #327):
    /// `write(_:)` would raise an Objective-C exception there.
    public static func write(_ line: String, to handle: FileHandle) {
        try? handle.write(contentsOf: Data("tarmac: \(line)\n".utf8))
    }
}
