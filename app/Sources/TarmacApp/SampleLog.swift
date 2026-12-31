import AppKit
import TarmacKit

/// The app's sample log, `tarmac-app.jsonl` (spec 2611.0004): a line at the
/// first restore, one every interval from the start, and a line when an HTML
/// card's pending events go over the limit. Counts and pids are gathered on the main actor;
/// usages are read and lines appended on one serial queue, so no two
/// appends interleave their size check and their write.
@MainActor
final class SampleLog {
    private let file: String
    private let resource: SampleLine.Resource
    private let gather: @MainActor () -> SampleLine.Sample?
    private var timer: Timer?
    private weak var window: NSWindow?
    private var windowTime = WindowTime(isVisible: false, atNs: SampleLog.awakeNs)
    private var occlusion: (any NSObjectProtocol)?
    private var wroteBaseline = false

    private static let writes = DispatchQueue(label: "tarmac.sample-log", qos: .utility)

    init(file: String, resource: SampleLine.Resource, gather: @escaping @MainActor () -> SampleLine.Sample?) {
        self.file = file
        self.resource = resource
        self.gather = gather
    }

    func start(intervalSeconds: TimeInterval, window: NSWindow?) {
        self.window = window
        countWindowTime()
        occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.countWindowTime() }
        }
        let timer = Timer(timeInterval: intervalSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        // A sample need not be on the second: let the system batch its wakeup.
        timer.tolerance = intervalSeconds / 10
        // Common modes, so a tracked menu or a live resize cannot hold a sample back.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = nil
    }

    /// Visible is a window with any part on screen: not hidden, minimized,
    /// fully covered or on another Space.
    private func countWindowTime() {
        windowTime.observe(
            isVisible: window?.occlusionState.contains(.visible) ?? false, atNs: Self.awakeNs
        )
    }

    /// The first line with the daemon's pid and the boards in it: the daemon
    /// has answered and the active board is restored. A later restore, as
    /// after a reconnect, gets no line.
    func restored() {
        guard !wroteBaseline else { return }
        wroteBaseline = true
        sample()
    }

    func pendingOverLimit(path: String, count: Int) {
        let (file, resource, atMs) = (file, resource, Self.nowMs)
        Self.writes.async {
            let line = SampleLine.overLimit(
                path: path, count: count, limit: HTMLCardSession.pendingLimit, resource: resource, atMs: atMs
            )
            SampleLogFile.append(line, to: file)
        }
    }

    private func sample() {
        guard var unread = gather() else { return }
        countWindowTime()
        unread.windowTime = windowTime
        let (file, resource, atMs) = (file, resource, Self.nowMs)
        Self.writes.async { [unread] in
            let sample = unread.reading(appPid: resource.pid, ProcessUsage.of)
            SampleLogFile.append(SampleLine.sample(sample, resource: resource, atMs: atMs), to: file)
        }
    }

    /// A clock that stops while the Mac sleeps.
    private static var awakeNs: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private static var nowMs: Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
