import Foundation

/// Lines that can be folded: `line` stays in sight, and the lines after it
/// up to and including `last` go. The line with the closing bracket or tag
/// is not one of them.
public struct FoldRegion: Hashable, Sendable {
    /// The 0-based line that stays.
    public let line: Int
    /// The last line that goes, always below `line`.
    public internal(set) var last: Int

    public init(line: Int, last: Int) {
        self.line = line
        self.last = last
    }

    public var hiddenLines: Int { last - line }
}

/// What makes the parts of a format that can be folded.
public enum FoldStyle: Sendable, Hashable {
    /// Objects and arrays: JSON, with the comments and quotes of JSONC and JSON5.
    case json
    /// Blocks, objects, lists and heredocs: Terraform, OpenTofu, HCL.
    case hcl
    /// Lines that are further in than the line above them.
    case yaml
    /// Tables, and arrays on several lines.
    case toml
    /// Sections.
    case ini
    /// Elements and comments.
    case xml
}

extension Language {
    /// How the format folds, or nil for one that doesn't: folding is for
    /// data files.
    public var folding: FoldStyle? {
        switch self {
        case .json: .json
        case .yaml: .yaml
        case .toml: .toml
        case .ini: .ini
        case .xml: .xml
        case .terraform, .openTofu, .hcl: .hcl
        default: nil
        }
    }
}

extension FoldRegion {
    /// The parts of `text` that can be folded, from top to bottom: at most
    /// one for each line, the one that takes the most lines. It reads the
    /// text once and needs no valid file: what doesn't match is skipped.
    /// Empty when the task is cancelled.
    public static func find(in text: NSString, style: FoldStyle) -> [FoldRegion] {
        guard text.length > 0 else { return [] }
        return withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(text.length, FoldScanner.piece)) { piece in
            guard let characters = piece.baseAddress else { return [] }
            var scanner = FoldScanner(text: text, characters: characters)
            switch style {
            case .json: scanner.scanBrackets(FoldScanner.Rules(slashComments: true, singleQuotes: .escaped))
            case .hcl: scanner.scanBrackets(FoldScanner.Rules(slashComments: true, hashComments: true, heredocs: true))
            case .toml:
                scanner.scanBrackets(FoldScanner.Rules(hashComments: true, singleQuotes: .literal, tripleQuotes: true, sections: true))
            case .ini: scanner.scanSections()
            case .yaml: scanner.scanIndentation()
            case .xml: scanner.scanTags()
            }
            return scanner.isCancelled || scanner.isTooDeep ? [] : scanner.regions.filter { $0.last > $0.line }
        }
    }

    /// What the Fold command folds with the caret on `line`: the region that
    /// starts there, or else the smallest one around the line. One that is
    /// folded already gives way to the one around it.
    public static func toFold(at line: Int, in regions: [FoldRegion], isFolded: (FoldRegion) -> Bool) -> FoldRegion? {
        var low = 0, high = regions.count
        while low < high {
            let middle = (low + high) / 2
            if regions[middle].line <= line { low = middle + 1 } else { high = middle }
        }
        return regions[..<low].last { $0.last >= line && !isFolded($0) }
    }

    /// The region that starts on `line`.
    public static func starting(on line: Int, in regions: [FoldRegion]) -> FoldRegion? {
        var low = 0, high = regions.count
        while low < high {
            let middle = (low + high) / 2
            if regions[middle].line < line { low = middle + 1 } else { high = middle }
        }
        return low < regions.count && regions[low].line == line ? regions[low] : nil
    }

    /// What Fold All folds: every region, but not one that has all the
    /// others in it, such as the outermost object of a JSON file. Folding
    /// that too would leave nothing to look at.
    public static func toFoldAll(in regions: [FoldRegion]) -> ArraySlice<FoldRegion> {
        guard let bottom = regions.last else { return [] }
        var first = 0
        while first + 1 < regions.count, bottom.line <= regions[first].last { first += 1 }
        return regions[first...]
    }
}

/// Reads a text from start to end for `FoldRegion.find`.
struct FoldScanner {
    /// How much of the text is copied out of it at a time (UTF-16 units).
    static let piece = 1 << 16
    /// Nested deeper than this, a file is no data to look through.
    static let deepest = 100_000
    /// How far up an opening bracket or tag is looked for when the closing
    /// one doesn't match the last.
    static let reach = 1000

