import Foundation

// YAML as `YAMLFormatter` needs it: what is nested in what, with every
// scalar and comment as a range of the text. It reads what people write in
// configuration files and refuses the rest in words: `?` keys, templates.

struct YAMLComment {
    var range: Range<Int>
    var column: Int
    /// There is an empty line before it.
    var blankBefore: Bool
}

final class YAMLNode {
    enum Content {
        case empty
        /// `*name`
        case alias(Range<Int>)
        /// Without quotes: its lines, without the blanks around them. An
        /// empty range is an empty line, which counts.
        case plain([Range<Int>])
        /// The same, between two `quote`s.
        case quoted(quote: UInt8, lines: [Range<Int>])
        case block(YAMLBlock)
        /// `end`: the comments after the last entry, still in the list.
        case mapping([YAMLEntry], end: [YAMLComment])
        case sequence([YAMLEntry], end: [YAMLComment], sharesColumn: Bool)
        /// `{ }` and `[ ]`.
        case flow(isMapping: Bool, [YAMLEntry], end: [YAMLComment])
    }
    /// `&anchor` and `!tag`, in their order.
    var properties: [Range<Int>]
    var content: Content
    /// Behind the properties, when the rest is on the next lines.
    var head: YAMLComment?
    let start: Int

    init(_ content: Content, properties: [Range<Int>] = [], start: Int) {
        self.content = content
        self.properties = properties
        self.start = start
    }

    var isEmpty: Bool {
        if case .empty = content { return properties.isEmpty }
        return false
    }
}

/// `|` or `>` and the lines under it.
struct YAMLBlock {
    var isFolded: Bool
    /// `+` or `-`.
    var chomping: UInt8?
    var hasIndicator: Bool
    var comment: YAMLComment?
    /// Without the indentation they share. Blanks after it are content.
    var lines: [Range<Int>]
}

/// `key: value` of a mapping, or `- value` of a sequence (no key).
struct YAMLEntry {
    var before: [YAMLComment] = []
    var blankBefore = false
    /// An empty line between the last of those comments and the entry.
    var blankAfterComments = false
    var key: YAMLNode?
    /// In `{ }`, a key alone has no colon.
    var hasColon = true
    var value: YAMLNode
    /// On the line of the key or the dash, with the value on the next lines.
    var head: YAMLComment?
    /// On lines of their own, before a value that is no list.
    var beforeValue: [YAMLComment] = []
    /// After the value, on its line.
    var after: YAMLComment?
    /// On the lines after the value, indented more than the entry. (A list
    /// as the value has them in its `end`.)
    var tail: [YAMLComment] = []
}

struct YAMLDocument {
    /// Lines before `---`: directives and comments.
    var head: [Range<Int>] = []
    var hasStart = false
    /// An empty line before that `---`.
    var blankBeforeStart = false
    var startComment: YAMLComment?
    var content: YAMLNode
    var before: [YAMLComment] = []
    var blankAfterComments = false
    var after: YAMLComment?
    var end: [YAMLComment] = []
    /// `...`
    var hasEnd = false
    var endComment: YAMLComment?
}

final class YAMLParser {
    let source: [UInt8]
    private var at = 0
    private var depth = 0

    static let deepest = 100

