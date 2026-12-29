import Foundation

// What a file indents its lines with, and how Kiri comes to know: picked by
// the person, said by an .editorconfig, read from the text, usual for the
// language, or the setting. Plain Foundation so it tests on Linux.

/// One level of indentation: a tab, or some spaces.
public enum IndentStyle: Hashable, Sendable {
    case tabs
    case spaces(Int)

    /// The most spaces one level can have.
    public static let widest = 8

    /// One level of indentation.
    public var unit: String {
        switch self {
        case .tabs: "\t"
        case .spaces(let n): String(repeating: " ", count: n)
        }
    }

    /// How many leading spaces one level is worth when a line of spaces is
    /// outdented (a tab counts four).
    public var width: Int { spaces ?? 4 }

    /// The spaces of one level; nil for tabs.
    var spaces: Int? {
        switch self {
        case .tabs: nil
        case .spaces(let n): n
        }
    }

    /// Status bar label.
    public var label: String {
        switch self {
        case .tabs: "Tabs"
        case .spaces(let n): "Spaces: \(n)"
        }
    }

    /// The same as a choice in a menu or in the settings.
    public var choice: String {
        switch self {
        case .tabs: "Tabs"
        case .spaces(let n): "\(n) space\(n == 1 ? "" : "s")"
        }
    }

    /// What can be picked.
    public static let choices: [IndentStyle] = [.tabs, .spaces(2), .spaces(4), .spaces(8)]

    /// Every label is laid out in the room of the widest (all digits are
    /// equally wide).
    public static let widestLabel = IndentStyle.spaces(widest).label

    /// As the preferences keep it: 0 for tabs, else the spaces.
    public var stored: Int { spaces ?? 0 }

    public init(stored: Int) { self = (1...Self.widest).contains(stored) ? .spaces(stored) : .tabs }

    // MARK: Reading it from a text

    /// How much of a text `detect` reads (UTF-16 units) and how many
    /// indented lines it takes as enough.
    static let head = 65_536
    static let sample = 200

    /// The indentation of `text`, from its first indented lines: tabs when
    /// at least half of them start with one, else the most common step from
    /// a line to a deeper one (2 or 4, say). Nil when no line is indented.
    ///
    /// The step, not the least indentation: one line that is a space off
    /// says nothing about the others. The ` * ` lines of a block comment
    /// don't count either.
    public static func detect(in text: String) -> IndentStyle? {
        var tabs = 0, spaces = 0
        var least = Int.max
        /// How often a line is 1, 2, … 8 spaces deeper than the one before.
        var steps = [Int](repeating: 0, count: widest + 1)
        /// The spaces of the last line that isn't blank; nil after a tab.
        var previous: Int? = 0
        var leading = 0
        var inIndent = true
        for unit in text.utf16.prefix(head) {
            switch unit {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029:
                leading = 0
                inIndent = true
            case 0x20 where inIndent:
                leading += 1
            default:
                guard inIndent else { continue }
                inIndent = false
                if unit == 0x09, leading == 0 {
                    tabs += 1
                    previous = nil
                } else if leading == 0 {
                    previous = 0
                } else if unit != 0x2A || leading.isMultiple(of: 2) {
                    spaces += 1
                    least = min(least, leading)
                    if let previous, leading > previous, leading - previous <= widest { steps[leading - previous] += 1 }
                    previous = leading
                }
            }
            if tabs + spaces >= sample { break }
        }
        guard tabs + spaces > 0 else { return nil }
        guard spaces > tabs else { return .tabs }
        // Of two as common the smaller, but a single space only when nothing
        // else is as common.
        var best = 2
        for step in 3...widest where steps[step] > steps[best] { best = step }
        if steps[1] > steps[best] { best = 1 }
        return .spaces(steps[best] > 0 ? best : min(least, widest))
    }
}

extension Language {
    /// What files in this language usually indent with, for a file that
    /// doesn't show it itself. Nil where there is no one usual way: the
    /// setting decides.
    public var indent: IndentStyle? {
        switch id {
        // (A tab is what separates the cells of a .tsv file.)
        case "go", "make", "csv": .tabs
        case "swift", "python", "rust", "java", "kotlin", "csharp", "zig", "gradle", "objc", "powershell": .spaces(4)
        case "json", "yaml", "toml", "javascript", "typescript", "tsx", "html", "css", "ruby", "xml", "terraform", "opentofu", "hcl":
            .spaces(2)
        default: nil
        }
    }
}

/// All that is known about one file's indentation, and what follows from it.
public struct Indentation: Equatable, Sendable {
    /// Picked in the status bar.
    public var picked: IndentStyle?
    /// What the .editorconfig files over the file say.
    public var config = EditorConfig.Indent()
    /// What the text shows (`IndentStyle.detect`).
    public var detected: IndentStyle?
    /// What is usual for the language.
    public var language: IndentStyle?
    /// The setting.
    public var setting: IndentStyle

    public init(setting: IndentStyle = .tabs) { self.setting = setting }

    public var style: IndentStyle { picked ?? automatic }

    /// The text was edited and now shows `now` (`IndentStyle.detect`). A
    /// line that goes two levels in at once looks like one wide step, and a
    /// text with no indented line left shows nothing: neither says that the
    /// indentation known before has changed. (Any step is a multiple of a
    /// single space, so that one always gives way.)
    public mutating func textEdited(shows now: IndentStyle?) {
        guard let now else { return }
        if let known = detected?.spaces, known > 1, let step = now.spaces, step.isMultiple(of: known) { return }
        detected = now
    }

    /// Without the one picked: the first of the others that says something.
    public var automatic: IndentStyle {
        let guess = detected ?? language ?? setting
        switch config.style {
        case .tab: return .tabs
        case .space: return .spaces(config.size ?? guess.spaces ?? language?.spaces ?? setting.spaces ?? 4)
        case nil:
            // Only a size: it says how many spaces, not that there are any.
            if let size = config.size, guess != .tabs { return .spaces(size) }
            return guess
        }
    }

    /// Where the indentation comes from, for the status bar's help.
    public var source: String {
        if picked != nil { return "picked for this tab" }
        if config.style != nil || config.size != nil && automatic != .tabs { return "from .editorconfig" }
        if detected != nil { return "as in the file" }
        return language != nil ? "usual for the language" : "from Settings"
    }
}