    struct Rules {
        enum Quotes { case none, escaped, literal }
        var slashComments = false
        var hashComments = false
        var singleQuotes = Quotes.none
        /// `"""` and `'''` go on over several lines.
        var tripleQuotes = false
        var heredocs = false
        /// A line that starts with `[` outside of brackets is a header.
        var sections = false
    }

    private let text: NSString
    private let length: Int
    private let characters: UnsafeMutablePointer<unichar>
    /// The part of the text that is in `characters`.
    private var pieceStart = 0
    private var pieceEnd = 0
    /// Where the scan is.
    private var at = 0
    private var line = 0
    private(set) var isCancelled = false
    private(set) var isTooDeep = false
    private(set) var regions: [FoldRegion] = []
    /// What is open: the index in `regions`, and what closes it.
    private var open: [(region: Int, key: Int)] = []

    init(text: NSString, characters: UnsafeMutablePointer<unichar>) {
        self.text = text
        self.characters = characters
        length = text.length
    }

    /// The character at `offset`, 0 past the end. Offsets are read upward,
    /// and only a few back.
    @inline(__always) private mutating func unit(_ offset: Int) -> unichar {
        if offset < pieceEnd, offset >= pieceStart { return characters[offset - pieceStart] }
        return load(offset)
    }

    private mutating func load(_ offset: Int) -> unichar {
        guard offset < length else { return 0 }
        if Task.isCancelled {
            // (The scan ends here, as at the end of the text.)
            isCancelled = true
            at = length
            return 0
        }
        pieceStart = offset
        pieceEnd = min(length, offset + min(length, Self.piece))
        text.getCharacters(characters, range: NSRange(location: pieceStart, length: pieceEnd - pieceStart))
        return characters[0]
    }

    // MARK: What is open

    /// Something that can fold starts on this line. (Regions that start on
    /// one line share an entry, which the longest of them gets.)
    private mutating func startRegion() -> Int {
        if let last = regions.last, last.line == line { return regions.count - 1 }
        regions.append(FoldRegion(line: line, last: line))
        return regions.count - 1
    }

    private mutating func endRegion(_ region: Int, last: Int) {
        if last > regions[region].last { regions[region].last = last }
    }

    private mutating func push(_ key: Int) {
        guard open.count < Self.deepest else {
            isTooDeep = true
            at = length
            return
        }
        open.append((startRegion(), key))
    }

    /// The closing part for `key`. What was opened since and never closed
    /// is left out; without an opening part, nothing happens.
    private mutating func pop(_ key: Int) {
        guard let match = open.suffix(Self.reach).lastIndex(where: { $0.key == key }) else { return }
        endRegion(open[match].region, last: line - 1)
        open.removeSubrange(match...)
    }

    // MARK: Moving

    /// To the end of the line, before its newline.
    private mutating func skipLine() {
        while at < length, unit(at) != Self.newline { at += 1 }
    }

    /// Past the next `end`, counting lines.
    private mutating func skip(past end: [unichar]) {
        while at < length {
            let c = unit(at)
            if c == end[0], matches(end, at: at) {
                at += end.count
                return
            }
            if c == Self.newline { line += 1 }
            at += 1
        }
    }

    private mutating func matches(_ word: [unichar], at offset: Int) -> Bool {
        for (i, c) in word.enumerated() where unit(offset + i) != c { return false }
        return true
    }

    private static let newline: unichar = 0x0A, space: unichar = 0x20, tab: unichar = 0x09
    private static let quote: unichar = 0x22, apostrophe: unichar = 0x27, backslash: unichar = 0x5C
    private static let slash: unichar = 0x2F, star: unichar = 0x2A, hash: unichar = 0x23, semicolon: unichar = 0x3B
    private static let less: unichar = 0x3C, greater: unichar = 0x3E, dash: unichar = 0x2D, dot: unichar = 0x2E
    private static let bang: unichar = 0x21, question: unichar = 0x3F
    private static let openSquare: unichar = 0x5B, closeSquare: unichar = 0x5D
    private static let openCurly: unichar = 0x7B, closeCurly: unichar = 0x7D
    private static func units(_ word: String) -> [unichar] { Array(word.utf16) }

