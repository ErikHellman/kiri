import Foundation

/// What `.editorconfig` files (https://editorconfig.org) say about a file:
/// the one in its folder and those in the folders over it, up to one that
/// says `root = true`. Kiri takes the indentation from them, and for Format
/// Document (`FormatRules`) the width and the line breaks.
///
/// The files come with folders from anywhere, so reading one has limits,
/// and matching a pattern takes time in proportion to it and to the path,
/// whatever the pattern is.
public enum EditorConfig {
    /// `indent_style` and `indent_size` (or `tab_width`), where given.
    public struct Indent: Equatable, Sendable {
        public enum Style: String, Sendable { case tab, space }
        public var style: Style?
        /// 1 to `IndentStyle.widest`.
        public var size: Int?

        public init(style: Style? = nil, size: Int? = nil) {
            self.style = style
            self.size = size
        }
    }

    static let fileName = ".editorconfig"
    /// A larger file is not read, and a longer pattern matches nothing.
    static let largestFile = 131_072
    static let longestPattern = 1024

    /// What the files on disk say about `file`. (It reads them: not for the
    /// main thread.)
    public static func indent(for file: URL) -> Indent {
        indent(for: file.standardizedFileURL.path, read: text(at:))
    }

    /// The text of a configuration file, if it is one: not a large file, and
    /// not a pipe, where reading would wait forever.
    static func text(at path: String) -> String? {
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, size <= largestFile,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The same with `read` giving the text of the file at a path.
    static func indent(for path: String, read: (String) -> String?) -> Indent {
        indent(properties(for: path, read: read))
    }

    /// All that the files say about the file at `path`, of what Kiri reads.
    static func properties(for path: String, read: (String) -> String?) -> [String: String] {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return [:] }
        // From the file's folder up. What is nearer wins.
        var found: [[String: String]] = []
        for depth in stride(from: parts.count - 1, through: 0, by: -1) {
            let folder = "/" + parts[..<depth].map { $0 + "/" }.joined()
            guard let text = read(folder + fileName) else { continue }
            let (properties, isRoot) = properties(in: text, for: parts[depth...].joined(separator: "/"))
            found.append(properties)
            if isRoot { break }
        }
        return found.reversed().reduce(into: [:]) { $0.merge($1) { _, nearer in nearer } }
    }

    static func indent(_ properties: [String: String]) -> Indent {
        let size = properties["indent_size"] == "tab" ? properties["tab_width"] : properties["indent_size"]
        return Indent(style: properties["indent_style"].flatMap { Indent.Style(rawValue: $0) },
                      size: size.flatMap { Int($0) }.flatMap { $0 > 0 ? min($0, IndentStyle.widest) : nil })
    }

    /// What Kiri reads.
    private static let known: Set = ["indent_style", "indent_size", "tab_width", "max_line_length", "insert_final_newline", "end_of_line"]

