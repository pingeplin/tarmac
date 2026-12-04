import Foundation
import TarmacKit

/// The app's own output, on stderr.
enum Log {
    static func stderr(_ line: String) {
        LogLine.write(line, to: .standardError)
    }
}
