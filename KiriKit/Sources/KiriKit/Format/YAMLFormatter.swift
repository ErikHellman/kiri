import Foundation

/// Formats YAML (`TextFormatter`), in the layout of Prettier.
///
/// The indentation, the blanks and the empty lines change; the text of a
/// value never does. YAML has many forms, so the formatter doesn't trust
/// itself: it reads its own result again, and if that doesn't say the same
/// as the source (`YAMLMeaning`) the text stays as it was.
public struct YAMLFormatter: TextFormatter {
    public init() {}

    public var selectionScope: FormatScope { .lines }

    public func format(_ source: FormatSource, options: FormatOptions) async throws -> String {
        try await onLargeStack { try formatted(source, options: options) }
    }

    func formatted(_ source: FormatSource, options: FormatOptions) throws -> String {
        // The first of some lines has lost its indentation to `options.base`.
        let lead = source.isFragment ? options.base : ""
        guard !lead.contains("\t") else { throw FormatError("YAML doesn't allow a tab in the indentation", at: 0) }
        do {
            let parser = YAMLParser(lead + source.text)
            let documents = try parser.parse()
            var printer = YAMLPrinter(source: parser.source, options: options)
            printer.print(documents)
            var out = printer.writer.text
            if printer.endsInBlock, !source.isFragment {
                // The line break at the end is a part of a text under | or >.
                if source.text.hasSuffix("\n") { out += "\n" }
            } else {
                out = options.ending(out, like: source)
            }
            let check = YAMLParser(lead + out)
            guard let after = try? check.parse(),
                  YAMLMeaning.of(after, in: check.source) == YAMLMeaning.of(documents, in: parser.source) else {
                throw FormatError("Kiri can't format this YAML without a risk of a change to what it says")
            }
            return out
        } catch var error as FormatError {
            error.offset = error.offset.map { max(0, $0 - lead.utf8.count) }
            throw error
        }
    }
}

// MARK: - Writing

struct YAMLPrinter {
    let source: [UInt8]
    let options: FormatOptions
    var writer: FormatWriter
    /// The spaces of one level. (YAML has no tabs.)
    private let unit: Int
    private(set) var endsInBlock = false

    init(source: [UInt8], options: FormatOptions) {
        self.source = source
        self.options = options
        unit = max(options.indent.spaces ?? options.tabWidth ?? 2, 2)
        writer = FormatWriter(options, reserving: source.count)
    }

    private mutating func write(_ range: Range<Int>) {
        endsInBlock = false
        writer.write(source[range], width: source[range].columns)
    }

    private mutating func write(_ text: StaticString) { writer.write(text) }

    /// The next line, at `column`.
    private mutating func newline(_ column: Int, blank: Bool = false) {
        if blank { writer.blankLine() }
        writer.newline(0, extra: column)
    }

    /// Comments on lines of their own, and the start of the line after.
    private mutating func write(_ comments: [YAMLComment], at column: Int) {
        for (i, comment) in comments.enumerated() {
            write(comment.range)
            if i < comments.count - 1 { newline(column, blank: comments[i + 1].blankBefore) }
        }
    }

    private mutating func write(after comment: YAMLComment?) {
        guard let comment else { return }
        write(" ")
        write(comment.range)
    }

    // MARK: Documents

    mutating func print(_ documents: [YAMLDocument]) {
        var isFirstLine = true
        func startLine(_ printer: inout Self, blank: Bool = false) {
            if !isFirstLine { printer.newline(0, blank: blank) }
            isFirstLine = false
        }
        for document in documents {
            for line in document.head {
                startLine(&self)
                write(line)
            }
            if document.hasStart {
                startLine(&self, blank: document.blankBeforeStart)
                write("---")
                write(after: document.startComment)
            }
            if !document.content.isEmpty || !document.before.isEmpty {
                startLine(&self)
                if !document.before.isEmpty {
                    write(document.before, at: 0)
                    newline(0, blank: document.blankAfterComments)
                }
                print(top: document.content)
                write(after: document.after)
            }
            for comment in document.end {
                startLine(&self, blank: comment.blankBefore && !document.content.isEmpty)
                write(comment.range)
            }
            if document.hasEnd {
                startLine(&self)
                write("...")
                write(after: document.endComment)
            }
        }
    }

