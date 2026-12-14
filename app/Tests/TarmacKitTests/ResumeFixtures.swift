import CoreGraphics
import TarmacKit
import XCTest

extension BoardRestore.Term {
    static func fixture(_ id: String, spawn: SpawnRequest?, resume: String? = nil) -> BoardRestore.Term {
        BoardRestore.Term(termID: id, frame: .zero, z: 0, spawn: spawn, resume: resume)
    }
}
