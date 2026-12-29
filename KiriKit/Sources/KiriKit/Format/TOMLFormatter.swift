import Foundation

/// Formats TOML (`TextFormatter`): `name = value`, no indentation, one
/// empty line at most, and lists that are too long for a line opened up.
/// Names, values and comments come out letter for letter, in their order.
public struct TOMLFormatter: TextFormatter {
    public init() {}

    public var selectionScope: FormatScope { .lines }

    public func format(_ source: FormatSource, options: FormatOptions) async throws -> String {
        try await onLargeStack { try formatted(source, options: options) }
    }

    func formatted(_ source: FormatSource, options: FormatOptions) throws -> String {
        let parser = TOMLParser(source.text)
        let lines = try parser.parse()
        var printer = TOMLPrinter(source: parser.source, options: options)
        printer.print(lines)
        return options.ending(printer.writer.text, like: source)
    }
}

// MARK: - The parts of a text

/// One statement, over one or more lines.
struct TOMLLine {
    enum Content {
        case comment(Range<Int>)
        /// `[name]` and `[[name]]`
        case table([Range<Int>], isList: Bool)
        case pair([Range<Int>], TOMLValue)
    }
    var content: Content
    var blankBefore: Bool
    var comment: Range<Int>?
}

struct TOMLValue {
    enum Kind { case scalar, array, table }
    var kind: Kind
    var range: Range<Int>
    var items: [TOMLItem] = []
    /// Comments after the last item.
    var end: [Range<Int>] = []
    var hasLastComma = false
    /// The first item was on a line of its own: it stays so.
    var opensOnNextLine = false
}

struct TOMLItem {
    var before: [Range<Int>] = []
    var blankBefore = false
    var name: [Range<Int>] = []
    var value: TOMLValue
    var after: Range<Int>?
}

// MARK: - Reading

final class TOMLParser {
    let source: [UInt8]
    private var at = 0
    private var depth = 0

