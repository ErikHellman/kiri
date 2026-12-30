import Foundation

// Format Document (⌥⌘J): a text laid out again, without a change to what it
// says. A `TextFormatter` does it for one kind of text, `TextFormatters`
// knows which one a file takes, and `FormatRequest` is one run of it: the
// whole text or the selection, with the rules of the file's folder
// (`FormatRules`). Plain Foundation so it tests on Linux.
//
// Nothing here is about data files alone. A formatter for code is one more
// `TextFormatter`: `format` is async, so it may also run a program.

/// Lays out one kind of text.
public protocol TextFormatter: Sendable {
    /// What a selection has to hold for this formatter.
    var selectionScope: FormatScope { get }

    /// `source.text` laid out again. The same content comes out, or an
    /// error: a text the formatter doesn't understand is never changed.
    func format(_ source: FormatSource, options: FormatOptions) async throws -> String
}

/// What a selection is widened (or narrowed) to before it is formatted.
public enum FormatScope: Sendable {
    /// The selection without the blanks around it: a value, some members.
    case content
    /// Whole lines, for a format where the lines carry the structure.
    case lines
    /// Each block that has a part of the selection, for a format where only
    /// all of the text says what a line is. The formatter gets the whole
    /// text and finds the blocks (`FormatSource.selection`).
    case blocks
}

/// The text a formatter gets.
public struct FormatSource: Sendable {
    public var text: String
    /// "tsconfig.json", also for a file without a name yet ("untitled.json").
    public var fileName: String
    /// Only a part of a file, which need not stand on its own.
    public var isFragment: Bool
    /// The part to format, in UTF-8 bytes, for `FormatScope.blocks`; nil for
    /// all of the text.
    public var selection: Range<Int>?

    public init(text: String, fileName: String, isFragment: Bool = false, selection: Range<Int>? = nil) {
        self.text = text
        self.fileName = fileName
        self.isFragment = isFragment
        self.selection = selection
    }
}

/// How to lay it out.
public struct FormatOptions: Equatable, Sendable {
    /// One level of indentation.
    public var indent: IndentStyle
    /// The columns that a tab takes.
    public var tabWidth: Int?
    /// Columns a line may have before a list in it is broken up.
    public var width = 80
    /// Whether the text ends in a line break; nil leaves it as it is.
    public var finalNewline: Bool?
    /// What the lines of the file are to end in; nil leaves it as it is.
    /// (For the document, which leaves it out if it has it already: a formatter only sees and writes "\n".)
    public var lineEnding: LineEnding?
    /// The folder uses Prettier: its layout, so that `prettier --check`
    /// has nothing to say.
    public var prettier: PrettierStyle?
    /// What to do with the line breaks in the paragraphs of Markdown; nil if
    /// no rule says it.
    public var proseWrap: ProseWrap?
    /// What every line but the first starts with: the indentation of the
    /// line that a selection starts in.
    public var base = ""

    public init(indent: IndentStyle = .spaces(2)) { self.indent = indent }

    /// `out`, which has no line break at its end, with one if the rules or
    /// `source` have it so.
    func ending(_ out: String, like source: FormatSource) -> String {
        guard !source.isFragment, !out.isEmpty else { return out }
        return finalNewline ?? (prettier != nil || source.text.hasSuffix("\n")) ? out + "\n" : out
    }
}

/// The options of Prettier that change data files.
public struct PrettierStyle: Equatable, Sendable {
    public var bracketSpacing = true
    public var singleQuote = false
    /// Any `trailingComma` but "none" (for .jsonc files).
    public var trailingCommas = true

    public init() {}
}

/// The line breaks in the paragraphs of a text (Prettier's `proseWrap`).
public enum ProseWrap: String, Sendable {
    /// Lines of at most `FormatOptions.width` columns.
    case always
    /// One line for each paragraph.
    case never
    /// They stay.
    case preserve
}

