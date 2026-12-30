import Foundation
import KiriKit

/// A link to a note by its name, as knowledge bases write it: `[[Note]]`,
/// `[[Folder/Note|label]]`, `[[Note#Heading]]`, or `[[#Heading]]` in the
/// same file.
///
/// The preview shows it as a link without a look at the disk: which file it
/// means is found out only on a click (`find`).
public struct WikiLink: Equatable, Sendable {
    /// The note's name, maybe with folders before it or an extension; empty
    /// for a heading of the same file.
    public let note: String
    public let heading: String?
    /// What the link shows.
    public let label: String

    /// What stands between `[[` and `]]`. Nil when that is no link: it is
    /// empty or starts with a space (a test in a shell script, `[[ -f x ]]`).
    public init?(_ inner: String) {
        let halves = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard let target = halves.first, target.first?.isWhitespace == false,
              !target.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        let parts = target.split(separator: "#", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        note = parts.first ?? ""
        // (Of `#Chapter#Part` the last one says where; `#^id` is a block's
        // name, which the preview doesn't have.)
        heading = parts.dropFirst().last { !$0.isEmpty }.flatMap { $0.hasPrefix("^") ? nil : $0 }
        guard !note.isEmpty || heading != nil else { return nil }
        let given = halves.count > 1 ? halves[1].trimmingCharacters(in: .whitespaces) : ""
        label = given.isEmpty ? [note, heading ?? ""].filter { !$0.isEmpty }.joined(separator: " > ") : given
    }

    // MARK: As an address

    /// The host of the address: `kiri-preview://note/?Folder%2FNote#Heading`.
    private static let host = "note"
    /// (All else is escaped. The name is the query, not the path: WebKit
    /// takes the ".." out of a path.)
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")

    /// What the link in the page points to: the heading itself when it is
    /// in the same file, else an address that only the preview knows.
    public var address: String {
        if note.isEmpty { return "#" + MarkdownHTML.slug(heading ?? "") }
        let escaped = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: Self.plain) ?? "" }
        return "\(MarkdownPage.scheme)://\(Self.host)/?\(escaped(note))" + (heading.map { "#" + escaped($0) } ?? "")
    }

    /// The link that a clicked address stands for.
    public init?(url: URL) {
        guard url.scheme == MarkdownPage.scheme, url.host == Self.host,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let note = parts.query, !note.isEmpty, !note.contains("|") else { return nil }
        self.init(note + (parts.fragment.map { "#" + $0 } ?? ""))
    }

    // MARK: In a text

    /// Whether `source`, a whole file, has a `[[`. Nearly no file does, and
    /// then nobody has to look for links in each of its texts.
    static func mayBe(in source: String) -> Bool {
        let bracket = UInt8(ascii: "[")
        var source = source
        return source.withUTF8 { units in
            guard let start = units.baseAddress else { return false }
            var i = 0
            // (`memchr` is many times faster than a loop.)
            while i < units.count - 1, let found = memchr(start + i, Int32(bracket), units.count - 1 - i) {
                i = UnsafeRawPointer(found) - UnsafeRawPointer(start) + 1
                if units[i] == bracket { return true }
            }
            return false
        }
    }

    enum Piece: Equatable {
        case text(String)
        case link(WikiLink)
    }

    /// `text` with its links apart; nil when it has none, which is nearly
    /// always. `![[…]]` puts a file into the page, which the preview doesn't
    /// do: it stays as it is written.
    static func pieces(of text: String, isLink: (String) -> Bool = { _ in true }) -> [Piece]? {
        var pieces: [Piece] = []
        let units = text.utf8
        var from = units.startIndex
        for inner in inners(of: units) {
            let open = units.index(inner.lowerBound, offsetBy: -2)
            let written = String(text[inner])
            // (Asked for each, also for what is no link: `isLink` counts them.)
            guard isLink(written), let link = WikiLink(written) else { continue }
            if open > units.startIndex, units[units.index(before: open)] == UInt8(ascii: "!") { continue }
            if from < open { pieces.append(.text(String(text[from..<open]))) }
            pieces.append(.link(link))
            from = units.index(inner.upperBound, offsetBy: 2)
        }
        guard !pieces.isEmpty else { return nil }
        if from < units.endIndex { pieces.append(.text(String(text[from...]))) }
        return pieces
    }

    /// What stands between each `[[` and `]]`, with no other bracket in it.
    /// It goes over the text once.
    private static func inners<Units: BidirectionalCollection<UInt8>>(of units: Units) -> [Range<Units.Index>] {
        var found: [Range<Units.Index>] = []
        /// The start of what follows a `[[`, while no `]` has come.
        var start: Units.Index?
        /// The first of the two closing brackets.
        var close: Units.Index?
        var before: UInt8 = 0
        var i = units.startIndex
        while i < units.endIndex {
            let unit = units[i]
            let next = units.index(after: i)
            switch unit {
            case UInt8(ascii: "["):
                start = before == unit ? next : nil
                close = nil
            case UInt8(ascii: "]"):
                if let from = start, let end = close {
                    found.append(from..<end)
                    start = nil
                    close = nil
                } else if start != nil {
                    close = i
                }
            default:
                // (A single `]`.)
                if close != nil { start = nil; close = nil }
            }
            before = unit
            i = next
        }
        return found
    }

    /// What `line` of a file has between `[[` and `]]`, outside its code:
    /// for each such text, in the order of the line, whether it is without
    /// backslashes. An author who wants the brackets to show writes
    /// `\[[Note]]`, which the text that comes from cmark doesn't tell from a
    /// link any more.
    static func written(in line: Substring) -> [String: [Bool]] {
        let units = Array(line.utf8)
        // The line as cmark's text has it (`\|` in a table is a bar), its
        // code left empty, and which of it had a backslash.
        var kept: [UInt8] = [], escaped: [Bool] = []
        func keep(_ unit: UInt8, escaped isEscaped: Bool = false) {
            kept.append(unit)
            escaped.append(isEscaped)
        }
        var unclosed: Set<Int> = []
        var i = 0
        while i < units.count {
            if units[i] == UInt8(ascii: "\\"), i + 1 < units.count, isPunctuation(units[i + 1]) {
                keep(units[i + 1], escaped: true)
                i += 2
            } else if units[i] == UInt8(ascii: "`") {
                let ticks = units[i...].prefix { $0 == UInt8(ascii: "`") }.count
                if !unclosed.contains(ticks), let end = endOfCode(in: units, from: i + ticks, ticks: ticks) {
                    keep(0)
                    i = end
                } else {
                    unclosed.insert(ticks)
                    for _ in 0..<ticks { keep(UInt8(ascii: "`")) }
                    i += ticks
                }
            } else {
                keep(units[i])
                i += 1
            }
        }
        var found: [String: [Bool]] = [:]
        for inner in inners(of: kept) {
            let brackets = [inner.lowerBound - 2, inner.lowerBound - 1, inner.upperBound, inner.upperBound + 1]
            found[String(decoding: kept[inner], as: UTF8.self), default: []].append(!brackets.contains { escaped[$0] })
        }
        return found
    }

    /// The characters that a backslash can stand before.
    private static func isPunctuation(_ unit: UInt8) -> Bool {
        switch unit {
        case 33...47, 58...64, 91...96, 123...126: true
        default: false
        }
    }

    /// Where the code ends that starts with `ticks` backticks before `start`:
    /// after the next run of as many.
    private static func endOfCode(in units: [UInt8], from start: Int, ticks: Int) -> Int? {
        var run = 0
        for i in start..<units.count {
            if units[i] == UInt8(ascii: "`") {
                run += 1
            } else {
                if run == ticks { return i }
                run = 0
            }
        }
        return run == ticks ? units.count : nil
    }

    // MARK: The file

    /// The names that the note's file can have, the likeliest first: a
    /// Markdown file, or the file of just that name (`[[plan.pdf]]`).
    public var fileNames: [String] {
        let name = note.hasPrefix("/") ? String(note.drop { $0 == "/" }) : note
        let asWritten = [name]
        // (The extensions are a set, whose order is another one in each launch.)
        let markdown = ["md"] + Language.markdown.extensions.subtracting(["md"]).sorted()
        let isMarkdown = markdown.contains { name.lowercased().hasSuffix("." + $0) }
        return isMarkdown ? asWritten : markdown.map { name + "." + $0 } + asWritten
    }

    /// The name has a "..", so it can lead out of a folder.
    public var goesUp: Bool { note.split(separator: "/").contains("..") }

    /// The one of `paths` (from the top of a folder, nearest the top first,
    /// as `FolderIndex` has them) that the link means, whatever the case:
    /// the file at that place from the folder of the file with the link
    /// (`folder`, "" at the top, nil when it is elsewhere), else from the
    /// top, else the first one with that name in any folder.
    public func find(in paths: [String], from folder: String?) -> String? {
        let folders = (folder ?? "").split(separator: "/").map(String.init)
        // Where each name would be, best first.
        var places: [String] = []
        if folder != nil, !note.hasPrefix("/") { places += fileNames.compactMap { Self.path(of: $0, from: folders) } }
        places += fileNames.compactMap { Self.path(of: $0, from: []) }
        let ranks = Dictionary(zip(places.map { $0.lowercased() }, places.indices), uniquingKeysWith: min)
        let endings = goesUp ? [] : fileNames.map { "/" + $0.lowercased() }
        var best: (rank: Int, path: String)?
        for path in paths {
            let lower = path.lowercased()
            var rank = ranks[lower]
            if rank == nil, let ending = endings.firstIndex(where: lower.hasSuffix) { rank = places.count + ending }
            if let rank, best.map({ rank < $0.rank }) ?? true { best = (rank, path) }
            if best?.rank == 0 { break }
        }
        return best?.path
    }

    /// `name`, which can start with "./" and "../", in the folder `folders`;
    /// nil when it is not under the top.
    private static func path(of name: String, from folders: [String]) -> String? {
        var parts = folders
        for part in name.split(separator: "/") where part != "." {
            if part != ".." {
                parts.append(String(part))
            } else if parts.popLast() == nil {
                return nil
            }
        }
        return parts.joined(separator: "/")
    }
}
