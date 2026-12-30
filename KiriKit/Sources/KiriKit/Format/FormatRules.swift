import Foundation

/// The formatting rules of the folder that a file is in: what its
/// `.editorconfig` files and its Prettier configuration say.
///
/// Where both say something Prettier's counts, as in Prettier itself. The
/// files come with folders from anywhere, so Kiri only reads values from
/// them: a configuration that is a program (`prettier.config.js`) is never
/// run. It still says that the folder uses Prettier, so its layout is used,
/// with the usual values.
public struct FormatRules: Equatable, Sendable {
    /// What .editorconfig says.
    public var indent = EditorConfig.Indent()
    var width: Int?
    var finalNewline: Bool?
    var lineEnding: LineEnding?
    var prettier: PrettierConfig?

    public init() {}

    /// What `max_line_length = off` stands for.
    static let anyWidth = 1 << 40

    /// The rules for `file`, which need not be there. (It reads the disk:
    /// not for the main thread.)
    public init(for file: URL) {
        self.init(for: file.standardizedFileURL.path, read: EditorConfig.text(at:), exists: FileManager.default.fileExists(atPath:))
    }

    /// The same with the disk given.
    init(for path: String, read: (String) -> String?, exists: (String) -> Bool) {
        let properties = EditorConfig.properties(for: path, read: read)
        indent = EditorConfig.indent(properties)
        if let length = properties["max_line_length"] {
            width = length == "off" ? Self.anyWidth : Int(length).flatMap { $0 > 0 ? $0 : nil }
        }
        finalNewline = properties["insert_final_newline"].flatMap { Bool($0) }
        lineEnding = properties["end_of_line"].flatMap { LineEnding(rawValue: $0) }
        prettier = PrettierConfig.find(for: path, read: read, exists: exists)
    }

    /// How to format a text in `language` whose indentation is `indentation`.
    public func options(for language: Language, indentation: Indentation) -> FormatOptions {
        var indentation = indentation
        indentation.config = indent
        var options = FormatOptions(indent: indentation.style)
        options.width = prettier?.width ?? width ?? options.width
        options.tabWidth = prettier?.tabWidth ?? indent.size
        options.finalNewline = finalNewline
        options.lineEnding = prettier?.lineEnding ?? lineEnding
        if let prettier {
            options.prettier = prettier.style
            options.finalNewline = true
            if indentation.picked == nil, prettier.isReadable {
                let width = prettier.tabWidth ?? indent.size ?? 2
                options.tabWidth = width
                options.indent = prettier.usesTabs ?? (indent.style == .tab) ? .tabs : .spaces(min(width, IndentStyle.widest))
            }
        }
        // `max_line_length` also asks for lines of that length in a text.
        // Prettier's `printWidth` alone doesn't: by default it leaves them.
        if let wrap = prettier?.proseWrap {
            options.proseWrap = wrap
        } else if let width {
            options.proseWrap = width == Self.anyWidth ? .preserve : .always
            if language.id == Language.markdown.id { options.width = width }
        }
        if language.id == Language.yaml.id, options.indent == .tabs {
            // YAML has no tabs. (Prettier uses the width of one.)
            options.indent = prettier == nil ? .spaces(indentation.detected?.spaces ?? 2) : .spaces(min(options.tabWidth ?? 2, IndentStyle.widest))
        }
        return options
    }
}

/// The Prettier configuration (https://prettier.io/docs/configuration) that
/// is the nearest to a file, with the options that change data files.
struct PrettierConfig: Equatable, Sendable {
    /// False for one that is a program, a package or TOML.
    var isReadable = true
    var tabWidth: Int?
    var usesTabs: Bool?
    var width: Int?
    var lineEnding: LineEnding?
    var proseWrap: ProseWrap?
    var style = PrettierStyle()

    private enum Format { case json, yaml, either, unreadable }

    /// In the order in which Prettier looks for them in a folder.
    private static let names: [(name: String, format: Format)] = [
        ("package.json", .json), ("package.yaml", .yaml),
        (".prettierrc", .either), (".prettierrc.json", .json), (".prettierrc.yml", .yaml), (".prettierrc.yaml", .yaml),
        (".prettierrc.json5", .json),
    ] + ["js", "ts", "mjs", "mts", "cjs", "cts"].flatMap { [(".prettierrc." + $0, .unreadable), ("prettier.config." + $0, .unreadable)] }
        + [(".prettierrc.toml", .unreadable)]

    /// The first one from the file's folder up.
    static func find(for path: String, read: (String) -> String?, exists: (String) -> Bool) -> PrettierConfig? {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        for depth in stride(from: parts.count - 1, through: 0, by: -1) {
            let folder = "/" + parts[..<depth].map { $0 + "/" }.joined()
            for (name, format) in names where exists(folder + name) {
                var value = format == .unreadable ? nil : read(folder + name).flatMap { ConfigValue($0, isJSON: format != .yaml, isYAML: format != .json) }
                if name.hasPrefix("package.") {
                    guard let own = value?["prettier"] else { continue }
                    value = own
                }
                return PrettierConfig(value, for: parts[depth...].joined(separator: "/"))
            }
        }
        return nil
    }