    init(_ text: String) {
        source = Array(text.utf8)
        if source.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    private func byte(_ i: Int) -> UInt8? { i < source.count ? source[i] : nil }
    private func skipBlanks() { while let c = byte(at), c == 0x20 || c == 0x09 || c == 0x0D { at += 1 } }
    private var isLineEnd: Bool { at >= source.count || source[at] == 0x0A }

    func parse() throws -> [TOMLLine] {
        var lines: [TOMLLine] = []
        while true {
            let isBlank = skipLines()
            guard at < source.count else { return lines }
            var line = TOMLLine(content: try content(), blankBefore: isBlank && !lines.isEmpty)
            skipBlanks()
            if byte(at) == 0x23 { line.comment = comment() }
            guard isLineEnd else { throw FormatError("A new line belongs before this", at: at) }
            lines.append(line)
        }
    }

    /// To the next text; true when there was an empty line on the way.
    private func skipLines() -> Bool {
        var newlines = 0
        while let c = byte(at), c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A {
            if c == 0x0A { newlines += 1 }
            at += 1
        }
        return newlines > 1
    }

    private func comment() -> Range<Int> {
        let start = at
        while !isLineEnd { at += 1 }
        var end = at
        while [0x20, 0x09, 0x0D].contains(source[end - 1]) { end -= 1 }
        return start..<end
    }

    private func content() throws -> TOMLLine.Content {
        if source[at] == 0x23 { return .comment(comment()) }
        guard source[at] == 0x5B else {
            let (name, value) = try pair()
            return .pair(name, value)
        }
        let start = at
        let isList = byte(at + 1) == 0x5B
        at += isList ? 2 : 1
        let name = try name()
        guard byte(at) == 0x5D, !isList || byte(at + 1) == 0x5D else { throw FormatError("This \(isList ? "[[ has no ]]" : "[ has no ]")", at: start) }
        at += isList ? 2 : 1
        return .table(name, isList: isList)
    }

    private func pair() throws -> ([Range<Int>], TOMLValue) {
        let start = at
        let name = try name()
        guard byte(at) == 0x3D else { throw FormatError("An = is missing after this name", at: start) }
        at += 1
        skipBlanks()
        return (name, try value())
    }

    /// `a.b."c d"`, and the blanks after it.
    private func name() throws -> [Range<Int>] {
        var parts: [Range<Int>] = []
        while true {
            skipBlanks()
            let start = at
            if let c = byte(at), c == 0x22 || c == 0x27 {
                try string()
                guard !source[start..<at].contains(0x0A) else { throw FormatError("A name has to be on one line", at: start) }
            } else {
                while let c = byte(at), isBare(c) { at += 1 }
            }
            guard at > start else { throw FormatError("A name belongs here", at: at) }
            parts.append(start..<at)
            skipBlanks()
            guard byte(at) == 0x2E else { return parts }
            at += 1
        }
    }

    private func isDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) }
    private func isBare(_ c: UInt8) -> Bool {
        (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || isDigit(c) || c == 0x5F || c == 0x2D
    }

    private func value() throws -> TOMLValue {
        let start = at
        switch byte(at) {
        case nil, 0x0A, 0x23: throw FormatError("A value is missing here", at: at)
        case 0x22, 0x27: try string()
        case 0x5B, 0x7B: return try list()
        default: try word()
        }
        return TOMLValue(kind: .scalar, range: start..<at)
    }

    private func string() throws {
        let start = at
        let quote = source[at]
        let isLong = source[at...].starts(with: [quote, quote, quote])
        at += isLong ? 3 : 1
        while at < source.count {
            if source[at] == 0x5C, quote == 0x22 {
                at += 2
            } else if source[at] == quote {
                guard isLong else { at += 1; return }
                let quotes = source[at...].prefix { $0 == quote }.count
                // (Up to two of its own may stand right before the end.)
                if quotes >= 3 { at += min(quotes, 5); return }
                at += quotes
            } else if source[at] == 0x0A, !isLong {
                break
            } else {
                at += 1
            }
        }
        at = min(at, source.count)
        throw FormatError("This text has no closing quote", at: start)
    }

    /// `true`, a number, a date.
    private func word() throws {
        let start = at
        func run() { while let c = byte(at), isBare(c) || [0x2B, 0x2E, 0x3A].contains(c) { at += 1 } }
        run()
        guard at > start else { throw FormatError("A value belongs here", at: start) }
        // A space may stand between a date and its time.
        if at - start == 10, source[start + 4] == 0x2D, source[start + 7] == 0x2D, byte(at) == 0x20,
           let hour = byte(at + 1), isDigit(hour), byte(at + 3) == 0x3A {
            at += 1
            run()
        }
        let word = source[start..<at]
        let bare = word.first == 0x2B || word.first == 0x2D ? word.dropFirst() : word
        guard bare.first.map(isDigit) ?? false || ["true", "false"].contains(where: { word.elementsEqual($0.utf8) })
                || ["inf", "nan"].contains(where: { bare.elementsEqual($0.utf8) }) else {
            throw FormatError("Text needs quotes", at: start)
        }
    }

    private func list() throws -> TOMLValue {
        let start = at
        depth += 1
        defer { depth -= 1 }
        guard depth <= 100 else { throw FormatError("The lists are nested too deeply to format", at: at) }
        let isTable = source[at] == 0x7B
        let close: UInt8 = isTable ? 0x7D : 0x5D
        at += 1
        var value = TOMLValue(kind: isTable ? .table : .array, range: start..<at)
        while true {
            let gap = at
            var isBlank = skipLines()
            if value.items.isEmpty { value.opensOnNextLine = value.opensOnNextLine || source[gap..<at].contains(0x0A) }
            var before: [Range<Int>] = []
            var isSameLine = !source[gap..<at].contains(0x0A)
            while byte(at) == 0x23 {
                if isTable { throw FormatError("Kiri can't format a comment in { }", at: at) }
                let comment = comment()
                if isSameLine, before.isEmpty, let last = value.items.indices.last, value.items[last].after == nil {
                    value.items[last].after = comment
                } else {
                    before.append(comment)
                }
                isSameLine = false
                let after = skipLines()
                if before.isEmpty { isBlank = after }
                value.opensOnNextLine = value.opensOnNextLine || value.items.isEmpty
            }
            guard at < source.count else { throw FormatError("This \(isTable ? "{ has no }" : "[ has no ]")", at: start) }
            if source[at] == close {
                at += 1
                value.range = start..<at
                value.end = before
                return value
            }
            if source[at] == 0x2C {
                guard !value.items.isEmpty, !value.hasLastComma, before.isEmpty else { throw FormatError("There is a comma too many", at: at) }
                value.hasLastComma = true
                at += 1
                continue
            }
            guard value.items.isEmpty || value.hasLastComma else { throw FormatError("A comma is missing before this", at: at) }
            let isFirst = value.items.isEmpty
            if isTable {
                let (name, own) = try pair()
                value.items.append(TOMLItem(name: name, value: own))
            } else {
                value.items.append(TOMLItem(before: before, blankBefore: isBlank && !isFirst, value: try self.value()))
            }
            value.hasLastComma = false
        }
    }
}