    init(_ text: String) {
        source = Array(text.utf8)
        if source.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    // MARK: Characters

    private static let newline: UInt8 = 0x0A

    private func byte(_ i: Int) -> UInt8? { i < source.count ? source[i] : nil }
    private func isBlank(_ i: Int) -> Bool { byte(i) == 0x20 || byte(i) == 0x09 || byte(i) == 0x0D }
    /// A blank, a line break or the end: what makes `-` and `:` count.
    private func isGap(_ i: Int) -> Bool { i >= source.count || source[i] == Self.newline || isBlank(i) }
    private func isLineEnd(_ i: Int) -> Bool { i >= source.count || source[i] == Self.newline }
    private func isFlowIndicator(_ i: Int) -> Bool { [0x2C, 0x5B, 0x5D, 0x7B, 0x7D].contains(byte(i)) }

    private func column(_ i: Int) -> Int {
        var start = i
        while start > 0, source[start - 1] != Self.newline { start -= 1 }
        if start == 0, source.starts(with: [0xEF, 0xBB, 0xBF]) { start = 3 }
        return i - start
    }

    /// `---` or `...` at the start of a line.
    private func isMarker(_ i: Int) -> Bool {
        guard i == 0 || source[i - 1] == Self.newline || (i == 3 && source[0] == 0xEF), isGap(i + 3) else { return false }
        return source[i...].starts(with: [0x2D, 0x2D, 0x2D]) || source[i...].starts(with: [0x2E, 0x2E, 0x2E])
    }

    private func isDash(_ i: Int) -> Bool { byte(i) == 0x2D && isGap(i + 1) }

    private func unsupported(_ what: String, at offset: Int) -> FormatError {
        FormatError("Kiri can't format \(what) in YAML", at: offset)
    }

    // MARK: Between the parts

    private func skipBlanks() { while isBlank(at) { at += 1 } }

    /// A comment on this line, which must then end.
    private func lineEnd() throws -> YAMLComment? {
        let start = at
        skipBlanks()
        if isLineEnd(at) { return nil }
        guard source[at] == 0x23, at == start ? at == 0 || isGap(at - 1) : true else {
            if source[at] == 0x3A { throw FormatError("There is a colon too many here", at: at) }
            throw FormatError("This text doesn't belong here", at: at)
        }
        return try comment(blankBefore: false)
    }

    private func comment(blankBefore: Bool) throws -> YAMLComment {
        let start = at
        while !isLineEnd(at) { at += 1 }
        var end = at
        while end > start, isBlank(end - 1) { end -= 1 }
        try source[start..<end].refuseIgnore()
        return YAMLComment(range: start..<end, column: column(start), blankBefore: blankBefore)
    }

    /// To the next part, over blanks, line breaks and comments.
    private func gap(inFlow: Bool = false) throws -> (comments: [YAMLComment], blank: Bool) {
        var comments: [YAMLComment] = []
        var newlines = 0
        var hasTab = false
        while at < source.count {
            let c = source[at]
            if c == Self.newline {
                newlines += 1
                hasTab = false
                at += 1
            } else if isBlank(at) {
                if c == 0x09 { hasTab = true }
                at += 1
            } else if c == 0x23 {
                comments.append(try comment(blankBefore: newlines > 1))
                newlines = 0
            } else {
                break
            }
        }
        if hasTab, !inFlow, at < source.count { throw FormatError("YAML doesn't allow a tab in the indentation", at: at) }
        return (comments, newlines > 1)
    }

    // MARK: Documents

    func parse() throws -> [YAMLDocument] {
        var documents: [YAMLDocument] = []
        repeat {
            documents.append(try document(isFirst: documents.isEmpty || documents.last?.hasEnd == true))
        } while at < source.count
        return documents
    }

    private func document(isFirst: Bool) throws -> YAMLDocument {
        var document = YAMLDocument(content: YAMLNode(.empty, start: at))
        var end = at
        var (comments, blank) = try gap()
        // Directives, up to the `---` they need.
        if isFirst, byte(at) == 0x25, column(at) == 0 {
            document.head = comments.map(\.range)
            while byte(at) == 0x25 {
                let line = at
                while !isLineEnd(at) { at += 1 }
                var end = at
                while isBlank(end - 1) { end -= 1 }
                document.head.append(line..<end)
                document.head += try gap().comments.map(\.range)
            }
            guard isMarker(at), source[at] == 0x2D else { throw FormatError("A line with --- belongs after the % lines", at: at) }
            (comments, blank) = ([], false)
        }
        if isMarker(at), source[at] == 0x2D {
            document.head += comments.map(\.range)
            document.hasStart = true
            document.blankBeforeStart = blank
            at += 3
            skipBlanks()
            if isLineEnd(at) || source[at] == 0x23 {
                document.startComment = try lineEnd()
                end = at
                (comments, blank) = try gap()
            } else {
                // `--- text`: only what isn't a list can start there.
                guard !isDash(at), keyEnd(at) == nil else { throw FormatError("A list can't start on the line of ---", at: at) }
                (comments, blank) = ([], false)
            }
        }
        if at < source.count, !isMarker(at) {
            document.before = comments
            document.blankAfterComments = blank
            document.content = try node(parent: -1)
            try refuseHead(of: document.content)
            document.after = try lineEnd()
            end = at
            (comments, _) = try gap()
            guard at >= source.count || isMarker(at) else {
                throw FormatError(column(at) > 0 ? "The indentation of this line fits nothing above it" : "This text doesn't belong here", at: at)
            }
        }
        // Comments before the next `---` are of this document: those after
        // `...` are not.
        document.end = comments
        if isMarker(at), source[at] == 0x2D { at = comments.last?.range.upperBound ?? end }
        if isMarker(at), source[at] == 0x2E {
            document.hasEnd = true
            at += 3
            document.endComment = try lineEnd()
            // (Nothing but blanks left: no document of its own.)
            end = at
            if try gap().comments.isEmpty, at >= source.count { return document }
            at = end
        }
        return document
    }

    // MARK: Nodes

    private var isKeyless: Bool { byte(at) == 0x3F && isGap(at + 1) }

    /// The node that starts here, in a list at column `parent`: right of it,
    /// but for the dashes under a name (`dashesAtParent`).
    private func node(parent: Int, dashesAtParent: Bool = false) throws -> YAMLNode {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { throw FormatError("The lists are nested too deeply to format", at: at) }
        let start = at
        if isDash(at) { return try sequence(parent: parent) }
        if isKeyless { throw unsupported("a key that starts with ?", at: at) }
        if keyEnd(at) != nil { return try mapping(parent: parent) }
        let properties = try properties()
        skipBlanks()
        if !properties.isEmpty, isLineEnd(at) || byte(at) == 0x23 {
            // The node they belong to is on the next lines.
            let end = at
            let head = try lineEnd()
            let (comments, _) = try gap()
            if at < source.count, !isMarker(at), comments.isEmpty,
               column(at) > parent || (dashesAtParent && column(at) == parent && isDash(at)) {
                let node = try node(parent: parent)
                guard node.properties.isEmpty else { throw FormatError("There are two anchors or tags for one value", at: node.start) }
                node.properties = properties
                node.head = head
                return node
            }
            at = end
            return YAMLNode(.empty, properties: properties, start: start)
        }
        let node = try scalar(parent: parent)
        node.properties = properties
        return node
    }

    /// `&anchor` and `!tag`.
    private func properties(inFlow: Bool = false) throws -> [Range<Int>] {
        var found: [Range<Int>] = []
        while byte(at) == 0x26 || byte(at) == 0x21 {
            let start = at
            at = propertyEnd(at, inFlow: inFlow)
            found.append(start..<at)
            guard isGap(at) || (inFlow && isFlowIndicator(at)) else { throw FormatError("A space is missing here", at: at) }
            let end = at
            skipBlanks()
            if byte(at) != 0x26, byte(at) != 0x21 {
                at = end
                break
            }
        }
        return found
    }

    private func propertyEnd(_ start: Int, inFlow: Bool) -> Int {
        var i = start
        if source[start] == 0x21, byte(start + 1) == 0x3C {
            while !isGap(i), source[i] != 0x3E { i += 1 }
            return min(i + 1, source.count)
        }
        while !isGap(i), !(inFlow && isFlowIndicator(i)) { i += 1 }
        return i
    }

    /// Where the colon is if a key and its colon start at `start`, on one
    /// line. (Not for `[ ]` and `{ }`, which are no key that Kiri formats.)
    private func keyEnd(_ start: Int) -> Int? {
        var i = start
        while byte(i) == 0x26 || byte(i) == 0x21 {
            i = propertyEnd(i, inFlow: false)
            while isBlank(i) { i += 1 }
        }
        guard !isLineEnd(i) else { return nil }
        switch source[i] {
        case 0x22, 0x27:
            guard let end = quoteEnd(i), !source[i..<end].contains(Self.newline) else { return nil }
            i = end
        case 0x2A:
            while !isGap(i) { i += 1 }
        case 0x5B, 0x7B, 0x7C, 0x3E, 0x23: return nil
        default:
            i = plainEnd(i, inFlow: false)
        }
        while isBlank(i) { i += 1 }
        return byte(i) == 0x3A && isGap(i + 1) ? i : nil
    }

    /// After the closing quote; nil when there is none.
    private func quoteEnd(_ start: Int) -> Int? {
        let quote = source[start]
        var i = start + 1
        while i < source.count {
            if source[i] == 0x5C, quote == 0x22 {
                i += 2
            } else if source[i] == quote {
                guard quote == 0x27, byte(i + 1) == 0x27 else { return i + 1 }
                i += 2
            } else {
                i += 1
            }
        }
        return nil
    }

    /// The end of what a plain scalar has on this line.
    private func plainEnd(_ start: Int, inFlow: Bool) -> Int {
        var i = start, end = start
        while !isLineEnd(i) {
            let c = source[i]
            if c == 0x23, i > start, isBlank(i - 1) { break }
            if c == 0x3A, isGap(i + 1) || (inFlow && isFlowIndicator(i + 1)) { break }
            if inFlow, isFlowIndicator(i) { break }
            i += 1
            if !isBlank(i - 1) { end = i }
        }
        return end
    }

    // MARK: Lists

    /// The comments on the next lines that belong to what was just read in a
    /// list at `column`: those right of it. The others are read again, by
    /// that list.
    private func comments(rightOf column: Int) throws -> [YAMLComment] {
        let end = at
        let own = try gap().comments.prefix { $0.column > column }
        at = own.last?.range.upperBound ?? end
        return Array(own)
    }

    private func mapping(parent: Int) throws -> YAMLNode {
        let start = at, own = column(at)
        var entries: [YAMLEntry] = []
        var comments: [YAMLComment] = []
        var blank = false
        while true {
            guard let colon = keyEnd(at) else {
                if isKeyless { throw unsupported("a key that starts with ?", at: at) }
                if [0x5B, 0x7B].contains(source[at]) { throw unsupported("a list as a key", at: at) }
                throw FormatError(isDash(at) ? "A - doesn't belong among names" : "A name with a colon belongs here", at: at)
            }
            let keyStart = at
            let properties = try properties()
            skipBlanks()
            let key = at < colon ? try scalar(parent: own, until: colon) : YAMLNode(.empty, start: at)
            key.properties = properties
            guard !key.isEmpty else { throw unsupported("an empty key", at: keyStart) }
            at = colon + 1
            var entry = try value(parent: own, inMapping: true)
            entry.key = key
            entry.before = comments
            entry.blankBefore = comments.first?.blankBefore ?? blank
            entry.blankAfterComments = !comments.isEmpty && blank
            entry.tail = try self.comments(rightOf: own)
            entries.append(entry)

            let end = at
            (comments, blank) = try gap()
            if at < source.count, !isMarker(at) {
                let next = column(at)
                if next == own { continue }
                if next > own { throw FormatError("This line is indented more than the names above it", at: at) }
            }
            at = end
            let last = try self.comments(rightOf: parent)
            return YAMLNode(.mapping(entries, end: last), start: start)
        }
    }

    private func sequence(parent: Int) throws -> YAMLNode {
        let start = at, own = column(at)
        var entries: [YAMLEntry] = []
        var comments: [YAMLComment] = []
        var blank = false
        while true {
            at += 1
            var entry = try value(parent: own, inMapping: false)
            entry.before = comments
            entry.blankBefore = comments.first?.blankBefore ?? blank
            entry.blankAfterComments = !comments.isEmpty && blank
            entry.tail = try self.comments(rightOf: own)
            entries.append(entry)

            let end = at
            (comments, blank) = try gap()
            if at < source.count, !isMarker(at) {
                let next = column(at)
                if next == own, isDash(at) { continue }
                if next > own { throw FormatError("This line is indented more than the list above it", at: at) }
                if next == own, own > parent { throw FormatError("A - is missing here", at: at) }
            }
            at = end
            let last = try self.comments(rightOf: parent)
            return YAMLNode(.sequence(entries, end: last, sharesColumn: own == parent), start: start)
        }
    }

    /// What follows a colon or a dash of a list at column `parent`.
    private func value(parent: Int, inMapping: Bool) throws -> YAMLEntry {
        let start = at
        let isTabbed = source[at...].prefix { $0 == 0x20 || $0 == 0x09 }.contains(0x09)
        skipBlanks()
        if isLineEnd(at) || source[at] == 0x23 {
            var entry = YAMLEntry(value: YAMLNode(.empty, start: at))
            entry.head = try lineEnd()
            let end = at
            let (comments, blank) = try gap()
            let next = at < source.count ? column(at) : 0
            guard at < source.count, !isMarker(at), next > parent || (inMapping && next == parent && isDash(at)) else {
                at = end
                return entry
            }
            let node = try node(parent: parent)
            try refuseHead(of: node)
            entry.value = node
            // Comments before the first entry of a list are that entry's.
            switch node.content {
            case .mapping(var entries, let last) where node.properties.isEmpty:
                entries[0].before = comments
                entries[0].blankAfterComments = !comments.isEmpty && blank
                node.content = .mapping(entries, end: last)
            case .sequence(var entries, let last, let shares) where node.properties.isEmpty:
                entries[0].before = comments
                entries[0].blankAfterComments = !comments.isEmpty && blank
                node.content = .sequence(entries, end: last, sharesColumn: shares)
            default:
                entry.beforeValue = comments
            }
            entry.after = try lineEnd()
            return entry
        }
        if isDash(at) || keyEnd(at) != nil {
            guard !inMapping else { throw FormatError(isDash(at) ? "A list can't start on the line of its name" : "There is a colon too many in this line", at: at) }
            guard !isTabbed else { throw FormatError("YAML doesn't allow a tab in the indentation", at: start) }
        }
        let node = try node(parent: parent, dashesAtParent: inMapping)
        return YAMLEntry(value: node, head: node.head, after: try lineEnd())
    }

    /// There is no place for the comment behind an anchor that is on a line
    /// of its own.
    private func refuseHead(of node: YAMLNode) throws {
        if let head = node.head { throw unsupported("a comment after an anchor or a tag", at: head.range.lowerBound) }
    }

    // MARK: Scalars

    /// - Parameter colon: the end of a key.
    private func scalar(parent: Int, until colon: Int? = nil, inFlow: Bool = false) throws -> YAMLNode {
        let start = at
        switch source[at] {
        case 0x2A:
            while !isGap(at), !(inFlow && isFlowIndicator(at)) { at += 1 }
            return YAMLNode(.alias(start..<at), start: start)
        case 0x22, 0x27:
            guard let end = quoteEnd(at) else { throw FormatError("This text has no closing quote", at: at) }
            at = end
            return YAMLNode(.quoted(quote: source[start], lines: foldedLines((start + 1)..<(end - 1))), start: start)
        case 0x7C, 0x3E:
            guard !inFlow, colon == nil else { break }
            return YAMLNode(.block(try block(parent: parent)), start: start)
        case 0x5B, 0x7B:
            let node = try flow()
            let end = at
            skipBlanks()
            if !inFlow, byte(at) == 0x3A { throw unsupported("a list as a key", at: start) }
            at = end
            return node
        case 0x25 where byte(at + 1) != nil, 0x40, 0x60:
            throw FormatError("Text that starts with \(Character(UnicodeScalar(source[at]))) needs quotes", at: at)
        case 0x5D, 0x7D, 0x2C:
            throw FormatError("This \(Character(UnicodeScalar(source[at]))) doesn't belong here", at: at)
        default: break
        }
        return try plain(parent: parent, isKey: colon != nil, inFlow: inFlow)
    }

    private func plain(parent: Int, isKey: Bool, inFlow: Bool) throws -> YAMLNode {
        let start = at
        at = plainEnd(at, inFlow: inFlow)
        guard at > start else { throw FormatError("A value belongs here", at: start) }
        var lines = [start..<at]
        while !isKey {
            // The next line that isn't blank goes on with it if it is
            // indented and no comment.
            var i = at
            while isBlank(i) { i += 1 }
            guard i < source.count, source[i] == Self.newline else { break }
            var newlines = 0
            while i < source.count, source[i] == Self.newline || isBlank(i) {
                if source[i] == Self.newline { newlines += 1 }
                i += 1
            }
            guard i < source.count, !isMarker(i), source[i] != 0x23 else { break }
            if inFlow {
                guard !isFlowIndicator(i), source[i] != 0x3A || !isGap(i + 1) else { break }
            } else {
                guard column(i) > parent else { break }
                if keyEnd(i) != nil {
                    throw FormatError("This line is indented more than the line above it, which has a value already", at: i)
                }
            }
            lines += repeatElement(i..<i, count: newlines - 1)
            at = plainEnd(i, inFlow: inFlow)
            guard at > i else { throw FormatError("This text doesn't belong here", at: i) }
            lines.append(i..<at)
        }
        return YAMLNode(.plain(lines), start: start)
    }

    /// The lines of a quoted text without the blanks around them, which
    /// don't count. (Those at its very start and end do.)
    private func foldedLines(_ range: Range<Int>) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = range.lowerBound
        for i in range.lowerBound...range.upperBound where i == range.upperBound || source[i] == Self.newline {
            var line = start..<i
            if !lines.isEmpty { while line.lowerBound < line.upperBound, isBlank(line.lowerBound) { line = (line.lowerBound + 1)..<line.upperBound } }
            if i < range.upperBound {
                while line.lowerBound < line.upperBound, isBlank(line.upperBound - 1) { line = line.lowerBound..<(line.upperBound - 1) }
                // A blank behind a backslash is one of the text.
                if line.upperBound < i, source[line].reversed().prefix(while: { $0 == 0x5C }).count % 2 == 1 {
                    line = line.lowerBound..<(line.upperBound + 1)
                }
            }
            lines.append(line)
            start = i + 1
        }
        return lines
    }

