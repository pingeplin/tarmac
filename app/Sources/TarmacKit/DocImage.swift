import Foundation

/// Doc-card `<img src>` and `srcset` resolution (specs 2609.0014, 2612.0001).
/// A markdown doc renders into the app's own document, so a doc-relative `src`
/// would resolve against the app origin instead of the doc's directory; a local
/// `src` is therefore resolved to an absolute file path here and re-addressed
/// by the view layer.
///
/// The rules read Unicode scalars, never `Character`s: `\r\n`, or a `/` followed by
/// a combining mark, is a single `Character` and would slip past a character-wise
/// trim or split.
public enum DocImage {
    /// The absolute on-disk path a doc image `src` names, or nil when `src` is not a
    /// local file reference (the caller leaves it unchanged). `docPath` is the
    /// doc's absolute path.
    public static func localPath(src: String, docPath: String) -> String? {
        guard let ref = localRef(trimmingASCIIWhitespace(src)) else { return nil }
        // Strip before decoding, so %23 and %3F survive as a literal # or ? in the name.
        let scalars = ref.path.unicodeScalars
        let cut = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
        let local = String(scalars[..<cut])
        if local.isEmpty { return nil }
        let decoded = local.removingPercentEncoding ?? local
        // The doc's directory is a real path, not URL text: joined literally, never decoded.
        return normalize(ref.isRelative ? directory(of: docPath) + decoded : decoded)
    }

    /// The `src` a doc-card `<img>` carries: a local file goes to the `img` host
    /// of `tarmac-card://`, cache-busted by the doc's change time, and anything
    /// else stays as written.
    public static func src(_ src: String, docPath: String, mtimeMs: UInt64?) -> String {
        guard let path = localPath(src: src, docPath: docPath) else { return src }
        return CardURL.src(path: path, mtimeMs: mtimeMs, host: .img)
    }

    /// A `srcset` with each candidate's URL re-addressed as `src` is, and each
    /// descriptor kept as written (spec 2612.0001). The candidates are split by
    /// the URL and descriptor steps of the HTML standard's srcset parser, so
    /// WebKit reads the same candidates from the result as from the original.
    public static func srcset(_ srcset: String, docPath: String, mtimeMs: UInt64?) -> String {
        candidates(srcset).map { candidate in
            let url = src(candidate.url, docPath: docPath, mtimeMs: mtimeMs)
            return candidate.descriptor.isEmpty ? url : url + " " + candidate.descriptor
        }.joined(separator: ", ")
    }

    /// The answer to the page's `docImages` message: one value per
    /// `[attribute, value]` entry, at the same index as the element it is set on.
    public static func address(_ body: Any, docPath: String, mtimeMs: UInt64?) -> [String] {
        guard let entries = body as? [Any] else { return [] }
        return entries.map { entry in
            guard let pair = entry as? [String], pair.count == 2 else { return "" }
            switch pair[0] {
            case "src": return src(pair[1], docPath: docPath, mtimeMs: mtimeMs)
            case "srcset": return srcset(pair[1], docPath: docPath, mtimeMs: mtimeMs)
            default: return pair[1]
            }
        }
    }

    private struct Candidate {
        var url: String
        var descriptor: String
    }

    private static func candidates(_ srcset: String) -> [Candidate] {
        let scalars = Array(srcset.unicodeScalars)
        var found: [Candidate] = []
        var index = 0
        while true {
            while index < scalars.count, isASCIISpace(scalars[index]) || scalars[index] == "," { index += 1 }
            if index == scalars.count { return found }
            let urlStart = index
            while index < scalars.count, !isASCIISpace(scalars[index]) { index += 1 }
            var urlEnd = index
            if scalars[urlEnd - 1] == "," {
                while scalars[urlEnd - 1] == "," { urlEnd -= 1 }
                found.append(Candidate(url: string(scalars[urlStart..<urlEnd]), descriptor: ""))
                continue
            }
            let descriptorStart = index
            var inParens = false
            while index < scalars.count, inParens || scalars[index] != "," {
                if scalars[index] == "(" { inParens = true } else if scalars[index] == ")" { inParens = false }
                index += 1
            }
            let descriptor = trimmingASCIIWhitespace(string(scalars[descriptorStart..<index]))
            found.append(Candidate(url: string(scalars[urlStart..<urlEnd]), descriptor: descriptor))
            if index < scalars.count { index += 1 }
        }
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var text = String.UnicodeScalarView()
        text.append(contentsOf: scalars)
        return String(text)
    }

    private struct LocalRef {
        var path: String
        var isRelative: Bool
    }

    private static func localRef(_ src: String) -> LocalRef? {
        let scalars = src.unicodeScalars
        let scheme = leadingScheme(scalars)
        if let scheme, scheme.name.lowercased() != "file" { return nil }
        if scalars.starts(with: "//".unicodeScalars) { return nil }
        if let scheme {
            let afterScheme = scalars[scheme.end...]
            guard afterScheme.starts(with: "//".unicodeScalars) else { return nil }
            let authorityAndPath = afterScheme.dropFirst(2)
            let slash = authorityAndPath.firstIndex(of: "/")
            let host = String(authorityAndPath[..<(slash ?? authorityAndPath.endIndex)])
            if !host.isEmpty && host != "localhost" { return nil }
            return LocalRef(path: slash.map { String(authorityAndPath[$0...]) } ?? "", isRelative: false)
        }
        return LocalRef(path: src, isRelative: !scalars.starts(with: "/".unicodeScalars))
    }

    /// `^([A-Za-z][A-Za-z0-9+.-]*):` — the scheme name and the index after its colon.
    private static func leadingScheme(
        _ scalars: String.UnicodeScalarView
    ) -> (name: String, end: String.UnicodeScalarView.Index)? {
        guard let first = scalars.first, isASCIILetter(first) else { return nil }
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar == ":" { return (String(scalars[..<index]), scalars.index(after: index)) }
            guard isASCIILetter(scalar) || ("0"..."9").contains(scalar) || "+.-".unicodeScalars.contains(scalar)
            else { return nil }
            index = scalars.index(after: index)
        }
        return nil
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    /// The HTML/URL-standard set — tab, LF, FF, CR, space. A general trim would also
    /// strip VT and Unicode spaces.
    private static func isASCIISpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\t" || scalar == "\n" || scalar == "\u{0C}" || scalar == "\r" || scalar == " "
    }

    private static func trimmingASCIIWhitespace(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isASCIISpace($0) }),
            let last = scalars.lastIndex(where: { !isASCIISpace($0) })
        else { return "" }
        return String(scalars[first...last])
    }

    /// The doc's directory including its trailing slash.
    private static func directory(of docPath: String) -> String {
        let scalars = docPath.unicodeScalars
        guard let slash = scalars.lastIndex(of: "/") else { return "" }
        return String(scalars[...slash])
    }

    /// Resolves `.` and `..` segments, keeping empty ones (`%2Fx.png` → `/r//x.png`,
    /// which POSIX reads as `/`) and never climbing above the root. Not
    /// `standardizingPath`, which collapses `//`.
    private static func normalize(_ path: String) -> String {
        var segments: [String] = []
        for segment in path.unicodeScalars.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let name = String(segment)
            if name == "." { continue }
            if name == ".." { segments.removeLast(segments.isEmpty ? 0 : 1) } else { segments.append(name) }
        }
        return "/" + segments.joined(separator: "/")
    }
}