    /// The properties one file has for `path` (from the file's folder), and
    /// whether it is the last to be asked.
    static func properties(in text: String, for path: String) -> (properties: [String: String], isRoot: Bool) {
        let path = Array(path)
        var properties: [String: String] = [:]
        var isRoot = false
        /// Before the first section only `root` counts.
        var applies: Bool?
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            guard let first = line.first, first != "#", first != ";" else { continue }
            if first == "[", line.last == "]" {
                applies = Pattern(String(line.dropFirst().dropLast())).matches(path)
                continue
            }
            guard applies != false, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            // (A comment after the value: not in the standard, but in use.)
            let value = (line[line.index(after: equals)...].split(whereSeparator: { "#;".contains($0) }).first.map(String.init) ?? "")
                .trimmingCharacters(in: .whitespaces).lowercased()
            if applies == nil {
                if key == "root" { isRoot = value == "true" }
            } else if known.contains(key) {
                // (`unset` is no style and no number: as if it weren't there.)
                properties[key] = value
            }
        }
        return (properties, isRoot)
    }

    /// The name of a section: `*.swift`, `{Makefile,*.mk}`, `src/**.js`.
    struct Pattern {
        private indirect enum Part {
            case character(Character)
            /// `?`
            case any
            /// `*`: not over a `/`; `**` over them too.
            case run(overFolders: Bool)
            case oneOf([ClosedRange<Character>], not: Bool)
            case either([[Part]])
            /// `{1..12}`
            case number(ClosedRange<Int>)

            /// Whether it is that one character.
            func takes(_ c: Character) -> Bool {
                switch self {
                case .character(let own): c == own
                case .any: c != "/"
                case .oneOf(let ranges, let not): c != "/" && ranges.contains { $0.contains(c) } != not
                case .run, .either, .number: false
                }
            }
        }

        /// Nil for a pattern that is too long.
        private let parts: [Part]?

        init(_ pattern: String) {
            var pattern = Array(pattern)
            guard pattern.count <= EditorConfig.longestPattern else { parts = nil; return }
            // Without a / the name counts, in any folder.
            let anywhere = !pattern.contains("/")
            if pattern.first == "/" { pattern.removeFirst() }
            parts = (anywhere ? [Self.anyFolders] : []) + Self.parse(pattern[...], depth: 0)
        }

        /// Nothing, or some folders with the / after them.
        private static let anyFolders = Part.either([[], [.run(overFolders: true), .character("/")]])

        /// Braces in braces beyond this are plain characters.
        private static let deepest = 16

        private static func parse(_ text: ArraySlice<Character>, depth: Int) -> [Part] {
            var parts: [Part] = []
            var i = text.startIndex
            while i < text.endIndex {
                let c = text[i]
                let rest = text[(i + 1)...]
                i += 1
                switch c {
                case "\\":
                    parts.append(.character(rest.first ?? c))
                    i = min(i + 1, text.endIndex)
                case "?":
                    parts.append(.any)
                case "*":
                    guard rest.first == "*" else { parts.append(.run(overFolders: false)); continue }
                    i += 1
                    // `a/**/b` is `a/b` too.
                    if i < text.endIndex, text[i] == "/", text[..<(i - 2)].last ?? "/" == "/" {
                        parts.append(anyFolders)
                        i += 1
                    } else {
                        parts.append(.run(overFolders: true))
                    }
                case "[":
                    if let end = rest.firstIndex(of: "]"), !rest[..<end].contains("/"), let set = set(rest[..<end]) {
                        parts.append(set)
                        i = end + 1
                    } else {
                        parts.append(.character(c))
                    }
                case "{":
                    if depth < deepest, let (choice, end) = braces(rest, depth: depth) {
                        parts.append(choice)
                        i = end
                    } else {
                        parts.append(.character(c))
                    }
                default:
                    parts.append(.character(c))
                }
            }
            return parts
        }

        /// `abc`, `a-z`, `!abc`: what stands in brackets.
        private static func set(_ text: ArraySlice<Character>) -> Part? {
            let not = text.first == "!"
            var text = not ? text.dropFirst() : text
            var ranges: [ClosedRange<Character>] = []
            while let from = text.popFirst() {
                if text.count >= 2, text.first == "-", let to = text.dropFirst().first, from <= to {
                    ranges.append(from...to)
                    text = text.dropFirst(2)
                } else {
                    ranges.append(from...from)
                }
            }
            return ranges.isEmpty ? nil : .oneOf(ranges, not: not)
        }

        /// `a,b}` or `1..9}`, and where it ends. Nil for braces that have
        /// neither, or no end: they are plain characters.
        private static func braces(_ text: ArraySlice<Character>, depth: Int) -> (Part, end: Int)? {
            var open = 0
            var choices: [ArraySlice<Character>] = []
            var start = text.startIndex
            var i = text.startIndex
            while i < text.endIndex {
                switch text[i] {
                case "\\": i += 1
                case "{": open += 1
                case "," where open == 0:
                    choices.append(text[start..<i])
                    start = i + 1
                case "}" where open > 0: open -= 1
                case "}":
                    let last = text[start..<i]
                    if !choices.isEmpty { return (.either((choices + [last]).map { parse($0, depth: depth + 1) }), i + 1) }
                    let ends = String(last).components(separatedBy: "..").map { Int($0) }
                    guard ends.count == 2, let a = ends[0], let b = ends[1] else { return nil }
                    return (.number(min(a, b)...max(a, b)), i + 1)
                default: break
                }
                i += 1
            }
            return nil
        }

        func matches(_ path: [Character]) -> Bool {
            guard let parts else { return false }
            var start = [Bool](repeating: false, count: path.count + 1)
            start[0] = true
            return Self.follow(parts, from: start, in: path)[path.count]
        }

        /// The places in `path` that `parts` can lead to from the places
        /// `from`: all of them at once, so no pattern makes it try the same
        /// thing twice.
        private static func follow(_ parts: [Part], from: [Bool], in path: [Character]) -> [Bool] {
            var places = from
            for part in parts {
                guard places.contains(true) else { return places }
                var next = [Bool](repeating: false, count: places.count)
                switch part {
                case .run(let overFolders):
                    var running = false
                    for i in places.indices {
                        running = running || places[i]
                        next[i] = running
                        if !overFolders, i < path.count, path[i] == "/" { running = false }
                    }
                case .either(let choices):
                    for choice in choices {
                        for (i, reached) in follow(choice, from: places, in: path).enumerated() where reached { next[i] = true }
                    }
                case .number(let range):
                    for i in path.indices where places[i] {
                        var end = path[i] == "-" || path[i] == "+" ? i + 1 : i
                        // (No number of more digits is an `Int`.)
                        while end < path.count, end - i < 20, path[end].isASCII, path[end].isNumber {
                            end += 1
                            if let number = Int(String(path[i..<end])), range.contains(number) { next[end] = true }
                        }
                    }
                case .character, .any, .oneOf:
                    for i in path.indices where places[i] && part.takes(path[i]) { next[i + 1] = true }
                }
                places = next
            }
            return places
        }
    }
}