/// Why a text stays as it is, in words for the person.
public struct FormatError: Error, Equatable, Sendable {
    public var message: String
    /// Where in the text, in UTF-8 bytes, when it is about one place.
    public var offset: Int?

    public init(_ message: String, at offset: Int? = nil) {
        self.message = message
        self.offset = offset
    }
}

/// Runs `work` on a thread of its own with room for lists in lists: a
/// formatter that follows them one in the other needs more than the 512 KB
/// that a task has on the Mac.
func onLargeStack<T: Sendable>(_ size: Int = 16 << 20, _ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        let thread = Thread { done.resume(with: Result(catching: work)) }
        thread.stackSize = size
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

/// The formatters Kiri has.
public enum TextFormatters {
    /// The languages that can be formatted, by `Language.id`. (Another
    /// language gets a formatter here.)
    private static let all: [String: any TextFormatter] = [
        "json": JSONFormatter(),
        "yaml": YAMLFormatter(),
        "toml": TOMLFormatter(),
        "xml": XMLFormatter(),
        "markdown": MarkdownFormatter(),
    ]

    public static func formatter(for language: Language) -> (any TextFormatter)? { all[language.id] }

    public static func canFormat(_ language: Language) -> Bool { all[language.id] != nil }

    /// The language of a text in a file that has none (pasted into a new
    /// document), as far as its first letter says it.
    public static func language(of text: String) -> Language? {
        switch text.unicodeScalars.first(where: { !$0.properties.isWhitespace && $0 != "\u{FEFF}" }) {
        case "{", "[": .json
        case "<": .xml
        default: nil
        }
    }
}

/// Why a text wasn't formatted, for the notice over it.
public struct FormatProblem: Equatable, Sendable {
    public var message: String
    /// From 1, and the column in UTF-16 units: as Go to Line takes them.
    public var line: Int?
    public var column: Int?

    public init(_ error: FormatError, in text: String) {
        message = error.message
        guard let offset = error.offset else { return }
        let before = text.utf8.prefix(offset)
        let newline = UInt8(ascii: "\n")
        line = 1 + before.reduce(0) { $0 + ($1 == newline ? 1 : 0) }
        let start = before.lastIndex(of: newline).map { text.utf8.index(after: $0) } ?? text.startIndex
        column = 1 + text.utf16.distance(from: start, to: before.endIndex)
    }

    /// "Line 3, column 12: A comma is missing before this. The text stays as it is."
    public var text: String {
        let place = line.flatMap { line in column.map { "Line \(line), column \($0): " } } ?? ""
        return place + message + ". The text stays as it is."
    }
}

/// One run of Format Document or Format Selection.
public struct FormatRequest: Sendable {
    /// Text beyond this many UTF-8 bytes is not formatted.
    public static let largest = 32 << 20

    public var text: String
    public var language: Language
    public var fileName: String
    /// UTF-16 offsets; empty for the whole text.
    public var selection: Range<Int>
    public var options: FormatOptions

    public init(text: String, language: Language, fileName: String, selection: Range<Int> = 0..<0, options: FormatOptions) {
        self.text = text
        self.language = language
        self.fileName = fileName
        self.selection = selection
        self.options = options
    }

    /// It is about all of the text: nothing is selected, or everything.
    public var isWhole: Bool {
        guard !selection.isEmpty else { return true }
        let text = text as NSString
        return Self.widened(selection, to: .content, in: text) == Self.widened(0..<text.length, to: .content, in: text)
    }

    /// What to change in the text; nil when it is laid out so already.
    /// (Not for the main thread.)
    public func run() async throws -> TextEdit? {
        guard let formatter = TextFormatters.formatter(for: language) else {
            throw FormatError("Kiri can't format \(language.name)")
        }
        guard text.utf8.count <= Self.largest else {
            throw FormatError("The text is too large to format (the limit is \(Self.largest >> 20) MB)")
        }
        let whole = text as NSString
        guard !isWhole else {
            let out = try await formatter.format(FormatSource(text: text, fileName: fileName), options: options)
            return Self.edit(from: text, to: out, at: 0)
        }

        let range = Self.widened(selection, to: formatter.selectionScope, in: whole)
        guard !range.isEmpty else { throw FormatError("The selection has no text to format") }
        let part = whole.substring(with: NSRange(range))
        if formatter.selectionScope == .blocks {
            let start = whole.substring(to: range.lowerBound).utf8.count
            let source = FormatSource(text: text, fileName: fileName, selection: start..<(start + part.utf8.count))
            return Self.edit(from: text, to: try await formatter.format(source, options: options), at: 0)
        }
        var options = options
        options.base = Self.indentation(before: range.lowerBound, in: whole)
        do {
            let out = try await formatter.format(FormatSource(text: part, fileName: fileName, isFragment: true), options: options)
            return Self.edit(from: part, to: out, at: range.lowerBound)
        } catch var error as FormatError {
            // Where it is in all of the text.
            if let offset = error.offset {
                error.offset = whole.substring(to: range.lowerBound).utf8.count + offset
            }
            throw error
        }
    }

    /// The selection as `scope` wants it, without the blanks around it.
    static func widened(_ selection: Range<Int>, to scope: FormatScope, in text: NSString) -> Range<Int> {
        func isBlank(_ i: Int) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: i)) }
        var lower = selection.lowerBound, upper = min(selection.upperBound, text.length)
        // Only spaces inside a line: it is about that line.
        if scope != .content, lower < upper, (lower..<upper).allSatisfy({ isBlank($0) && text.character(at: $0) != 0x0A }) {
            let line = text.lineRange(for: NSRange(location: lower, length: upper - lower))
            (lower, upper) = (line.location, NSMaxRange(line))
        }
        while lower < upper, isBlank(lower) { lower += 1 }
        while upper > lower, isBlank(upper - 1) { upper -= 1 }
        guard scope != .content, lower < upper else { return lower..<upper }
        // To the ends of its lines, from the first line's text on.
        while upper < text.length, text.character(at: upper) != 0x0A { upper += 1 }
        while upper > lower, isBlank(upper - 1) { upper -= 1 }
        lower = text.lineRange(for: NSRange(location: lower, length: 0)).location
        while lower < upper, isBlank(lower) { lower += 1 }
        return lower..<upper
    }

    /// The spaces and tabs that the line of `offset` starts with.
    static func indentation(before offset: Int, in text: NSString) -> String {
        let start = text.lineRange(for: NSRange(location: offset, length: 0)).location
        var end = start
        while end < offset, [0x20, 0x09].contains(text.character(at: end)) { end += 1 }
        return text.substring(with: NSRange(start..<end))
    }

    /// The edit that makes `new` of `old`: only the lines from the first to
    /// the last that differ, so that what is around them (the git marks,
    /// the scroll) stays as it is. Nil for the same text.
    static func edit(from old: String, to new: String, at start: Int) -> TextEdit? {
        guard old != new else { return nil }
        let a = Array(old.utf16), b = Array(new.utf16)
        let newline: UInt16 = 0x0A
        let shorter = min(a.count, b.count)
        var head = 0, same = 0
        while same < shorter, a[same] == b[same] {
            same += 1
            if a[same - 1] == newline { head = same }
        }
        var tail = 0
        same = 0
        while same < shorter - head, a[a.count - 1 - same] == b[b.count - 1 - same] {
            same += 1
            if a[a.count - same] == newline { tail = same - 1 }
        }
        return TextEdit((start + head)..<(start + a.count - tail), String(decoding: b[head..<(b.count - tail)], as: UTF16.self))
    }
}