    private func block(parent: Int) throws -> YAMLBlock {
        var block = YAMLBlock(isFolded: source[at] == 0x3E, hasIndicator: false, lines: [])
        at += 1
        var given: Int?
        while let c = byte(at), !isGap(at) {
            if c == 0x2B || c == 0x2D, block.chomping == nil {
                block.chomping = c
            } else if (0x31...0x39).contains(c), given == nil {
                given = Int(c - 0x30)
            } else {
                throw FormatError("This doesn't belong after | or >", at: at)
            }
            at += 1
        }
        block.hasIndicator = given != nil
        block.comment = try lineEnd()
        var indent = given.map { max(parent, 0) + $0 }
        var end = at
        // Lines with something in them so far, and with the blank ones after.
        var lines: [Range<Int>] = [], written = 0
        while at < source.count {
            let start = at + 1
            var i = start
            while byte(i) == 0x20 { i += 1 }
            var lineEnd = i
            while !isLineEnd(lineEnd) { lineEnd += 1 }
            let isEmpty = i == lineEnd || (source[i] == 0x0D && i + 1 == lineEnd)
            if !isEmpty {
                let own = i - start
                if indent == nil {
                    guard own > parent else { break }
                    indent = own
                }
                guard let indent, own >= indent, !(indent == 0 && isMarker(start)) else { break }
            }
            lines.append(min(start + (indent ?? .max >> 1), lineEnd)..<lineEnd)
            at = lineEnd
            // Blanks beyond the indentation are text too.
            if lines.last?.isEmpty == false {
                written = lines.count
                end = at
            }
        }
        if source.last == Self.newline, at == source.count, lines.count > written, lines.last?.isEmpty == true {
            // What follows the last line break is no line.
            lines.removeLast()
        }
        if block.chomping == 0x2B {
            end = at
        } else {
            lines.removeLast(lines.count - written)
        }
        at = end
        block.lines = lines
        return block
    }

