import KiriKit
import Markdown

/// The direction of a block in the previews: `dir="rtl"` where its first
/// letter is written from right to left (`TextDirection.isRightToLeft`), and
/// nothing where the block runs as the one that it is in.
enum PreviewDirection {
    /// For a block of `text` in one that runs from left to right.
    static func attribute(_ text: String) -> String {
        TextDirection.isRightToLeft(text) == true ? rightToLeft : ""
    }

    /// For a block with `html` in it, whose tags and entities have letters
    /// that don't show.
    static func attribute(ofHTML html: String) -> String {
        var shown = Substring(), rest = html[...]
        while let start = rest.firstIndex(where: { $0 == "<" || $0 == "&" }) {
            shown = rest[..<start]
            if let found = TextDirection.isRightToLeft(shown) { return found ? rightToLeft : "" }
            guard let end = rest[start...].firstIndex(of: rest[start] == "<" ? ">" : ";") else { return "" }
            rest = rest[rest.index(after: end)...]
        }
        return attribute(String(rest))
    }

    /// The direction of the first letter in `markup` after its first `skip`
    /// parts; nil without one. Code, pictures and tags don't count: a
    /// sentence can start with the name of a command.
    static func firstLetter(in markup: Markup, skip: Int = 0) -> Bool? {
        switch markup {
        case let text as Text: return TextDirection.isRightToLeft(text.string)
        case is InlineCode, is CodeBlock, is Image, is InlineHTML, is HTMLBlock, is SymbolLink: return nil
        default:
            for child in markup.children.dropFirst(skip) {
                if let found = firstLetter(in: child) { return found }
            }
            return nil
        }
    }

    /// What the blocks inside of a block are told.
    struct Outside {
        var isRightToLeft = false
        /// Without one, nothing in it needs to look for one.
        var hasLetters = true

        /// The attribute of a block whose first letter says `found`; from now
        /// on, this is what is inside of it.
        mutating func enter(_ found: Bool?) -> String {
            hasLetters = found != nil
            guard let found, found != isRightToLeft else { return "" }
            isRightToLeft = found
            return found ? rightToLeft : " dir=\"ltr\""
        }
    }

    private static let rightToLeft = " dir=\"rtl\""
}
