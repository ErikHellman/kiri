import Foundation

/// Formats JSON, JSON with comments and JSON5 (`TextFormatter`).
///
/// Every key, string, number and comment comes out letter for letter, in its
/// order. Only the blanks between them change, and a comma after the last
/// item.
///
/// The layout is Prettier's: a list stays on one line if it fits. Without a
/// Prettier configuration an object always has one member per line, so that
/// JSON on one line opens up.
public struct JSONFormatter: TextFormatter {
    public init() {}

    public var selectionScope: FormatScope { .content }

    public func format(_ source: FormatSource, options: FormatOptions) async throws -> String {
        try await onLargeStack { try formatted(source, options: options) }
    }

    func formatted(_ source: FormatSource, options: FormatOptions) throws -> String {
        let dialect = JSONDialect(fileName: source.fileName)
        guard dialect != .lines else {
            throw FormatError("In a JSON Lines file each line is one value, so Kiri leaves the lines as they are")
        }
        let parser = JSONParser(source.text, dialect: dialect)
        let (items, end) = try source.isFragment ? parser.parseFragment() : parser.parseDocument()
        var printer = JSONPrinter(source: parser.source, dialect: dialect, options: options)
        printer.print(root: items, end: end, isFragment: source.isFragment)
        return options.ending(printer.writer.text, like: source)
    }
}

/// What a file allows besides plain JSON.
enum JSONDialect: Equatable {
    /// Comments are allowed too: many .json files have them.
    case json
    /// What npm and others write themselves, with every list opened up.
    case package
    /// Comments, and commas after the last item, by the file's name.
    case comments
    /// Names without quotes, single quotes, more numbers.
    case json5
    /// A value per line.
    case lines

    init(fileName: String) {
        let name = fileName.lowercased()
        func ends(in extensions: String...) -> Bool { extensions.contains { name.hasSuffix($0) } }
        if ["package.json", "package-lock.json", "composer.json"].contains(name) {
            self = .package
        } else if ends(in: ".jsonc", ".code-workspace", ".code-snippets") {
            self = .comments
        } else if ends(in: ".json5") {
            self = .json5
        } else if ends(in: ".jsonl", ".ndjson") {
            self = .lines
        } else {
            self = .json
        }
    }
}

// MARK: - The parts of a text

struct JSONComment {
    var range: Range<Int>
    /// `//`: nothing can follow it on its line.
    var isLine: Bool
    /// There is an empty line before it.
    var blankBefore: Bool
}

/// A value, with a key in an object, and the comments around it.
struct JSONItem {
    var before: [JSONComment] = []
    /// There is an empty line before it (before its first comment).
    var blankBefore = false
    var key: Range<Int>?
    var value: JSONValue
    /// After it, on its line.
    var after: [JSONComment] = []

    /// Its columns on one line; nil when it can't be on one.
    var flatWidth: Int?
}

struct JSONValue {
    enum Kind: Equatable { case string, number, word, array, object }
    var kind: Kind
    /// Of the token, or from bracket to bracket.
    var range: Range<Int>
    var items: [JSONItem] = []
    /// After the last item, before the closing bracket.
    var end: [JSONComment] = []
    /// There was a comma after the last item.
    var hasLastComma = false
    /// An object whose first member was on a line of its own.
    var opensOnNextLine = false
}

// MARK: - Reading

/// Reads JSON into `JSONItem`s, or says in words what is wrong with it.
final class JSONParser {
    let source: [UInt8]
    private let dialect: JSONDialect
    private var at = 0
    private var depth = 0
    /// A blank line, and any line break, since the last token or comment.
    private var sawBlankLine = false
    private var sawNewline = false

    /// Lists in lists beyond this are refused: reading them recurses.
    static let deepest = 200

