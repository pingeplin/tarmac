import TarmacKit
import XCTest

/// The lines of the app's sample log, `tarmac-app.jsonl` (spec 2611.0004).
final class SampleLineTests: XCTestCase {
    private typealias Sample = SampleLine.Sample
    private typealias WebContent = SampleLine.WebContent
    private typealias Pending = SampleLine.Pending

    /// 2026-11-12T10:15:00.000Z.
    private let atMs: Int64 = 1_794_478_500_000
    private let resource = SampleLine.Resource(pid: 9156, version: "0.20.1")

    /// Visible for 240 s, then hidden for 60 s.
    private var windowTime: WindowTime {
        var time = WindowTime(isVisible: true, atNs: 0)
        time.observe(isVisible: false, atNs: 240_000_000_000)
        time.observe(isVisible: false, atNs: 300_000_000_000)
        return time
    }

    private func usage(_ footprint: UInt64, energyNJ: UInt64? = nil) -> ProcessUsage {
        ProcessUsage(footprint: footprint, energyNJ: energyNJ)
    }

    /// The spec's example sample.
    private var full: Sample {
        Sample(
            app: ProcessUsage(footprint: 149_063_264, energyNJ: 4_786_000_123_456),
            daemonPid: 9160,
            daemon: ProcessUsage(footprint: 6_504_928, energyNJ: 554_000_000_000),
            windowTime: windowTime,
            boardsCount: 2,
            boardsLoaded: 1,
            cardsHTML: 3,
            cardsMarkdown: 2,
            cardsTerminal: 1,
            pending: [Pending(path: "/a/dash.html", largest: 6, timesOver: 0)],
            webContent: [
                WebContent(pid: 9201, path: "/a/dash.html", usage: usage(120_390_544, energyNJ: 50_000)),
                WebContent(pid: 9202, path: "/a/b.md", usage: usage(100_000_000, energyNJ: 40_000)),
                WebContent(pid: 9203, path: "/a/c.md", usage: usage(90_000_000, energyNJ: 30_000)),
                WebContent(pid: 9204, path: "/a/d.html", usage: usage(52_486_256, energyNJ: 20_000)),
                WebContent(pid: 9205, path: "/a/e.html", usage: usage(50_000_000, energyNJ: 10_000)),
            ]
        )
    }

    private func object(_ line: String) throws -> [String: Any] {
        let parsed = try JSONSerialization.jsonObject(with: Data(line.utf8))
        return try XCTUnwrap(parsed as? [String: Any])
    }

    private func attrs(_ line: String) throws -> [String: Any] {
        try XCTUnwrap(object(line)["attrs"] as? [String: Any])
    }

    private func attrs(of sample: Sample) throws -> [String: Any] {
        try attrs(SampleLine.sample(sample, resource: resource, atMs: atMs))
    }

    /// "Full sample gives the exact sorted line".
    func testASampleWithEveryValueIsExactlyTheExpectedText() throws {
        let line = SampleLine.sample(full, resource: resource, atMs: atMs)
        XCTAssertEqual(
            line,
            #"{"attrs":{"tarmac.app.energy_nj":4786000123456,"tarmac.app.memory.footprint":149063264,"tarmac.boards.count":2,"tarmac.boards.loaded":1,"tarmac.card.pending_events.max":6,"tarmac.card.pending_events.over_limit.times":0,"tarmac.card.pending_events.path":"/a/dash.html","tarmac.cards.html":3,"tarmac.cards.markdown":2,"tarmac.cards.terminal":1,"tarmac.daemon.energy_nj":554000000000,"tarmac.daemon.memory.footprint":6504928,"tarmac.daemon.pid":9160,"tarmac.webcontent.energy_nj":{"9201":50000,"9202":40000,"9203":30000,"9204":20000,"9205":10000},"tarmac.webcontent.largest.memory.footprint":120390544,"tarmac.webcontent.largest.path":"/a/dash.html","tarmac.webcontent.memory.footprint":412876800,"tarmac.webcontent.processes.count":5,"tarmac.window.hidden_ms":60000,"tarmac.window.visible_ms":240000},"event":"tarmac.sample","resource":{"process.pid":9156,"service.name":"tarmac-app","service.version":"0.20.1"},"severity":"INFO","ts":"2026-11-12T10:15:00.000Z"}"#
        )
        XCTAssertNoThrow(try object(line))
    }