public extension TextEdit {
    /// Where the caret at `offset` of `text` belongs after a formatter's
    /// edit: before the same letter, whatever the blanks around it became.
    ///
    /// - Parameter hasQuotes: a ">" at the start of a line is no letter
    ///   (Markdown): there are as many as there are lines.
    func caret(from offset: Int, in text: NSString, hasQuotes: Bool = false) -> Int {
        guard offset > range.lowerBound else { return offset }
        guard offset < range.upperBound else { return offset + delta }
        func isBlank(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        var isLineStart = true
        func isLetter(_ c: UInt16) -> Bool {
            if c == 0x0A { isLineStart = true }
            guard !isBlank(c), !(hasQuotes && isLineStart && c == 0x3E) else { return false }
            isLineStart = false
            return true
        }
        var letters = 0
        for i in range.lowerBound..<offset where isLetter(text.character(at: i)) { letters += 1 }
        isLineStart = true
        // Right after a letter it stays there; else it goes to the next one.
        let afterLetter = offset > 0 && !isBlank(text.character(at: offset - 1))
        var at = range.lowerBound
        for c in self.text.utf16 {
            let isLetter = isLetter(c)
            if letters == 0, afterLetter || isLetter { break }
            at += 1
            if isLetter { letters -= 1 }
        }
        return at
    }
}

/// Text in the making, with the column that it is at.
struct FormatWriter {
    private(set) var bytes: [UInt8] = []
    private(set) var column: Int
    private let base: [UInt8]
    private let unit: [UInt8]
    private let unitWidth: Int
    private let baseWidth: Int

