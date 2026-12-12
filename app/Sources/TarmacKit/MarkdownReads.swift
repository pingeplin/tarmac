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
    /// Only a capture asked for the latest read.
    private var captureOnly = false
    private var text: String?

    public init() {}

    public mutating func read(capture: Bool) -> Int {
        captureOnly = capture
        settle.asked = reads.next()
        return settle.asked
    }

    public mutating func ended(_ read: Int, _ contents: Result<Data, any Error>, path: String) -> Taken {
        guard reads.isCurrent(read) else { return .stale }
        settle.ended = read
        if captureOnly, case .failure(let error) = contents, FileBytes.isGone(error) {
            settle.gone = read
            return .gone
        }
        let read = DocSource.markdown(path: path, contents: contents)
        if captureOnly && read == text { return .same }
        text = read
        settle.shown = settle.ended
        settle.rendered = false
        return .render(read)
    }

    /// The page is asked for again: nothing is rendered on it yet.
    public mutating func pageLoading() {
        settle.page += 1
        settle.pageUp = false
        settle.rendered = false
    }

    /// The page has loaded: the text to render on it, if one was read.
    public mutating func pageLoaded() -> String? {
        settle.pageUp = true
        return text
    }

    /// The render of `read` on page `page` has ended, its images in or failed.
    public mutating func rendered(read: Int, page: Int) {
        guard page == settle.page, read == settle.shown else { return }
        settle.rendered = true
    }
}