    /// "Missing daemon data omits daemon keys".
    func testNoDaemonPidOrNoDaemonUsageLeavesOutTheDaemonKeys() throws {
        var noPid = full
        noPid.daemonPid = nil
        var unread = full
        unread.daemon = nil
        for sample in [noPid, unread] {
            let attrs = try attrs(of: sample)
            XCTAssertNil(attrs["tarmac.daemon.pid"])
            XCTAssertNil(attrs["tarmac.daemon.memory.footprint"])
            XCTAssertNil(attrs["tarmac.daemon.energy_nj"])
            XCTAssertNotNil(attrs["tarmac.app.memory.footprint"])
        }
    }

    func testTheAppsUsageIsLeftOutWhenItCannotBeRead() throws {
        var sample = full
        sample.app = nil
        let attrs = try attrs(of: sample)
        XCTAssertNil(attrs["tarmac.app.memory.footprint"])
        XCTAssertNil(attrs["tarmac.app.energy_nj"])
        XCTAssertNotNil(attrs["tarmac.daemon.pid"])
    }

    /// "Energy that is not counted is left out".
    func testEnergyThatIsNotCountedIsLeftOutAndTheFootprintsStay() throws {
        var sample = full
        sample.app = usage(1)
        sample.daemon = usage(2)
        sample.webContent = [WebContent(pid: 1, path: "/a/one.html", usage: usage(3))]
        let attrs = try attrs(of: sample)
        for process in ["app", "daemon", "webcontent"] {
            XCTAssertNil(attrs["tarmac.\(process).energy_nj"], process)
            XCTAssertNotNil(attrs["tarmac.\(process).memory.footprint"], process)
        }
    }

    func testTheWindowsTimeIsLeftOutWhenItIsNotKnown() throws {
        var sample = full
        sample.windowTime = nil
        let attrs = try attrs(of: sample)
        XCTAssertNil(attrs["tarmac.window.visible_ms"])
        XCTAssertNil(attrs["tarmac.window.hidden_ms"])
    }

    private let webKeys = [
        "tarmac.webcontent.processes.count", "tarmac.webcontent.memory.footprint",
        "tarmac.webcontent.largest.memory.footprint", "tarmac.webcontent.largest.path",
        "tarmac.webcontent.energy_nj",
    ]

    /// "No web content omits its keys".
    /// No view known, or none whose process could be read.
    func testNoWebContentProcessLeavesOutTheWebContentKeys() throws {
        var none = full
        none.webContent = []
        var unreadable = full
        unreadable.webContent = [WebContent(pid: 9201, path: "/a/dash.html", usage: nil)]
        for sample in [none, unreadable] {
            let attrs = try attrs(of: sample)
            for key in webKeys { XCTAssertNil(attrs[key], key) }
            XCTAssertNotNil(attrs["tarmac.cards.html"])
        }
    }

    /// "Web content counts each pid once".
    /// Two cards in one process: the process counts once, and its first card
    /// names it. The largest is neither the last entry nor the last process.
    func testWebContentCountsDistinctPidsOnceAndNamesTheLargest() throws {
        var sample = full
        sample.webContent = [
            WebContent(pid: 2, path: "/a/thirty.html", usage: usage(30)),
            WebContent(pid: 1, path: "/a/ten.html", usage: usage(10)),
            WebContent(pid: 2, path: "/a/twenty.md", usage: usage(20)),
        ]
        let attrs = try attrs(of: sample)
        XCTAssertEqual(attrs["tarmac.webcontent.processes.count"] as? Int, 2)
        XCTAssertEqual(attrs["tarmac.webcontent.memory.footprint"] as? Int, 40)
        XCTAssertEqual(attrs["tarmac.webcontent.largest.memory.footprint"] as? Int, 30)
        XCTAssertEqual(attrs["tarmac.webcontent.largest.path"] as? String, "/a/thirty.html")
    }