    // MARK: { } and [ ]

    private func flow() throws -> YAMLNode {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { throw FormatError("The lists are nested too deeply to format", at: at) }
        let start = at
        let isMapping = source[at] == 0x7B
        let close: UInt8 = isMapping ? 0x7D : 0x5D
        if isMapping, byte(at + 1) == 0x7B || byte(at + 1) == 0x25 {
            throw FormatError("This is a template, and Kiri can't format its {\(Character(UnicodeScalar(source[at + 1])))", at: at)
        }
        at += 1
        var entries: [YAMLEntry] = []
        var hasComma = true
        while true {
            var (comments, blank) = try gap(inFlow: true)
            guard at < source.count, !isMarker(at) else { throw FormatError("This \(isMapping ? "{ has no }" : "[ has no ]")", at: start) }
            // A comment behind the last entry's comma is that entry's.
            if let first = comments.first, !entries.isEmpty, entries[entries.count - 1].after == nil,
               !source[entries[entries.count - 1].value.start..<first.range.lowerBound].contains(Self.newline) {
                entries[entries.count - 1].after = comments.removeFirst()
            }
            if source[at] == close {
                at += 1
                return YAMLNode(.flow(isMapping: isMapping, entries, end: comments), start: start)
            }
            guard hasComma else { throw FormatError("A comma is missing before this", at: at) }
            if isKeyless { throw unsupported("a key that starts with ?", at: at) }
            var entry = try flowEntry()
            entry.before = comments
            entry.blankBefore = !entries.isEmpty && (comments.first?.blankBefore ?? blank)
            entries.append(entry)
            let end = at
            let more = try gap(inFlow: true).comments
            hasComma = byte(at) == 0x2C
            if hasComma {
                guard more.isEmpty else { throw unsupported("a comment before a comma", at: at) }
                at += 1
            } else {
                at = end
            }
            blank = false
        }
    }