    /// - Parameter path: the file, from the folder of the configuration.
    private init(_ value: ConfigValue?, for path: String) {
        guard let value, case .object = value else {
            // (A text is the name of a package with the configuration.)
            isReadable = false
            return
        }
        apply(value)
        guard case .list(let overrides) = value["overrides"] else { return }
        for override in overrides {
            func matches(_ key: String) -> Bool {
                override[key]?.texts.contains { EditorConfig.Pattern($0.hasPrefix("./") ? String($0.dropFirst(2)) : $0).matches(Array(path)) } ?? false
            }
            if matches("files"), !matches("excludeFiles"), let options = override["options"] { apply(options) }
        }
    }

    private mutating func apply(_ options: ConfigValue) {
        if let number = options["tabWidth"]?.number { tabWidth = number }
        if let flag = options["useTabs"]?.flag { usesTabs = flag }
        if let number = options["printWidth"]?.number { width = number }
        if let text = options["endOfLine"]?.text { lineEnding = LineEnding(rawValue: text) }
        if let text = options["proseWrap"]?.text { proseWrap = ProseWrap(rawValue: text) }
        if let flag = options["bracketSpacing"]?.flag { style.bracketSpacing = flag }
        if let flag = options["singleQuote"]?.flag { style.singleQuote = flag }
        if let text = options["trailingComma"]?.text { style.trailingCommas = text != "none" }
    }
}

/// A value in a configuration file, read by the parsers of the formatters.
indirect enum ConfigValue: Equatable {
    case text(String)
    /// A number, `true`, `null`: what has no quotes.
    case word(String)
    case list([ConfigValue])
    case object([String: ConfigValue])

    init?(_ text: String, isJSON: Bool, isYAML: Bool) {
        if isJSON {
            let parser = JSONParser(text, dialect: .json5)
            if let item = try? parser.parseDocument().items.first {
                self.init(item.value, in: parser.source)
                return
            }
        }
        guard isYAML else { return nil }
        let parser = YAMLParser(text)
        guard let document = try? parser.parse().first else { return nil }
        self.init(document.content, in: parser.source)
    }

    private init(_ value: JSONValue, in source: [UInt8]) {
        switch value.kind {
        case .string: self = .text(Self.unquoted(source[value.range]))
        case .number, .word: self = .word(String(decoding: source[value.range], as: UTF8.self))
        case .array: self = .list(value.items.map { ConfigValue($0.value, in: source) })
        case .object:
            self = .object(Dictionary(value.items.compactMap { item in
                item.key.map { (Self.unquoted(source[$0]), ConfigValue(item.value, in: source)) }
            }, uniquingKeysWith: { $1 }))
        }
    }

    private init(_ node: YAMLNode, in source: [UInt8]) {
        func joined(_ lines: [Range<Int>]) -> String { lines.map { String(decoding: source[$0], as: UTF8.self) }.joined(separator: " ") }
        func list(_ entries: [YAMLEntry]) -> ConfigValue { .list(entries.map { ConfigValue($0.value, in: source) }) }
        func object(_ entries: [YAMLEntry]) -> ConfigValue {
            .object(Dictionary(entries.compactMap { entry in
                guard let key = entry.key else { return nil }
                return switch ConfigValue(key, in: source) {
                case .text(let name), .word(let name): (name, ConfigValue(entry.value, in: source))
                default: nil
                }
            }, uniquingKeysWith: { $1 }))
        }
        switch node.content {
        case .empty, .alias: self = .word("null")
        case .plain(let lines): self = .word(joined(lines))
        case .quoted(let quote, let lines): self = .text(quote == 0x22 ? Self.unescaped(joined(lines)) : joined(lines).replacingOccurrences(of: "''", with: "'"))
        case .block(let block): self = .text(joined(block.lines))
        case .mapping(let entries, _), .flow(isMapping: true, let entries, _): self = object(entries)
        case .sequence(let entries, _, _), .flow(isMapping: false, let entries, _): self = list(entries)
        }
    }

    private static func unquoted(_ token: ArraySlice<UInt8>) -> String {
        guard let first = token.first, first == 0x22 || first == 0x27 else { return String(decoding: token, as: UTF8.self) }
        return unescaped(String(decoding: token.dropFirst().dropLast(), as: UTF8.self))
    }

    /// (`\\` and `\"`: a name or a pattern has no other escapes.)
    private static func unescaped(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var out = "", isEscaped = false
        for c in text {
            if c == "\\", !isEscaped { isEscaped = true; continue }
            out.append(c)
            isEscaped = false
        }
        return out
    }

    subscript(key: String) -> ConfigValue? {
        if case .object(let members) = self { members[key] } else { nil }
    }

    /// Also a text without quotes, as YAML has them.
    var text: String? {
        switch self {
        case .text(let text), .word(let text): text
        default: nil
        }
    }

    /// One text, or a list of them.
    var texts: [String] {
        if case .list(let values) = self { values.compactMap(\.text) } else { text.map { [$0] } ?? [] }
    }

    /// Above zero.
    var number: Int? {
        if case .word(let word) = self, let number = Int(word), number > 0 { number } else { nil }
    }

    var flag: Bool? {
        if case .word(let word) = self { Bool(word) } else { nil }
    }
}