    init(_ text: String, dialect: JSONDialect) {
        source = Array(text.utf8)
        self.dialect = dialect
        if source.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    /// The one value of a file; no items for a file of blanks and comments.
    func parseDocument() throws -> (items: [JSONItem], end: [JSONComment]) {
        let before = try comments()
        guard at < source.count else { return ([], before) }
        var item = JSONItem(before: before, value: try value())
        item.after = try commentsOnLine()
        let end = try comments()
        guard at >= source.count else {
            throw FormatError(source[at] == 0x2C ? "There is a comma after the end of the JSON" : "There is more text after the end of the JSON", at: at)
        }
        return ([item], end)
    }

    /// Values or members with commas between them, as a selection has them.
    func parseFragment() throws -> (items: [JSONItem], end: [JSONComment]) {
        let (items, end, _, _) = try list(until: nil, object: nil)
        return (items, end)
    }

    // MARK: Blanks and comments

    /// Goes over blanks.
    private func skipBlanks() throws {
        sawNewline = false
        sawBlankLine = false
        while at < source.count {
            switch source[at] {
            case 0x20, 0x09, 0x0D: at += 1
            case 0x0A:
                if sawNewline { sawBlankLine = true }
                sawNewline = true
                at += 1
            case 0xEF where source[at...].starts(with: [0xEF, 0xBB, 0xBF]), 0xC2 where source[at...].starts(with: [0xC2, 0xA0]):
                // A byte order mark or a no-break space, which come along
                // when JSON is copied from a page.
                guard dialect == .json5 else {
                    throw FormatError("There is an invisible character that JSON doesn't allow here", at: at)
                }
                at += source[at] == 0xEF ? 3 : 2
            default: return
            }
        }
    }

    /// One comment, if there is one here.
    private func comment(blankBefore: Bool) throws -> JSONComment? {
        guard at + 1 < source.count, source[at] == 0x2F else { return nil }
        let start = at
        if source[at + 1] == 0x2F {
            while at < source.count, source[at] != 0x0A { at += 1 }
            var end = at
            while end > start, source[end - 1] == 0x20 || source[end - 1] == 0x09 || source[end - 1] == 0x0D { end -= 1 }
            try source[start..<end].refuseIgnore()
            return JSONComment(range: start..<end, isLine: true, blankBefore: blankBefore)
        }
        guard source[at + 1] == 0x2A else { return nil }
        at += 2
        while at + 1 < source.count {
            if source[at] == 0x2A, source[at + 1] == 0x2F {
                at += 2
                try source[start..<at].refuseIgnore()
                return JSONComment(range: start..<at, isLine: false, blankBefore: blankBefore)
            }
            at += 1
        }
        throw FormatError("This comment has no end", at: start)
    }

    /// All comments from here on. `sawBlankLine` then tells of the blanks
    /// after the last one.
    private func comments() throws -> [JSONComment] {
        var found: [JSONComment] = []
        try skipBlanks()
        while let next = try comment(blankBefore: sawBlankLine) {
            found.append(next)
            try skipBlanks()
        }
        return found
    }

    /// The comments that end this line, and belong to what is before them.
    /// A `/* */` with more text behind it belongs to that.
    private func commentsOnLine() throws -> [JSONComment] {
        var found: [JSONComment] = []
        while true {
            let start = at
            while at < source.count, source[at] == 0x20 || source[at] == 0x09 || source[at] == 0x0D { at += 1 }
            guard let next = try comment(blankBefore: false) else { at = start; return found }
            if !next.isLine {
                var i = at
                while i < source.count, source[i] == 0x20 || source[i] == 0x09 || source[i] == 0x0D { i += 1 }
                let endsLine = i == source.count || source[i] == 0x0A || source[i] == 0x2F
                    || source[i] == 0x2C || source[i] == 0x5D || source[i] == 0x7D
                guard endsLine else { at = start; return found }
            }
            found.append(next)
        }
    }

    // MARK: Values

    private func value() throws -> JSONValue {
        guard at < source.count else { throw FormatError("A value is missing at the end", at: source.count) }
        let start = at
        switch source[at] {
        case 0x7B: return try container(object: true)
        case 0x5B: return try container(object: false)
        case 0x22: return JSONValue(kind: .string, range: try string())
        case 0x27 where dialect == .json5: return JSONValue(kind: .string, range: try string())
        case 0x27: throw FormatError("JSON strings need double quotes", at: start)
        case 0x2C, 0x5D, 0x7D, 0x3A: throw FormatError("A value is missing here", at: start)
        default: return try wordOrNumber()
        }
    }

    private func container(object: Bool) throws -> JSONValue {
        let start = at
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { throw FormatError("The lists are nested too deeply to format", at: start) }
        at += 1
        let (items, end, hasLastComma, opensOnNextLine) = try list(until: object ? 0x7D : 0x5D, object: object, opened: start)
        return JSONValue(kind: object ? .object : .array, range: start..<at, items: items, end: end,
                         hasLastComma: hasLastComma, opensOnNextLine: opensOnNextLine)
    }

    /// Items up to the bracket `close`, or to the end of a fragment, where
    /// `object` is nil: the first item says whether they have keys.
    private func list(until close: UInt8?, object: Bool?, opened: Int = 0) throws
        -> (items: [JSONItem], end: [JSONComment], hasLastComma: Bool, opensOnNextLine: Bool) {
        var items: [JSONItem] = []
        var object = object
        var hasLastComma = false
        var opensOnNextLine = false
        while true {
            let before = try comments()
            if items.isEmpty { opensOnNextLine = sawNewline || !before.isEmpty }
            guard at < source.count else {
                guard close == nil else {
                    throw FormatError(object == true ? "This { has no }" : "This [ has no ]", at: opened)
                }
                return (items, before, hasLastComma, opensOnNextLine)
            }
            if let close, source[at] == close {
                at += 1
                return (items, before, hasLastComma, opensOnNextLine)
            }
            if source[at] == 0x5D || source[at] == 0x7D {
                throw FormatError(close == nil ? "The selection isn't complete: this bracket was opened before it"
                                  : object == true ? "Here is a ] where a } belongs" : "Here is a } where a ] belongs", at: at)
            }
            guard items.isEmpty || hasLastComma else { throw FormatError("A comma is missing before this", at: at) }
            let blankBefore = before.first?.blankBefore ?? sawBlankLine
            var item = try self.item(before: before, object: &object)
            item.blankBefore = blankBefore && !items.isEmpty
            item.after += try commentsOnLine()
            // A comma, with comments before and after it.
            let place = at
            let beforeComma = try comments()
            hasLastComma = at < source.count && source[at] == 0x2C
            if hasLastComma {
                item.after += beforeComma
                at += 1
                item.after += try commentsOnLine()
            } else {
                at = place
            }
            items.append(item)
        }
    }

    private func item(before: [JSONComment], object: inout Bool?) throws -> JSONItem {
        guard object != false else { return JSONItem(before: before, value: try value()) }
        let start = at
        let key: Range<Int>
        switch source[at] {
        case 0x22: key = try string()
        case 0x27 where dialect == .json5: key = try string()
        case 0x27: throw FormatError("JSON names need double quotes", at: at)
        case 0x2C: throw FormatError("There is a comma too many", at: at)
        default:
            if object == nil {
                object = false
                return JSONItem(before: before, value: try value())
            }
            guard dialect == .json5 else {
                throw FormatError(isWordStart(source[at]) ? "Names in an object need double quotes" : "A name in double quotes belongs here", at: at)
            }
            key = try name()
        }
        // (Comments around the colon go before the item.)
        var before = before
        before += try comments()
        guard at < source.count, source[at] == 0x3A else {
            if object == nil {
                object = false
                at = key.upperBound
                return JSONItem(before: before, value: JSONValue(kind: .string, range: key))
            }
            throw FormatError("A colon is missing after this name", at: start)
        }
        object = true
        at += 1
        before += try comments()
        return JSONItem(before: before, key: key, value: try value())
    }

    // MARK: Tokens

    private func string() throws -> Range<Int> {
        let start = at
        let quote = source[at]
        at += 1
        while at < source.count {
            let c = source[at]
            if c == quote {
                at += 1
                return start..<at
            }
            if c == 0x5C {
                try escape()
            } else if c == 0x0A {
                break
            } else if c < 0x20, dialect != .json5 {
                throw FormatError(c == 0x09 ? "A tab in a string is written as \\t" : "There is a control character in this string", at: at)
            } else {
                at += 1
            }
        }
        throw FormatError("This string has no closing quote", at: start)
    }

    private func escape() throws {
        let start = at
        at += 1
        guard at < source.count else { return }
        switch source[at] {
        case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74: at += 1
        case 0x75:
            let digits = source[(at + 1)...].prefix(4)
            guard digits.count == 4, digits.allSatisfy(isHexDigit) else {
                throw FormatError("\\u needs four hexadecimal digits", at: start)
            }
            at += 5
        // (JSON5 has more of them, a line break too.)
        case _ where dialect == .json5: at += 1
        default: throw FormatError("JSON has no such escape", at: start)
        }
    }

    private func isHexDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) || (0x41...0x46).contains(c) || (0x61...0x66).contains(c) }
    private func isDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) }
    private func isWordStart(_ c: UInt8) -> Bool {
        (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F || c == 0x24 || c >= 0x80
    }

    /// A name without quotes (JSON5).
    private func name() throws -> Range<Int> {
        let start = at
        while at < source.count, isWordStart(source[at]) || (at > start && isDigit(source[at])) || source[at] == 0x5C { at += 1 }
        guard at > start else { throw FormatError("A name belongs here", at: at) }
        return start..<at
    }

    private func wordOrNumber() throws -> JSONValue {
        let start = at
        // Up to what can't be in either.
        while at < source.count, isWordStart(source[at]) || isDigit(source[at]) || [0x2B, 0x2D, 0x2E].contains(source[at]) { at += 1 }
        guard at > start else {
            at = start
            throw FormatError("A value belongs here", at: start)
        }
        let word = source[start..<at]
        if ["true", "false", "null"].contains(where: { word.elementsEqual($0.utf8) }) { return JSONValue(kind: .word, range: start..<at) }
        if isNumber(word) { return JSONValue(kind: .number, range: start..<at) }
        if dialect == .json5, isNumber5(word) { return JSONValue(kind: .number, range: start..<at) }
        let first = source[start]
        throw FormatError(isDigit(first) || [0x2B, 0x2D, 0x2E].contains(first) ? "This isn't a number in JSON" : "Text needs double quotes", at: start)
    }

    /// `-1.5e+3`, by the grammar of JSON.
    private func isNumber(_ text: ArraySlice<UInt8>) -> Bool {
        var rest = text
        func digits() -> Int {
            let n = rest.prefix(while: isDigit).count
            rest = rest.dropFirst(n)
            return n
        }
        if rest.first == 0x2D { rest = rest.dropFirst() }
        let startsWithZero = rest.first == 0x30
        let whole = digits()
        guard whole > 0, !startsWithZero || whole == 1 else { return false }
        if rest.first == 0x2E {
            rest = rest.dropFirst()
            guard digits() > 0 else { return false }
        }
        if rest.first == 0x65 || rest.first == 0x45 {
            rest = rest.dropFirst()
            if rest.first == 0x2B || rest.first == 0x2D { rest = rest.dropFirst() }
            guard digits() > 0 else { return false }
        }
        return rest.isEmpty
    }

    /// The numbers that only JSON5 has: `+1`, `.5`, `5.`, `0xFF`, `NaN`.
    private func isNumber5(_ text: ArraySlice<UInt8>) -> Bool {
        let rest = text.first == 0x2B || text.first == 0x2D ? text.dropFirst() : text
        if rest.elementsEqual("Infinity".utf8) || rest.elementsEqual("NaN".utf8) { return true }
        if rest.count > 2, rest.first == 0x30, [0x78, 0x58].contains(rest[rest.startIndex + 1]) { return rest.dropFirst(2).allSatisfy(isHexDigit) }
        // With the digit that JSON asks for on the bare side of the point.
        guard let point = rest.firstIndex(of: 0x2E) else { return isNumber(rest) }
        let whole = rest[..<point], fraction = rest[(point + 1)...]
        guard whole.last.map(isDigit) ?? false || fraction.first.map(isDigit) ?? false else { return false }
        return isNumber(ArraySlice((whole.isEmpty ? [0x30] : Array(whole)) + [0x2E]
                                   + (fraction.first.map(isDigit) ?? false ? [] : [0x30]) + Array(fraction)))
    }
}