    private mutating func print(top node: YAMLNode) {
        print(properties: node)
        switch node.content {
        case .mapping, .sequence:
            if !node.properties.isEmpty { newline(0) }
            print(list: node.content, at: 0)
        case .block(let block):
            if !node.properties.isEmpty { write(" ") }
            print(block, parent: 0)
        case .flow:
            if !node.properties.isEmpty { write(" ") }
            print(flow: node, at: 0, after: 0)
        default:
            if !node.properties.isEmpty { write(" ") }
            print(scalar: node, at: 0)
        }
    }

    // MARK: Lists

    /// The entries of a list, the first where the writer is.
    private mutating func print(list: YAMLNode.Content, at column: Int) {
        let entries: [YAMLEntry], end: [YAMLComment]
        switch list {
        case .mapping(let e, let c): (entries, end) = (e, c)
        case .sequence(let e, let c, _): (entries, end) = (e, c)
        default: return
        }
        for (i, entry) in entries.enumerated() {
            if i > 0 { newline(column, blank: entry.blankBefore) }
            if !entry.before.isEmpty {
                write(entry.before, at: column)
                newline(column, blank: entry.blankAfterComments)
            }
            if let key = entry.key {
                print(key: key)
                write(":")
                print(value: entry, at: column)
            } else {
                write("-")
                print(item: entry, at: column)
            }
            write(after: entry.after)
            for comment in entry.tail {
                newline(column + (entry.key == nil ? 2 : unit), blank: comment.blankBefore)
                write(comment.range)
            }
        }
        for comment in end {
            newline(column, blank: comment.blankBefore)
            write(comment.range)
        }
    }

    private mutating func print(key: YAMLNode) {
        print(properties: key)
        if !key.properties.isEmpty { write(" ") }
        print(scalar: key, at: 0)
        // (The colon could be of the name.)
        if case .alias = key.content { write(" ") }
    }

    private mutating func print(properties node: YAMLNode) {
        for (i, property) in node.properties.enumerated() {
            if i > 0 { write(" ") }
            write(property)
        }
    }

    /// What stands behind a key and its colon.
    private mutating func print(value entry: YAMLEntry, at column: Int) {
        let node = entry.value
        let inner = column + unit
        switch node.content {
        case .mapping, .sequence:
            if !node.properties.isEmpty { write(" ") }
            print(properties: node)
            write(after: entry.head)
            // A list may stand right under its name. With Prettier it goes
            // in; else it stays where the file has it.
            var own = inner
            if case .sequence(_, _, true) = node.content, options.prettier == nil { own = column }
            newline(own)
            print(list: node.content, at: own)
            return
        default: break
        }
        if entry.head != nil || !entry.beforeValue.isEmpty {
            write(after: entry.head)
            guard !node.isEmpty else { return }
            newline(inner)
            if !entry.beforeValue.isEmpty {
                write(entry.beforeValue, at: inner)
                newline(inner)
            }
        } else if case .empty = node.content, node.properties.isEmpty {
            return
        } else if fitsBehind(node), options.prettier == nil || entry.tail.isEmpty || !isMoved(node) {
            write(" ")
        } else {
            newline(inner)
        }
        print(inline: node, at: inner, parent: column)
    }

    /// Prettier has a value with comments under it on a line of its own.
    private func isMoved(_ node: YAMLNode) -> Bool {
        switch node.content {
        case .block: false
        case .flow(_, let entries, _): !entries.isEmpty
        default: true
        }
    }

    /// What stands behind a dash.
    private mutating func print(item entry: YAMLEntry, at column: Int) {
        let node = entry.value
        let inner = column + 2
        if options.prettier != nil, node.isEmpty, entry.head != nil { write(" ") }
        write(after: entry.head)
        guard !node.isEmpty else { return }
        if entry.head != nil { newline(inner) } else { write(" ") }
        if !entry.beforeValue.isEmpty {
            write(entry.beforeValue, at: inner)
            newline(inner)
        }
        switch node.content {
        case .mapping, .sequence:
            print(properties: node)
            if !node.properties.isEmpty { newline(inner) }
            print(list: node.content, at: inner)
        default:
            print(inline: node, at: inner, parent: column)
        }
    }

    /// Anything but a list over lines, with its anchor and tag.
    private mutating func print(inline node: YAMLNode, at column: Int, parent: Int) {
        print(properties: node)
        if case .empty = node.content { return }
        if !node.properties.isEmpty { write(" ") }
        switch node.content {
        case .block(let block): print(block, parent: parent)
        case .flow: print(flow: node, at: column, after: 0)
        default: print(scalar: node, at: column)
        }
    }

