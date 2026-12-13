import Foundation
import TarmacKit

/// A file's mtime by `FileMtimeMs.ofFile`, found off the main thread, since a
/// file can be on a slow volume, and handed back on it.
enum FileStat {
    private static let queue = DispatchQueue(
        label: "tarmac.file-stat", qos: .userInitiated, attributes: .concurrent)

    static func mtimeMs(ofFile path: String, then done: @escaping @MainActor @Sendable (UInt64?) -> Void) {
        queue.async {
            let mtimeMs = FileMtimeMs.ofFile(atPath: path)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(mtimeMs) } }
        }
    }
}