// MARK: - Writing

/// Writes `JSONItem`s laid out.
struct JSONPrinter {
    let source: [UInt8]
    let dialect: JSONDialect
    let options: FormatOptions
    var writer: FormatWriter

    init(source: [UInt8], dialect: JSONDialect, options: FormatOptions) {
        self.source = source
        self.dialect = dialect
        self.options = options
        writer = FormatWriter(options, reserving: source.count)
    }

    private var spaced: Bool { options.prettier?.bracketSpacing ?? true }

    mutating func print(root items: [JSONItem], end: [JSONComment], isFragment: Bool) {
        var items = items
        for i in items.indices { measure(&items[i]) }
        for (i, item) in items.enumerated() {
            if i > 0 {
                if item.blankBefore { writer.blankLine() }
                writer.newline(0)
            }
            print(item, level: 0, comma: i < items.count - 1)
        }
        for (i, comment) in end.enumerated() {
            if i > 0 || !items.isEmpty {
                if comment.blankBefore { writer.blankLine() }
                writer.newline(0)
            }
            print(comment, level: 0)
        }
    }

    // MARK: On one line or not

    /// Fills in `flatWidth`, from the inside out: once for each item, so
    /// the time doesn't grow with how deep the lists are.
    private func measure(_ item: inout JSONItem) {
        let value = measure(&item.value)
        guard let value, item.before.allSatisfy({ !$0.isLine }), item.after.allSatisfy({ !$0.isLine }) else { return }
        var width = value
        if let key = item.key { width += source[key].columns + 2 }
        for comment in item.before + item.after {
            // (One over several lines keeps its line breaks.)
            guard !source[comment.range].contains(0x0A) else { return }
            width += source[comment.range].columns + 1
        }
        item.flatWidth = width
    }

