import TarmacKit

/// The open captures of a markdown card (spec 2612.0002), each told what
/// its card says of its reads and renders, and when its web content process
/// ends.
@MainActor
final class CaptureWatch<State> {
    struct Watcher {
        let changed: (State) -> Void
        let pageEnded: () -> Void
    }

    private var watchers: [Int: Watcher] = [:]
    private var last = 0

    func add(_ watcher: Watcher) -> Int {
        last += 1
        watchers[last] = watcher
        return last
    }

    func remove(_ token: Int) {
        watchers[token] = nil
    }

    func changed(_ state: State) {
        for watcher in watchers.values { watcher.changed(state) }
    }

    func pageEnded() {
        for watcher in watchers.values { watcher.pageEnded() }
    }
}