// MARK: - Writing

struct TOMLPrinter {
    let source: [UInt8]
    let options: FormatOptions
    var writer: FormatWriter

    init(source: [UInt8], options: FormatOptions) {
        self.source = source
        self.options = options
        writer = FormatWriter(options, reserving: source.count)
    }

    private mutating func write(_ range: Range<Int>) { writer.write(raw: source[range]) }

    mutating func print(_ lines: [TOMLLine]) {
        for (i, line) in lines.enumerated() {
            if i > 0 {
                if line.blankBefore { writer.blankLine() }
                writer.newline(0)
            }
            switch line.content {
            case .comment(let range): write(range)
            case .table(let name, let isList):
                writer.write(isList ? "[[" : "[")
                print(name)
                writer.write(isList ? "]]" : "]")
            case .pair(let name, let value):
                print(name)
                writer.write(" = ")
                print(value, level: 0, comma: false)
            }
            if let comment = line.comment {
                writer.write(" ")
                write(comment)
            }
        }
    }

    private mutating func print(_ name: [Range<Int>]) {
        for (i, part) in name.enumerated() {
            if i > 0 { writer.write(".") }
            write(part)
        }
    }

    /// Its columns on one line; nil when it can't be on one.
    private func flatWidth(_ value: TOMLValue) -> Int? {
        if value.kind == .scalar { return source[value.range].contains(0x0A) ? nil : source[value.range].columns }
        guard value.kind == .table || !value.opensOnNextLine || value.items.isEmpty, value.end.isEmpty else { return nil }
        var width = value.kind == .table && !value.items.isEmpty ? 4 : 2
        for (i, item) in value.items.enumerated() {
            guard item.before.isEmpty, item.after == nil, let own = flatWidth(item.value) else { return nil }
            width += own + (i > 0 ? 2 : 0)
            if !item.name.isEmpty { width += item.name.reduce(item.name.count + 2) { $0 + source[$1].columns } }
        }
        return width
    }

    private mutating func print(_ value: TOMLValue, level: Int, comma: Bool) {
        switch value.kind {
        case .scalar: write(value.range)
        case .table:
            // A table in braces is on one line, however long.
            writer.write(value.items.isEmpty ? "{" : "{ ")
            printFlat(value, level: level)
            writer.write(value.items.isEmpty ? "}" : " }")
        case .array:
            writer.write("[")
            if value.items.isEmpty, value.end.isEmpty {
                // Nothing between them.
            } else if let flat = flatWidth(value), writer.column - 1 + flat + (comma ? 1 : 0) <= options.width {
                printFlat(value, level: level)
            } else {
                let lastComma = value.opensOnNextLine ? value.hasLastComma : true
                for (i, item) in value.items.enumerated() {
                    if item.blankBefore { writer.blankLine() }
                    writer.newline(level + 1)
                    for comment in item.before {
                        write(comment)
                        writer.newline(level + 1)
                    }
                    let comma = i < value.items.count - 1 || lastComma
                    print(item.value, level: level + 1, comma: comma)
                    if comma { writer.write(",") }
                    if let comment = item.after {
                        writer.write(" ")
                        write(comment)
                    }
                }
                for comment in value.end {
                    writer.newline(level + 1)
                    write(comment)
                }
                writer.newline(level)
            }
            writer.write("]")
        }
    }

    private mutating func printFlat(_ value: TOMLValue, level: Int) {
        for (i, item) in value.items.enumerated() {
            if i > 0 { writer.write(", ") }
            if !item.name.isEmpty {
                print(item.name)
                writer.write(" = ")
            }
            print(item.value, level: level, comma: false)
        }
    }
}