    private func measure(_ value: inout JSONValue) -> Int? {
        guard value.kind == .array || value.kind == .object else { return source[value.range].columns }
        guard !value.items.isEmpty else { return value.end.isEmpty ? 2 : nil }
        var width: Int? = value.kind == .object && spaced ? 4 : 2
        for i in value.items.indices {
            measure(&value.items[i])
            // `, ` between them.
            width = value.items[i].flatWidth.flatMap { item in width.map { $0 + item + (i > 0 ? 2 : 0) } }
        }
        return mustBreak(value) ? nil : width
    }

    private func mustBreak(_ value: JSONValue) -> Bool {
        if !value.end.isEmpty || dialect == .package { return true }
        if value.kind == .object { return options.prettier == nil || value.opensOnNextLine }
        // A table: a list of lists, or of objects, with more than one thing in each.
        guard value.items.count > 1, let kind = value.items.first?.value.kind, kind == .array || kind == .object else { return false }
        return value.items.allSatisfy { $0.value.kind == kind && $0.value.items.count > 1 }
    }

    // MARK: Items

    private mutating func print(_ comment: JSONComment, level: Int) {
        writer.write(raw: source[comment.range])
    }

    /// - Parameter comma: one follows, before the comments at the line's end.
    private mutating func print(_ item: JSONItem, level: Int, comma: Bool) {
        for comment in item.before {
            print(comment, level: level)
            // A `/* */` stays before its value if it was right before it.
            if comment.isLine || source[comment.range.upperBound...].first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) == 0x0A {
                if hasBlankLine(after: comment.range.upperBound) { writer.blankLine() }
                writer.newline(level)
            } else {
                writer.write(" ")
            }
        }
        if let key = item.key {
            writer.write(source[key], width: source[key].columns)
            writer.write(": ")
        }
        print(item.value, level: level, comma: comma)
        if comma { writer.write(",") }
        for (i, comment) in item.after.enumerated() {
            // (Nothing can stand behind a `//`.)
            if i > 0, item.after[i - 1].isLine { writer.newline(level) } else { writer.write(" ") }
            print(comment, level: level)
        }
    }

    private func hasBlankLine(after offset: Int) -> Bool {
        var lines = 0
        for c in source[offset...] {
            if c == 0x0A { lines += 1 } else if c != 0x20, c != 0x09, c != 0x0D { break }
        }
        return lines > 1
    }

    private mutating func print(_ value: JSONValue, level: Int, comma: Bool) {
        guard value.kind == .array || value.kind == .object else {
            writer.write(source[value.range], width: source[value.range].columns)
            return
        }
        let isObject = value.kind == .object
        let (open, close): (StaticString, StaticString) = isObject ? ("{", "}") : ("[", "]")
        writer.write(open)
        guard !value.items.isEmpty || !value.end.isEmpty else { writer.write(close); return }

        if let flat = flatWidth(value), writer.column - 1 + flat + (comma ? 1 : 0) <= options.width {
            printFlat(value)
            writer.write(close)
            return
        }
        // Whether a comma goes after the last item.
        let lastComma = dialect == .comments || dialect == .json5
            ? options.prettier.map { $0.trailingCommas && dialect == .comments } ?? value.hasLastComma : false
        if !isObject, value.items.count > 1, value.items.allSatisfy({ $0.value.kind == .number && $0.before.isEmpty && $0.after.isEmpty }) {
            printNumbers(value, level: level + 1, lastComma: lastComma)
        } else {
            for (i, item) in value.items.enumerated() {
                if item.blankBefore { writer.blankLine() }
                writer.newline(level + 1)
                print(item, level: level + 1, comma: i < value.items.count - 1 || lastComma)
            }
        }
        for (i, comment) in value.end.enumerated() {
            if comment.blankBefore, i > 0 || !value.items.isEmpty { writer.blankLine() }
            writer.newline(level + 1)
            print(comment, level: level + 1)
        }
        writer.newline(level)
        writer.write(close)
    }

    private func flatWidth(_ value: JSONValue) -> Int? {
        guard !mustBreak(value) else { return nil }
        var width = value.kind == .object && spaced ? 4 : 2
        for (i, item) in value.items.enumerated() {
            guard let item = item.flatWidth else { return nil }
            width += item + (i > 0 ? 2 : 0)
        }
        return width
    }

    private mutating func printFlat(_ value: JSONValue) {
        let pad = value.kind == .object && spaced
        if pad { writer.write(" ") }
        for (i, item) in value.items.enumerated() {
            if i > 0 { writer.write(" ") }
            print(item, level: 0, comma: i < value.items.count - 1)
        }
        if pad { writer.write(" ") }
    }

    /// Numbers alone share lines: as many as fit on each.
    private mutating func printNumbers(_ value: JSONValue, level: Int, lastComma: Bool) {
        for (i, item) in value.items.enumerated() {
            let comma = i < value.items.count - 1 || lastComma
            let width = item.flatWidth ?? 0
            if i == 0 || item.blankBefore || writer.column + 1 + width + (comma ? 1 : 0) > options.width {
                if item.blankBefore { writer.blankLine() }
                writer.newline(level)
            } else {
                writer.write(" ")
            }
            print(item, level: level, comma: comma)
        }
    }
}