    /// "Web content energy is given by pid".
    /// A sum would fall when a process ends, and hide what the others used.
    func testWebContentEnergyIsGivenForEachPidAndNotSummed() throws {
        var sample = full
        sample.webContent = [
            WebContent(pid: 2, path: "/a/two.html", usage: usage(1, energyNJ: 300)),
            WebContent(pid: 1, path: "/a/one.html", usage: usage(1, energyNJ: 100)),
            WebContent(pid: 2, path: "/a/two.md", usage: usage(1, energyNJ: 300)),
            WebContent(pid: 3, path: "/a/gone.md", usage: nil),
        ]
        let energy = try XCTUnwrap(attrs(of: sample)["tarmac.webcontent.energy_nj"] as? [String: Int])
        XCTAssertEqual(energy, ["1": 100, "2": 300])
    }

    /// An entry whose process could not be read is left out of the count, the
    /// sum and the largest.
    func testAnUnreadableEntryIsNotCounted() throws {
        var sample = full
        sample.webContent = [
            WebContent(pid: 1, path: "/a/gone.html", usage: nil),
            WebContent(pid: 2, path: "/a/b.md", usage: usage(5)),
        ]
        let attrs = try attrs(of: sample)
        XCTAssertEqual(attrs["tarmac.webcontent.processes.count"] as? Int, 1)
        XCTAssertEqual(attrs["tarmac.webcontent.memory.footprint"] as? Int, 5)
        XCTAssertEqual(attrs["tarmac.webcontent.largest.path"] as? String, "/a/b.md")
    }

    /// "Over-limit count sums the pending entries".
    func testTheTimesOverTheLimitAreSummedOverTheCardsAnd0IsWritten() throws {
        for pending in [[], [Pending(path: "/a/dash.html", largest: 6, timesOver: 0)]] {
            var sample = full
            sample.pending = pending
            XCTAssertEqual(try attrs(of: sample)["tarmac.card.pending_events.over_limit.times"] as? Int, 0)
        }
        var sample = full
        sample.pending = [
            Pending(path: "/a/two.html", largest: 1_001, timesOver: 2),
            Pending(path: "/a/dash.html", largest: 1_500, timesOver: 3),
        ]
        XCTAssertEqual(try attrs(of: sample)["tarmac.card.pending_events.over_limit.times"] as? Int, 5)
    }

    /// "Pending max path appears only above zero".
    func testAPendingMaxOf0HasNoPathAndAMaxOf6NamesItsCard() throws {
        for pending in [[], [Pending(path: "/a/dash.html", largest: 0, timesOver: 0)]] {
            var sample = full
            sample.pending = pending
            let attrs = try attrs(of: sample)
            XCTAssertEqual(attrs["tarmac.card.pending_events.max"] as? Int, 0)
            XCTAssertNil(attrs["tarmac.card.pending_events.path"])
        }
        var sample = full
        sample.pending = [
            Pending(path: "/a/two.html", largest: 2, timesOver: 0),
            Pending(path: "/a/dash.html", largest: 6, timesOver: 0),
            Pending(path: "/a/five.html", largest: 5, timesOver: 0),
        ]
        let attrs = try attrs(of: sample)
        XCTAssertEqual(attrs["tarmac.card.pending_events.max"] as? Int, 6)
        XCTAssertEqual(attrs["tarmac.card.pending_events.path"] as? String, "/a/dash.html")
    }

    /// "Resource without version omits it".
    func testNoAppVersionLeavesOutServiceVersion() throws {
        let line = SampleLine.sample(full, resource: SampleLine.Resource(pid: 42, version: nil), atMs: atMs)
        let resource = try XCTUnwrap(object(line)["resource"] as? [String: Any])
        XCTAssertNil(resource["service.version"])
        XCTAssertEqual(resource["service.name"] as? String, "tarmac-app")
        XCTAssertEqual(resource["process.pid"] as? Int, 42)
    }