    // MARK: Brackets

    mutating func scanBrackets(_ rules: Rules) {
        /// The line of the last header, and the last line with something
        /// other than a comment on it.
        var section: Int?
        var content = -1
        var isLineStart = true
        while at < length {
            let c = unit(at)
            if c == Self.newline {
                line += 1
                at += 1
                isLineStart = true
                continue
            }
            if c == Self.space || c == Self.tab {
                at += 1
                continue
            }
            if skipComment(c, rules) { continue }
            if rules.sections, isLineStart, c == Self.openSquare, open.isEmpty {
                if let section { endRegion(section, last: content) }
                section = startRegion()
                content = line
                skipLine()
                continue
            }
            isLineStart = false
            content = line
            switch c {
            case Self.openCurly: push(Int(Self.closeCurly)); at += 1
            case Self.openSquare: push(Int(Self.closeSquare)); at += 1
            case Self.closeCurly, Self.closeSquare: pop(Int(c)); at += 1
            case Self.quote: skipString(c, escapes: true, triple: rules.tripleQuotes)
            case Self.apostrophe where rules.singleQuotes != .none:
                skipString(c, escapes: rules.singleQuotes == .escaped, triple: rules.tripleQuotes)
            case Self.less where rules.heredocs && unit(at + 1) == Self.less: skipHeredoc()
            default: at += 1
            }
            content = line
        }
        if let section { endRegion(section, last: content) }
    }

    private mutating func skipComment(_ c: unichar, _ rules: Rules) -> Bool {
        if c == Self.hash, rules.hashComments {
            skipLine()
            return true
        }
        guard c == Self.slash, rules.slashComments else { return false }
        let next = unit(at + 1)
        if next == Self.slash {
            skipLine()
            return true
        }
        guard next == Self.star else { return false }
        let region = startRegion()
        at += 2
        skip(past: [Self.star, Self.slash])
        endRegion(region, last: line - 1)
        return true
    }

    /// Past a string. One without its closing quote ends with the line, so
    /// that a quote being typed doesn't change the rest of the file.
    private mutating func skipString(_ quote: unichar, escapes: Bool, triple: Bool) {
        if triple, unit(at + 1) == quote, unit(at + 2) == quote {
            let region = startRegion()
            at += 3
            skip(past: [quote, quote, quote])
            endRegion(region, last: line - 1)
            return
        }
        at += 1
        while at < length {
            let c = unit(at)
            if c == Self.newline { return }
            at += 1
            if c == quote { return }
            if escapes, c == Self.backslash, unit(at) != Self.newline { at += 1 }
        }
    }

    /// Past `<<EOF` or `<<-EOF` and its lines.
    private mutating func skipHeredoc() {
        let region = startRegion()
        at += 2
        if unit(at) == Self.dash { at += 1 }
        var word: [unichar] = []
        while at < length, Self.isWord(unit(at)), word.count < 100 {
            word.append(unit(at))
            at += 1
        }
        guard !word.isEmpty else { return }
        skipLine()
        while at < length {
            // At the newline before the next line.
            at += 1
            line += 1
            while unit(at) == Self.space || unit(at) == Self.tab { at += 1 }
            if matches(word, at: at), !Self.isWord(unit(at + word.count)) {
                at += word.count
                endRegion(region, last: line - 1)
                return
            }
            skipLine()
        }
    }

