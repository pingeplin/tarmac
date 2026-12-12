import Foundation

/// A markdown card's reads of its file and the renders of its page (spec
/// 2612.0002, *The relay*): reads answer off the main thread and only the
/// latest is taken; a capture's own read renders only text that differs
/// from the last read, and finds the file gone; each render is of a page.
public struct MarkdownReads: Equatable, Sendable {
    /// What a capture's settle reads of the card.
    public struct Settle: Equatable, Sendable {
        /// The current page load's number, 0 before the first.
        public var page = 0
        /// The current page has loaded.
        public var pageUp = false
        /// The latest read asked for, and the latest whose outcome was taken.
        public var asked = 0
        public var ended = 0
        /// The read whose text the page shows, or is rendering.
        public var shown = 0
        /// The render of `shown` on the current page has ended, its images in.
        public var rendered = false
        /// The latest capture's read that found no file.
        public var gone = 0
    }

    /// What to do with a read that ended.
    public enum Taken: Equatable, Sendable {
        case render(String)
        /// The page shows this text already.
        case same
        /// A later read was asked for.
        case stale
        /// A capture's read found no file: the page keeps what it shows.
        case gone
    }

    public private(set) var settle = Settle()
    private var reads = LoadCount()
    /// A capture asked for the latest read or for one it made stale; and only
    /// captures asked for it and the reads it made stale.
    private var captured = false
    private var captureOnly = false
    private var text: String?

    public init() {}

    public mutating func read(capture: Bool) -> Int {
        // A read still out goes stale: this one answers for it too.
        captureOnly = capture && (captureOnly || settle.ended == settle.asked)
        captured = capture || (captured && settle.ended != settle.asked)
        settle.asked = reads.next()
        return settle.asked
    }

    /// What a read gave, made off the main thread: the text to show, a note
    /// for a file it could not read, and whether the file was not there.
    public struct Outcome: Sendable {
        public let text: String
        let gone: Bool

        public init(_ contents: Result<Data, any Error>, path: String) {
            text = DocSource.markdown(path: path, contents: contents)
            if case .failure(let error) = contents { gone = FileBytes.isGone(error) } else { gone = false }
        }
    }

    public mutating func ended(_ read: Int, _ outcome: Outcome) -> Taken {
        guard reads.isCurrent(read) else { return .stale }
        settle.ended = read
        if captured && outcome.gone { settle.gone = read }
        if captureOnly && outcome.gone { return .gone }
        if captureOnly && outcome.text == text { return .same }
        text = outcome.text
        settle.shown = settle.ended
        settle.rendered = false
        return .render(outcome.text)
    }

    /// The page is asked for again: nothing is rendered on it yet.
    public mutating func pageLoading() {
        settle.page += 1
        settle.pageUp = false
        settle.rendered = false
    }

    /// The page has loaded; the text last read is rendered on it.
    public mutating func pageLoaded() {
        settle.pageUp = true
    }

    /// The render of `read` on page `page` has ended, its images in or failed.
    public mutating func rendered(read: Int, page: Int) {
        guard page == settle.page, read == settle.shown else { return }
        settle.rendered = true
    }
}