    /// Whether a value goes on the line of its key. One on a line always
    /// does, however long; of one over lines, the first has to fit.
    private func fitsBehind(_ node: YAMLNode) -> Bool {
        let properties = node.properties.reduce(0) { $0 + source[$1].columns + 1 }
        let room = options.width - writer.column - 1 - properties
        switch node.content {
        case .plain(let lines) where lines.count > 1, .quoted(_, let lines) where lines.count > 1:
            return source[lines[0]].columns <= room
        case .flow(_, let entries, let end):
            return entries.isEmpty && end.isEmpty || (flatWidth(node) ?? .max) <= room
        case .block(let block):
            let header = 1 + (block.hasIndicator ? 1 : 0) + (block.chomping == nil ? 0 : 1)
            return options.prettier == nil || header <= room
        default: return true
        }
    }

    // MARK: Scalars

    private mutating func print(scalar node: YAMLNode, at column: Int) {
        switch node.content {
        case .alias(let range): write(range)
        case .plain(let lines): print(lines: lines.map { source[$0] }, at: column)
        case .quoted(let quote, let lines):
            let (quote, texts) = requoted(quote, lines.map { source[$0] })
            let mark: StaticString = quote == 0x22 ? "\"" : "'"
            write(mark)
            print(lines: texts, at: column)
            write(mark)
        default: break
        }
    }

    private mutating func print(lines: [ArraySlice<UInt8>], at column: Int) {
        endsInBlock = false
        for (i, line) in lines.enumerated() {
            if i > 0 {
                // (An empty line has no indentation.)
                if line.isEmpty, i < lines.count - 1 { writer.blankLine(); continue }
                newline(column)
            }
            writer.write(line, width: line.columns)
        }
    }

    /// With Prettier, the quotes that it would give the text; else its own.
    private func requoted(_ quote: UInt8, _ lines: [ArraySlice<UInt8>]) -> (UInt8, [ArraySlice<UInt8>]) {
        guard let style = options.prettier else { return (quote, lines) }
        let single: UInt8 = 0x27, double: UInt8 = 0x22, backslash: UInt8 = 0x5C
        func has(_ c: UInt8) -> Bool { lines.contains { $0.contains(c) } }
        if has(backslash) {
            // An escape needs its double quotes; only `\"` alone doesn't.
            guard quote == double, lines.allSatisfy({ line in
                line.indices.allSatisfy { line[$0] != backslash || (line.index(after: $0) < line.endIndex && line[$0 + 1] == double) }
            }) else { return (quote, lines) }
        }
        func replacing(_ old: [UInt8], with new: [UInt8]) -> [ArraySlice<UInt8>] {
            lines.map { line in
                var out: [UInt8] = []
                var i = line.startIndex
                while i < line.endIndex {
                    if line[i...].starts(with: old) { out += new; i += old.count } else { out.append(line[i]); i += 1 }
                }
                return out[...]
            }
        }
        if has(double) {
            guard quote == double else { return (single, lines) }
            // (`\"` to `"`, and `'` to `''`.)
            var out = replacing([backslash, double], with: [double])
            out = out.map { ArraySlice($0.flatMap { $0 == single ? [single, single] : [$0] }) }
            return (single, out)
        }
        if has(single) { return (double, quote == single ? replacing([single, single], with: [single]) : lines) }
        return (style.singleQuote ? single : double, lines)
    }

    /// - Parameter parent: the column of the list that the text is in.
    private mutating func print(_ block: YAMLBlock, parent: Int) {
        write(block.isFolded ? ">" : "|")
        // YAML takes the indentation from the first line, if that has none
        // of its own.
        let first = block.lines.first { !$0.isEmpty }
        let isIndented = first.map { source[$0.lowerBound] == 0x20 } ?? false
        if isIndented || (block.hasIndicator && first != nil) { writer.write(String(unit)) }
        if let chomping = block.chomping { write(chomping == 0x2B ? "+" : "-") }
        write(after: block.comment)
        for line in block.lines {
            if line.isEmpty {
                writer.blankLine()
            } else {
                newline(parent + unit)
                writer.write(source[line], width: 0)
            }
        }
        endsInBlock = true
    }

    // MARK: { } and [ ]