    init(_ options: FormatOptions, indent: IndentStyle? = nil, reserving count: Int = 0) {
        let indent = indent ?? options.indent
        base = Array(options.base.utf8)
        unit = Array(indent.unit.utf8)
        let tabWidth = options.tabWidth ?? IndentStyle.tabs.width
        unitWidth = indent.spaces ?? tabWidth
        baseWidth = base.reduce(0) { $0 + ($1 == 0x09 ? tabWidth : 1) }
        column = baseWidth
        bytes.reserveCapacity(count + count / 4)
    }

    mutating func write(_ text: StaticString) {
        text.withUTF8Buffer { bytes.append(contentsOf: $0) }
        column += text.utf8CodeUnitCount
    }

    mutating func write(_ text: String) {
        bytes.append(contentsOf: text.utf8)
        column += text.count
    }

    /// Bytes on one line, `width` columns wide.
    mutating func write(_ part: ArraySlice<UInt8>, width: Int) {
        bytes.append(contentsOf: part)
        column += width
    }

    /// Bytes over several lines, as they are.
    mutating func write(raw part: ArraySlice<UInt8>) {
        bytes.append(contentsOf: part)
        if let last = part.lastIndex(of: 0x0A) {
            column = part[(last + 1)...].columns
        } else {
            column += part.columns
        }
    }

    /// The next line, `level` levels and `extra` spaces in.
    mutating func newline(_ level: Int, extra: Int = 0) {
        bytes.append(0x0A)
        bytes.append(contentsOf: base)
        for _ in 0..<level { bytes.append(contentsOf: unit) }
        bytes.append(contentsOf: repeatElement(0x20, count: extra))
        column = baseWidth + level * unitWidth + extra
    }

    /// An empty line, before `newline`.
    mutating func blankLine() { bytes.append(0x0A) }

    var text: String { String(decoding: bytes, as: UTF8.self) }
}

extension ArraySlice<UInt8> {
    /// How many columns the text takes: its characters.
    var columns: Int {
        allSatisfy { $0 < 0x80 } ? count : String(decoding: self, as: UTF8.self).count
    }

    /// For the text of a comment: `prettier-ignore` keeps the layout of what
    /// is behind it, which Kiri can't, so it leaves the file alone.
    func refuseIgnore() throws {
        guard count >= 15, contains(0x2D), String(decoding: self, as: UTF8.self).contains("prettier-ignore") else { return }
        throw FormatError("This file has a prettier-ignore comment, which Kiri doesn't support", at: startIndex)
    }
}