    private static func isWord(_ c: unichar) -> Bool {
        (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F || c == dash
    }

    // MARK: Sections

    /// `[section]` and the lines up to the next one.
    mutating func scanSections() {
        var section: Int?
        var content = 0
        while at < length {
            while unit(at) == Self.space || unit(at) == Self.tab { at += 1 }
            let c = unit(at)
            if c == Self.openSquare {
                if let section { endRegion(section, last: content) }
                section = startRegion()
            }
            if at < length, c != Self.newline, c != Self.hash, c != Self.semicolon { content = line }
            skipLine()
            at += 1
            line += 1
        }
        if let section { endRegion(section, last: content) }
    }

    // MARK: Indentation

    /// Each line with the lines below it that are further in. The items of
    /// a list are in the key above them also when they are not further in,
    /// as YAML has it.
    mutating func scanIndentation() {
        /// The last line that isn't blank or a comment.
        var content = 0
        /// The comments since then: one belongs to what it is further in than.
        var comments: [(line: Int, level: Int)] = []
        while at < length {
            let start = at
            while unit(at) == Self.space || unit(at) == Self.tab { at += 1 }
            let c = unit(at), indent = at - start
            if at < length, c != Self.newline {
                let next = unit(at + 1)
                let isMarker = indent == 0 && isDocumentMarker()
                let isItem = c == Self.dash && (next == Self.space || next == Self.newline || at + 1 == length)
                let level = isMarker ? -1 : 2 * indent + (isItem ? 1 : 0)
                if c == Self.hash {
                    comments.append((line, level))
                } else {
                    closeIndented(to: level, content: content, comments: comments)
                    comments.removeAll(keepingCapacity: true)
                    content = line
                    if !isMarker { push(level) }
                }
            }
            skipLine()
            at += 1
            line += 1
        }
        closeIndented(to: -1, content: content, comments: comments)
    }

    /// Ends what is open at `level` or further in.
    private mutating func closeIndented(to level: Int, content: Int, comments: [(line: Int, level: Int)]) {
        var last = content, next = 0
        while let top = open.last, top.key >= level {
            while next < comments.count, comments[next].level > top.key {
                last = comments[next].line
                next += 1
            }
            open.removeLast()
            if last > regions[top.region].line {
                endRegion(top.region, last: last)
            } else {
                // (Most lines of a file have nothing below them. No line is
                // after this one, so it is the last entry.)
                regions.removeLast()
            }
        }
    }

    /// `---` and `...` part the documents of a file.
    private mutating func isDocumentMarker() -> Bool {
        let c = unit(at)
        guard c == Self.dash || c == Self.dot, unit(at + 1) == c, unit(at + 2) == c else { return false }
        let after = unit(at + 3)
        return at + 3 >= length || after == Self.space || after == Self.newline || after == Self.tab
    }

    // MARK: Tags

    private static let commentStart = units("!--"), commentEnd = units("-->")
    private static let dataStart = units("![CDATA["), dataEnd = units("]]>"), instructionEnd = units("?>")

    mutating func scanTags() {
        while at < length {
            let c = unit(at)
            at += 1
            if c == Self.newline { line += 1 }
            guard c == Self.less else { continue }
            switch unit(at) {
            case Self.bang:
                if matches(Self.commentStart, at: at) {
                    let region = startRegion()
                    at += Self.commentStart.count
                    skip(past: Self.commentEnd)
                    endRegion(region, last: line - 1)
                } else if matches(Self.dataStart, at: at) {
                    skip(past: Self.dataEnd)
                } else {
                    skipDeclaration()
                }
            case Self.question: skip(past: Self.instructionEnd)
            case Self.slash:
                at += 1
                pop(name())
            case let c where c > 0x3F || c == 0x3A:
                // (The element starts on this line, however long its tag is.)
                push(name())
                skipAttributes()
            default: break
            }
        }
    }

    /// The name at the scan, as a number to compare it by.
    private mutating func name() -> Int {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        while at < length {
            let c = unit(at)
            if c <= Self.space || c == Self.greater || c == Self.slash || c == Self.less { break }
            hash = (hash ^ UInt64(c)) &* 0x100_0000_01B3
            at += 1
        }
        return Int(truncatingIfNeeded: hash)
    }

    /// To the end of a start tag. One that closes itself is not open.
    private mutating func skipAttributes() {
        var quote: unichar = 0
        while at < length {
            let c = unit(at)
            // No value has a "<" in it: the tag is not finished.
            if c == Self.less { return }
            at += 1
            if c == Self.newline { line += 1 }
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if c == Self.quote || c == Self.apostrophe {
                quote = c
            } else if c == Self.greater {
                if unit(at - 2) == Self.slash { open.removeLast() }
                return
            }
        }
    }

    /// Past `<!DOCTYPE …>` with what it has in square brackets.
    private mutating func skipDeclaration() {
        var depth = 0
        while at < length {
            let c = unit(at)
            at += 1
            switch c {
            case Self.newline: line += 1
            case Self.openSquare: depth += 1
            case Self.closeSquare: depth -= 1
            case Self.greater where depth <= 0: return
            default: break
            }
        }
    }
}