    /// "Timestamp is UTC with milliseconds".
    /// 07:05:09.007 in Taipei is 23:05:09.007 of the day before in UTC. The
    /// process runs in Taipei for the test, so a line in local time cannot
    /// pass on a machine whose zone is UTC.
    func testTheTimeIsUTCWithThreeDecimalsAndZ() throws {
        let saved = getenv("TZ").map { String(cString: $0) }
        setenv("TZ", "Asia/Taipei", 1)
        tzset()
        defer {
            if let saved { setenv("TZ", saved, 1) } else { unsetenv("TZ") }
            tzset()
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        let date = try XCTUnwrap(
            calendar.date(
                from: DateComponents(
                    year: 2026, month: 11, day: 12, hour: 7, minute: 5, second: 9, nanosecond: 7_000_000
                )))
        let ms = Int64((date.timeIntervalSince1970 * 1_000).rounded())
        let line = SampleLine.sample(full, resource: resource, atMs: ms)
        XCTAssertEqual(try object(line)["ts"] as? String, "2026-11-11T23:05:09.007Z")
    }

    /// "Special characters in a path survive".
    func testAPathWithAQuoteABackslashAndANonASCIILetterComesBackTheSame() throws {
        let path = #"/a/"q"\b/é.html"#
        var sample = full
        sample.pending = [Pending(path: path, largest: 1, timesOver: 0)]
        sample.webContent = [WebContent(pid: 1, path: path, usage: usage(1))]
        let attrs = try attrs(of: sample)
        XCTAssertEqual(attrs["tarmac.card.pending_events.path"] as? String, path)
        XCTAssertEqual(attrs["tarmac.webcontent.largest.path"] as? String, path)
    }

    /// "Over-limit warning line has exact text".
    func testTheOverLimitLineIsExactlyTheExpectedText() throws {
        let line = SampleLine.overLimit(path: "/a/dash.html", count: 1001, limit: 1000, resource: resource, atMs: atMs)
        XCTAssertEqual(
            line,
            #"{"attrs":{"tarmac.card.pending_events.held":1001,"tarmac.card.pending_events.limit":1000,"tarmac.card.pending_events.path":"/a/dash.html"},"event":"tarmac.card.pending_events.over_limit","resource":{"process.pid":9156,"service.name":"tarmac-app","service.version":"0.20.1"},"severity":"WARN","ts":"2026-11-12T10:15:00.000Z"}"#
        )
        XCTAssertNoThrow(try object(line))
    }

    func testReadingFillsTheAppTheDaemonAndEachWebContentUsage() {
        var unread = full
        unread.app = nil
        unread.daemon = nil
        unread.webContent = [
            WebContent(pid: 9201, path: "/a/dash.html", usage: nil),
            WebContent(pid: 9202, path: "/a/gone.md", usage: nil),
        ]
        let usages: [Int32: ProcessUsage?] = [9156: full.app, 9160: full.daemon, 9201: usage(120_390_544)]

        let read = unread.reading(appPid: 9156) { usages[$0] ?? nil }

        var expected = full
        expected.webContent = [
            WebContent(pid: 9201, path: "/a/dash.html", usage: usage(120_390_544)),
            WebContent(pid: 9202, path: "/a/gone.md", usage: nil),
        ]
        XCTAssertEqual(read, expected)
    }

    func testReadingWithNoDaemonPidAsksForNoDaemonUsage() {
        var unread = full
        unread.daemonPid = nil
        unread.daemon = nil
        unread.webContent = []
        var asked: [Int32] = []

        let read = unread.reading(appPid: 9156) {
            asked.append($0)
            return usage(1)
        }

        XCTAssertEqual(asked, [9156])
        XCTAssertNil(read.daemon)
    }
}