    private var spaced: Bool { options.prettier?.bracketSpacing ?? true }

    /// The columns on one line; nil when it can't be on one.
    private func flatWidth(_ node: YAMLNode) -> Int? {
        var width = node.properties.reduce(0) { $0 + source[$1].columns + 1 }
        switch node.content {
        case .empty: return max(0, width - 1)
        case .alias(let range): return width + source[range].columns
        case .plain(let lines): return width + lines.reduce(lines.count - 1) { $0 + source[$1].columns }
        case .quoted(let quote, let lines): return width + requoted(quote, lines.map { source[$0] }).1.reduce(lines.count + 1) { $0 + $1.columns }
        case .flow(let isMapping, let entries, let end):
            guard end.isEmpty else { return nil }
            width += isMapping && spaced && !entries.isEmpty ? 4 : 2
            for (i, entry) in entries.enumerated() {
                guard entry.before.isEmpty, entry.after == nil, let value = flatWidth(entry.value) else { return nil }
                width += value + (i > 0 ? 2 : 0)
                if let key = entry.key {
                    guard let key = flatWidth(key) else { return nil }
                    width += key + (isBare(entry, inMapping: isMapping) ? 0 : entry.value.isEmpty ? 1 : 2)
                }
            }
            return width
        case .block, .mapping, .sequence: return nil
        }
    }

    /// `{ a: }` is `{ a }` to Prettier.
    private func isBare(_ entry: YAMLEntry, inMapping: Bool) -> Bool {
        options.prettier != nil && inMapping && entry.value.isEmpty
    }

    private mutating func print(flow node: YAMLNode, at column: Int, after room: Int) {
        guard case .flow(let isMapping, let entries, let end) = node.content else { return }
        write(isMapping ? "{" : "[")
        let bare = YAMLNode(node.content, start: node.start)
        if entries.isEmpty, end.isEmpty {
            // Nothing between them.
        } else if let flat = flatWidth(bare), writer.column - 1 + flat + room <= options.width {
            if isMapping, spaced { write(" ") }
            for (i, entry) in entries.enumerated() {
                if i > 0 { write(", ") }
                print(entry, inMapping: isMapping, at: column, after: 0)
            }
            if isMapping, spaced { write(" ") }
        } else {
            let inner = column + unit
            for (i, entry) in entries.enumerated() {
                newline(inner, blank: entry.blankBefore)
                if !entry.before.isEmpty {
                    write(entry.before, at: inner)
                    newline(inner)
                }
                print(entry, inMapping: isMapping, at: inner, after: 1)
                if i < entries.count - 1 || options.prettier?.trailingCommas ?? true { write(",") }
                write(after: entry.after)
            }
            for comment in end {
                newline(inner)
                write(comment.range)
            }
            newline(column)
        }
        write(isMapping ? "}" : "]")
    }

    private mutating func print(_ entry: YAMLEntry, inMapping: Bool, at column: Int, after room: Int) {
        var column = column
        if let key = entry.key {
            print(key: key)
            if isBare(entry, inMapping: inMapping) { return }
            write(":")
            if entry.value.isEmpty { return }
            if case .flow(_, let entries, _) = entry.value.content, !entries.isEmpty,
               writer.column + 1 + (flatWidth(entry.value) ?? .max >> 1) + room > options.width {
                column += unit
                newline(column)
            } else {
                write(" ")
            }
        }
        let node = entry.value
        print(properties: node)
        if case .empty = node.content { return }
        if !node.properties.isEmpty { write(" ") }
        switch node.content {
        case .flow: print(flow: node, at: column, after: room)
        case .plain(let lines): printOnOneLine(lines.map { source[$0] })
        case .quoted(let quote, let lines):
            let (quote, texts) = requoted(quote, lines.map { source[$0] })
            write(quote == 0x22 ? "\"" : "'")
            printOnOneLine(texts)
            write(quote == 0x22 ? "\"" : "'")
        default: print(scalar: node, at: column)
        }
    }

    private mutating func printOnOneLine(_ lines: [ArraySlice<UInt8>]) {
        for (i, line) in lines.enumerated() {
            if i > 0 { write(" ") }
            writer.write(line, width: line.columns)
        }
    }
}

// MARK: - The same or not