    private func flowEntry() throws -> YAMLEntry {
        guard byte(at) != 0x3A || !(isGap(at + 1) || isFlowIndicator(at + 1)) else { throw unsupported("an empty key", at: at) }
        let first = try flowNode()
        let end = at
        let isKeyJSON: Bool = switch first.content {
        case .quoted, .flow: true
        default: false
        }
        let comments = try gap(inFlow: true).comments
        guard byte(at) == 0x3A, isKeyJSON || isGap(at + 1) || isFlowIndicator(at + 1) else {
            at = end
            return YAMLEntry(hasColon: false, value: first)
        }
        guard comments.isEmpty, !source[first.start..<at].contains(Self.newline) else {
            throw unsupported("a key over several lines", at: first.start)
        }
        if case .flow = first.content { throw unsupported("a list as a key", at: first.start) }
        at += 1
        let afterColon = at
        guard try gap(inFlow: true).comments.isEmpty else { throw unsupported("a comment before a value in { }", at: at) }
        guard at < source.count, source[at] != 0x2C, source[at] != 0x7D, source[at] != 0x5D else {
            at = afterColon
            return YAMLEntry(key: first, value: YAMLNode(.empty, start: afterColon))
        }
        return YAMLEntry(key: first, value: try flowNode())
    }

    private func flowNode() throws -> YAMLNode {
        let start = at
        let properties = try properties(inFlow: true)
        let end = at
        guard try gap(inFlow: true).comments.isEmpty, at < source.count else { throw FormatError("A value belongs here", at: start) }
        if !properties.isEmpty, [0x2C, 0x5D, 0x7D].contains(source[at]) || (source[at] == 0x3A && isGap(at + 1)) {
            at = end
            return YAMLNode(.empty, properties: properties, start: start)
        }
        let node = try scalar(parent: -1, inFlow: true)
        // Over several lines it is written on one, which a blank line in it
        // or a backslash at a line's end doesn't allow.
        if case .plain(let lines) = node.content, lines.contains(where: \.isEmpty) { throw unsupported("text with an empty line in a list", at: start) }
        if case .quoted(_, let lines) = node.content, lines.count > 1 {
            guard !lines.contains(where: \.isEmpty), !lines.dropLast().contains(where: { source[$0].last == 0x5C }) else {
                throw unsupported("text over these lines in a list", at: start)
            }
        }
        return YAMLNode(node.content, properties: properties, start: start)
    }
}