/// What a YAML text says, as one text to compare: every value as YAML reads
/// it, in its place, and the comments in their order.
enum YAMLMeaning {
    static func of(_ documents: [YAMLDocument], in source: [UInt8]) -> [UInt8] {
        var reader = Reader(source: source)
        for document in documents {
            reader.out += Array("\u{1}doc \(document.hasStart) \(document.hasEnd)".utf8)
            for line in document.head { reader.add(0x25, line) }
            reader.add(document.startComment)
            document.before.forEach { reader.add($0) }
            reader.add(document.content)
            reader.add(document.after)
            document.end.forEach { reader.add($0) }
            reader.add(document.endComment)
        }
        return reader.out + [0x02] + reader.comments
    }

    private struct Reader {
        let source: [UInt8]
        var out: [UInt8] = []
        /// Apart, because one may move from one side of a value to the other.
        var comments: [UInt8] = []

        mutating func add(_ kind: UInt8, _ range: Range<Int>) { add(kind, source[range]) }
        mutating func add(_ kind: UInt8, _ text: some Sequence<UInt8>) {
            out += [0x01, kind]
            out += text
        }

        mutating func add(_ comment: YAMLComment?) {
            guard let comment else { return }
            comments.append(0x01)
            comments += source[comment.range]
        }

        mutating func add(_ node: YAMLNode) {
            for property in node.properties { add(0x26, property) }
            switch node.content {
            case .empty: add(0x30, [])
            case .alias(let range): add(0x2A, range)
            case .plain(let lines): add(0x70, folded(lines.map { source[$0] }))
            case .quoted(let quote, let lines):
                let text = folded(lines.map { source[$0] }, isEscaped: quote == 0x22)
                add(0x22, quote == 0x22 ? unescaped(text) : undoubled(text))
            case .block(let block):
                add(block.isFolded ? 0x3E : 0x7C, [block.chomping ?? 0x20])
                for line in block.lines { add(0x0A, line) }
                add(block.comment)
            case .mapping(let entries, let end): add(0x6D, entries, end)
            case .sequence(let entries, let end, _): add(0x73, entries, end)
            case .flow(let isMapping, let entries, let end): add(isMapping ? 0x7B : 0x5B, entries, end)
            }
        }

        private mutating func add(_ kind: UInt8, _ entries: [YAMLEntry], _ end: [YAMLComment]) {
            add(kind, String(entries.count).utf8)
            for entry in entries {
                entry.before.forEach { add($0) }
                // A key alone in { } is one without a value.
                if let key = entry.key { add(key) } else if kind == 0x7B { add(entry.value) }
                add(entry.head)
                entry.beforeValue.forEach { add($0) }
                if kind == 0x7B, entry.key == nil { add(0x30, []) } else { add(entry.value) }
                add(entry.after)
                entry.tail.forEach { add($0) }
            }
            end.forEach { add($0) }
            add(0x2E, [])
        }

        /// One line break is a space, more are one less.
        private func folded(_ lines: [ArraySlice<UInt8>], isEscaped: Bool = false) -> [UInt8] {
            var text: [UInt8] = Array(lines.first ?? [])
            var empty = 0
            for (i, line) in lines.enumerated().dropFirst() {
                if line.isEmpty, i < lines.count - 1 { empty += 1; continue }
                let isJoined = isEscaped && text.reversed().prefix { $0 == 0x5C }.count % 2 == 1
                text += empty > 0 ? [UInt8](repeating: 0x0A, count: empty) : isJoined ? [0x0A] : [0x20]
                text += line
                empty = 0
            }
            return text
        }

        /// `''` is one quote.
        private func undoubled(_ text: [UInt8]) -> [UInt8] {
            var out: [UInt8] = []
            var i = 0
            while i < text.count {
                out.append(text[i])
                // (A backslash is itself here, and `\\` between double quotes.)
                if text[i] == 0x5C { out.append(0x5C) }
                i += text[i] == 0x27 ? 2 : 1
            }
            return out
        }

        /// `\"` is one quote. Other escapes stay as they are written.
        private func unescaped(_ text: [UInt8]) -> [UInt8] {
            var out: [UInt8] = []
            var i = 0
            while i < text.count {
                if text[i] == 0x5C, i + 1 < text.count {
                    if text[i + 1] != 0x22 { out.append(0x5C) }
                    out.append(text[i + 1])
                    i += 2
                } else {
                    out.append(text[i])
                    i += 1
                }
            }
            return out
        }
    }
}
