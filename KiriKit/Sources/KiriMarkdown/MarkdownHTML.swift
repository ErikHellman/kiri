import Foundation
import KiriKit
import Markdown

/// A Markdown file as the preview shows it: its front matter, and its
/// text as HTML for the preview's page (`MarkdownPage`).
public struct MarkdownRendering: Sendable, Equatable {
    public let frontMatter: FrontMatter?
    /// The front matter's table (if any) and the text, as HTML.
    public let html: String
    /// It has ```` ```mermaid ```` diagrams, which the page draws once
    /// Mermaid has loaded.
    public let hasMermaid: Bool
}

/// Colors a code block: the spans of its text (UTF-16 offsets) for a
/// language named by the fence's info string, or nil to leave it plain.
/// Called off the main thread.
public typealias CodeHighlighter = @Sendable (_ code: String, _ language: Language) -> [SyntaxSpan]?

/// Markdown to HTML: CommonMark with GitHub's tables, task lists and
/// strikethrough (cmark-gfm), GitHub's alerts (`> [!NOTE]`), links to
/// notes (`[[Note]]`, `WikiLink`), and
/// ```` ```mermaid ```` blocks left for the page's Mermaid to draw. Raw
/// HTML in the file keeps its markup but not its styles, forms and other
/// tags that could take over the page (`RawHTML`); the page runs none of
/// the file's scripts (`MarkdownPage`).
///
/// Every block says which line of the file it starts on (`data-line`), so
/// switching between the text and the preview keeps the same place.
public enum MarkdownHTML {
    public static func render(_ text: String, highlight: CodeHighlighter? = nil) -> MarkdownRendering {
        let (frontMatter, body) = FrontMatter.split(text)
        let page = MarkdownDepth.read(body) { document in
            var walker = HTMLWalker(source: body, highlight: highlight)
            walker.visit(document)
            return (html: walker.result, hasMermaid: walker.hasMermaid)
        } ?? (html: tooDeep(body), hasMermaid: false)
        var html = ""
        if let frontMatter { html += FrontMatterHTML.table(frontMatter) }
        html += page.html
        return MarkdownRendering(frontMatter: frontMatter, html: html, hasMermaid: page.hasMermaid)
    }

    /// A text past `MarkdownDepth.limit`, as it is in the file.
    private static func tooDeep(_ body: String) -> String {
        "<p data-line=\"1\">This file has too many quotes, lists or marks in one another to show it as Markdown. This is its text.</p>\n"
            + "<div class=\"code\" data-line=\"1\"><pre><code>\(escape(body))</code></pre></div>\n"
    }

    /// `text` with `&`, `<`, `>` and quotes escaped, for HTML text and attributes.
    public static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for c in text.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    /// GitHub's anchor for a heading: lower case, punctuation dropped,
    /// spaces as hyphens. (`HTMLWalker` numbers repeats: `a`, `a-1`.)
    public static func slug(_ text: String) -> String {
        var out = ""
        for c in text.lowercased() {
            if c.isLetter || c.isNumber || c == "-" || c == "_" { out.append(c) }
            else if c == " " { out.append("-") }
        }
        return out
    }

    /// The line of the first heading of `text` called `heading`, as a link
    /// to it says (`WikiLink`): told by its anchor, so that capitals and
    /// punctuation don't matter.
    public static func line(ofHeading heading: String, in text: String) -> Int? {
        MarkdownDepth.read(FrontMatter.split(text).1) { document in
            var finder = HeadingFinder(slug: slug(heading))
            finder.visit(document)
            return finder.line
        }.flatMap(\.self)
    }

    /// GitHub's alerts: a quote whose first line is `[!NOTE]`, `[!TIP]`,
    /// `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`. Also how many of its
    /// first paragraph's children the marker takes (with its line break).
    static func alert(_ quote: BlockQuote) -> (kind: String, skip: Int)? {
        guard let paragraph = quote.child(at: 0) as? Paragraph else { return nil }
        var first = ""
        var count = 0
        for child in paragraph.children {
            if child is SoftBreak || child is LineBreak {
                count += 1
                break
            }
            guard let text = child as? Text else { return nil }
            first += text.string
            count += 1
        }
        let marker = first.trimmingCharacters(in: .whitespaces).lowercased()
        for kind in ["note", "tip", "important", "warning", "caution"] where marker == "[!\(kind)]" {
            return (kind, count)
        }
        return nil
    }

    /// The language a fence's info string names (`swift`, `js`, `sh`,
    /// `c++`…), if Kiri knows it.
    public static func language(fence info: String) -> Language? {
        let name = info.split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first.map { $0.lowercased() } ?? ""
        guard !name.isEmpty else { return nil }
        let aliases = ["shell": "bash", "sh": "bash", "zsh": "bash", "console": "bash", "shellsession": "bash",
                       "c++": "cpp", "objective-c": "objc", "objectivec": "objc", "golang": "go", "jsonc": "json",
                       "json5": "json", "yml": "yaml", "md": "markdown", "py": "python", "python3": "python",
                       "js": "javascript", "jsx": "javascript", "ts": "typescript", "kt": "kotlin", "cs": "csharp",
                       "c#": "csharp", "rb": "ruby", "rs": "rust", "docker": "dockerfile", "makefile": "make",
                       "html5": "html", "xhtml": "html", "svg": "xml", "plist": "xml"]
        let id = aliases[name] ?? name
        if let language = Language.with(id: id) { return language }
        return Language.all.first { $0.extensions.contains(name) || $0.name.lowercased() == name }
    }

    /// A code block's text as HTML, in spans of the Honey syntax classes
    /// (`syn-keyword`…). Later spans win where they overlap, as in the editor.
    static func highlighted(_ code: String, spans: [SyntaxSpan]) -> String {
        let units = Array(code.utf16)
        var kinds = [SyntaxKind?](repeating: nil, count: units.count)
        for span in spans {
            let lower = max(0, span.range.lowerBound), upper = min(units.count, span.range.upperBound)
            guard lower < upper else { continue }
            for i in lower..<upper { kinds[i] = span.kind }
        }
        var out = ""
        var start = 0
        while start < units.count {
            var end = start + 1
            while end < units.count, kinds[end] == kinds[start] { end += 1 }
            // Never split a surrogate pair.
            while end < units.count, UTF16.isTrailSurrogate(units[end]) { end += 1 }
            let piece = escape(String(decoding: units[start..<end], as: UTF16.self))
            if let kind = kinds[start] {
                out += "<span class=\"syn-\(kind.rawValue)\">\(piece)</span>"
            } else {
                out += piece
            }
            start = end
        }
        return out
    }
}

// MARK: Front matter

enum FrontMatterHTML {
    static func table(_ fm: FrontMatter) -> String {
        let label = fm.format == .yaml ? "YAML front matter" : "TOML front matter"
        guard let entries = fm.entries else {
            // Shown as written when it can't be read.
            return "<section class=\"front-matter raw\" data-line=\"1\" aria-label=\"\(label)\">"
                + "<pre><code>\(MarkdownHTML.escape(fm.raw))</code></pre></section>\n"
        }
        guard !entries.isEmpty else { return "" }
        return "<section class=\"front-matter\" data-line=\"1\" aria-label=\"\(label)\">\(map(entries))</section>\n"
    }

    static func map(_ entries: [FrontMatter.Entry]) -> String {
        var out = "<table><tbody>"
        for entry in entries {
            out += "<tr><th scope=\"row\">\(MarkdownHTML.escape(entry.key))</th><td\(direction(entry.value))>\(value(entry.value))</td></tr>"
        }
        return out + "</tbody></table>"
    }

    /// Of a text. The ones in a map or a list each have their own.
    private static func direction(_ value: FrontMatter.Value) -> String {
        if case .scalar(let text) = value { PreviewDirection.attribute(text) } else { "" }
    }

    static func value(_ value: FrontMatter.Value) -> String {
        switch value {
        case .scalar(let text): return scalar(text)
        case .map(let entries): return entries.isEmpty ? "<span class=\"empty\">—</span>" : map(entries)
        case .list(let items):
            if items.isEmpty { return "<span class=\"empty\">—</span>" }
            // A list of words (tags, authors) is a row of chips; any other a list.
            let words = items.compactMap { item -> String? in
                if case .scalar(let s) = item, !s.contains("\n"), s.count <= 60 { return s }
                return nil
            }
            if words.count == items.count {
                return "<ul class=\"chips\">" + words.map { "<li\(PreviewDirection.attribute($0))>\(scalar($0))</li>" }.joined() + "</ul>"
            }
            return "<ol class=\"items\">" + items.map { "<li\(direction($0))>\(self.value($0))</li>" }.joined() + "</ol>"
        }
    }

    static func scalar(_ text: String) -> String {
        if text.isEmpty { return "<span class=\"empty\">—</span>" }
        let escaped = MarkdownHTML.escape(text)
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme),
           !text.contains(" ") {
            return "<a href=\"\(escaped)\">\(escaped)</a>"
        }
        switch text.lowercased() {
        case "true", "yes": return "<span class=\"bool yes\">\(escaped)</span>"
        case "false", "no": return "<span class=\"bool no\">\(escaped)</span>"
        default: break
        }
        return text.contains("\n") ? "<span class=\"multiline\">\(escaped)</span>" : escaped
    }
}

// MARK: The walker

private struct HeadingFinder: MarkupWalker {
    let slug: String
    var line: Int?

    mutating func visitHeading(_ heading: Heading) {
        if line == nil, MarkdownHTML.slug(heading.plainText) == slug { line = heading.range?.lowerBound.line }
    }
}

/// Finds the links to notes in the texts of a file, which are asked for in
/// their order.
struct NoteLinkReader {
    private let source: String
    /// The file has a `[[` (`WikiLink.mayBe`).
    private let mayHaveNotes: Bool
    /// The lines of the file, when it has a `\[` or `\]`: a `[[Note]]` can then be
    /// one that is to show as written. Only the first `[[Note]]` asks, so a
    /// file without one takes no time for it.
    private lazy var lines: [Substring]? = {
        var before: UInt8 = 0
        let hasEscapes = source.utf8.contains { unit in
            defer { before = unit }
            return before == UInt8(ascii: "\\") && (unit == UInt8(ascii: "[") || unit == UInt8(ascii: "]"))
        }
        // (By bytes, which is much faster than by characters.)
        return hasEscapes ? source.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Substring($0) } : nil
    }()
    /// The links to notes that a line has as written (`WikiLink.written`),
    /// and how many of each the page has so far.
    private var written: (line: Int, links: [String: [Bool]], seen: [String: Int])?

    init(source: String) {
        self.source = source
        mayHaveNotes = WikiLink.mayBe(in: source)
    }

    /// `text` with its links apart; nil when it has none.
    mutating func pieces(of text: Text) -> [WikiLink.Piece]? {
        let string = text.string
        guard mayHaveNotes, string.utf8.contains(UInt8(ascii: "[")) else { return nil }
        return WikiLink.pieces(of: string, isLink: { isWritten($0, in: text) })
    }

    /// Whether the file has `[[link]]` where `text` is, not `\[[link]]`. It
    /// is asked for each of them in the order of the line, which tells two
    /// with the same name apart. (cmark's columns are not exact: they are off
    /// after a `\|` in a table, and in a paragraph that is indented.)
    private mutating func isWritten(_ link: String, in text: Text) -> Bool {
        guard let lines, let line = text.range?.lowerBound.line, lines.indices.contains(line - 1) else { return true }
        if written?.line != line { written = (line, WikiLink.written(in: lines[line - 1]), [:]) }
        let seen = written?.seen[link, default: 0] ?? 0
        written?.seen[link] = seen + 1
        guard let all = written?.links[link] else { return false }
        return seen < all.count ? all[seen] : all.contains(true)
    }
}

private struct HTMLWalker: MarkupWalker {
    let highlight: CodeHighlighter?
    var result = ""
    var hasMermaid = false
    private var inTableHead = false
    private var alignments: [Table.ColumnAlignment?] = []
    private var column = 0
    private var slugs: [String: Int] = [:]
    /// How many children of the next paragraph are its alert's `[!NOTE]`.
    private var alertSkip = 0
    /// In a link, which can't have another one in it.
    private var inLink = false
    private var links: NoteLinkReader
    /// The direction of the block that the next one is in.
    private var direction = PreviewDirection.Outside()

    init(source: String, highlight: CodeHighlighter?) {
        links = NoteLinkReader(source: source)
        self.highlight = highlight
    }

    private func line(_ markup: Markup) -> String {
        guard let line = markup.range?.lowerBound.line else { return "" }
        return " data-line=\"\(line)\""
    }

    /// The `dir` of a block, which is then the one that the next blocks are in.
    private mutating func enter(_ block: Markup, skip: Int = 0) -> String {
        direction.hasLetters ? direction.enter(PreviewDirection.firstLetter(in: block, skip: skip)) : ""
    }

    // MARK: Blocks

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) {
        let outside = direction
        defer { direction = outside }
        if let (kind, skip) = MarkdownHTML.alert(blockQuote) {
            // (By its text: `[!NOTE]` has letters of its own.)
            let text = blockQuote.children.lazy.enumerated().compactMap { PreviewDirection.firstLetter(in: $1, skip: $0 == 0 ? skip : 0) }.first
            let dir = direction.hasLetters ? direction.enter(text) : ""
            result += "<div class=\"alert alert-\(kind)\"\(line(blockQuote))\(dir)><p class=\"alert-title\">\(kind.capitalized)</p>\n"
            alertSkip = skip
            descendInto(blockQuote)
            alertSkip = 0
            result += "</div>\n"
            return
        }
        result += "<blockquote\(line(blockQuote))\(enter(blockQuote))>\n"
        descendInto(blockQuote)
        result += "</blockquote>\n"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
        var code = codeBlock.code
        if code.hasSuffix("\n") { code.removeLast() }
        let info = codeBlock.language ?? ""
        let name = info.split(separator: " ").first.map { $0.lowercased() } ?? ""
        if name == "mermaid" {
            hasMermaid = true
            result += "<figure class=\"mermaid\"\(line(codeBlock))><pre class=\"mermaid-source\">\(MarkdownHTML.escape(code))</pre></figure>\n"
            return
        }
        let language = MarkdownHTML.language(fence: info)
        let body: String
        if let language, let highlight, code.utf16.count <= 200_000, let spans = highlight(code, language) {
            body = MarkdownHTML.highlighted(code, spans: spans)
        } else {
            body = MarkdownHTML.escape(code)
        }
        let label = name.isEmpty ? "" : " data-lang=\"\(MarkdownHTML.escape(language?.name ?? name))\""
        result += "<div class=\"code\"\(line(codeBlock))\(label)><pre><code>\(body)</code></pre></div>\n"
    }

    mutating func visitHeading(_ heading: Heading) {
        var slug = MarkdownHTML.slug(heading.plainText)
        if let n = slugs[slug] {
            slugs[slug] = n + 1
            slug += "-\(n + 1)"
        } else {
            slugs[slug] = 0
        }
        let outside = direction
        defer { direction = outside }
        result += "<h\(heading.level) id=\"\(MarkdownHTML.escape(slug))\"\(line(heading))\(enter(heading))>"
        descendInto(heading)
        result += "</h\(heading.level)>\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) {
        result += "<hr\(line(thematicBreak))>\n"
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) {
        result += RawHTML.sanitize(html.rawHTML)
    }

    mutating func visitListItem(_ listItem: ListItem) {
        if let checkbox = listItem.checkbox {
            let checked = checkbox == .checked
            result += "<li class=\"task\(checked ? " done" : "")\"\(line(listItem))>"
            result += "<span class=\"check\" role=\"checkbox\" aria-checked=\"\(checked)\" tabindex=\"0\"></span>"
        } else {
            result += "<li\(line(listItem))>"
        }
        descendInto(listItem)
        result += "</li>\n"
    }

    /// The bullets of a list and of the lists in it are on one side.
    private mutating func enterList(_ list: Markup) -> String {
        list.parent is ListItem ? "" : enter(list)
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) {
        let outside = direction
        defer { direction = outside }
        let start = orderedList.startIndex != 1 ? " start=\"\(orderedList.startIndex)\"" : ""
        result += "<ol\(start)\(line(orderedList))\(enterList(orderedList))>\n"
        descendInto(orderedList)
        result += "</ol>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) {
        let outside = direction
        defer { direction = outside }
        let tasks = unorderedList.listItems.contains { $0.checkbox != nil }
        result += "<ul\(tasks ? " class=\"tasks\"" : "")\(line(unorderedList))\(enterList(unorderedList))>\n"
        descendInto(unorderedList)
        result += "</ul>\n"
    }

    mutating func visitParagraph(_ paragraph: Paragraph) {
        let outside = direction
        defer { direction = outside }
        // An alert's first paragraph, without its `[!NOTE]` line.
        if alertSkip > 0 {
            let skip = alertSkip
            alertSkip = 0
            guard paragraph.childCount > skip else { return }
            result += "<p\(line(paragraph))\(enter(paragraph, skip: skip))>"
            for child in paragraph.children.dropFirst(skip) { visit(child) }
            result += "</p>\n"
            return
        }
        result += "<p\(line(paragraph))\(enter(paragraph))>"
        descendInto(paragraph)
        result += "</p>\n"
    }

    mutating func visitTable(_ table: Table) {
        let outside = direction
        defer { direction = outside }
        alignments = table.columnAlignments
        result += "<div class=\"table\"\(line(table))\(enter(table))><table>\n"
        descendInto(table)
        result += "</table></div>\n"
        alignments = []
    }

    mutating func visitTableHead(_ tableHead: Table.Head) {
        result += "<thead>\n<tr>\n"
        inTableHead = true
        column = 0
        descendInto(tableHead)
        inTableHead = false
        result += "</tr>\n</thead>\n"
    }

    mutating func visitTableBody(_ tableBody: Table.Body) {
        guard !tableBody.isEmpty else { return }
        result += "<tbody>\n"
        descendInto(tableBody)
        result += "</tbody>\n"
    }

    mutating func visitTableRow(_ tableRow: Table.Row) {
        result += "<tr>\n"
        column = 0
        descendInto(tableRow)
        result += "</tr>\n"
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) {
        guard tableCell.colspan > 0, tableCell.rowspan > 0 else { return }
        let element = inTableHead ? "th" : "td"
        result += "<\(element)"
        if column < alignments.count, let alignment = alignments[column] {
            let value = switch alignment {
            case .left: "left"
            case .center: "center"
            case .right: "right"
            }
            result += " style=\"text-align: \(value)\""
        }
        column += Int(tableCell.colspan)
        if tableCell.rowspan > 1 { result += " rowspan=\"\(tableCell.rowspan)\"" }
        if tableCell.colspan > 1 { result += " colspan=\"\(tableCell.colspan)\"" }
        let outside = direction
        defer { direction = outside }
        result += "\(enter(tableCell))>"
        descendInto(tableCell)
        result += "</\(element)>\n"
    }

    // MARK: Inline

    private mutating func inline(_ tag: String, _ content: Markup) {
        result += "<\(tag)>"
        descendInto(content)
        result += "</\(tag)>"
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) {
        result += "<code>\(MarkdownHTML.escape(inlineCode.code))</code>"
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) { inline("em", emphasis) }
    mutating func visitStrong(_ strong: Strong) { inline("strong", strong) }
    mutating func visitStrikethrough(_ strikethrough: Strikethrough) { inline("del", strikethrough) }

    mutating func visitImage(_ image: Image) {
        result += "<img"
        if let source = image.source, !source.isEmpty, Self.allowed(source) {
            result += " src=\"\(MarkdownHTML.escape(source))\""
        }
        result += " alt=\"\(MarkdownHTML.escape(image.plainText))\""
        if let title = image.title, !title.isEmpty { result += " title=\"\(MarkdownHTML.escape(title))\"" }
        result += ">"
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) {
        result += RawHTML.sanitize(inlineHTML.rawHTML)
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) {
        result += "<br>\n"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) {
        result += "\n"
    }

    mutating func visitLink(_ link: Link) {
        result += "<a"
        if let destination = link.destination, Self.allowed(destination) {
            result += " href=\"\(MarkdownHTML.escape(destination))\""
        }
        if let title = link.title, !title.isEmpty { result += " title=\"\(MarkdownHTML.escape(title))\"" }
        result += ">"
        inLink = true
        descendInto(link)
        inLink = false
        result += "</a>"
    }

    mutating func visitText(_ text: Text) {
        let string = text.string
        let pieces = links.pieces(of: text)
        guard let pieces, !inLink else {
            result += MarkdownHTML.escape(string)
            return
        }
        for piece in pieces {
            switch piece {
            case .text(let string): result += MarkdownHTML.escape(string)
            case .link(let link):
                result += "<a href=\"\(MarkdownHTML.escape(link.address))\">\(MarkdownHTML.escape(link.label))</a>"
            }
        }
    }

    mutating func visitSymbolLink(_ symbolLink: SymbolLink) {
        if let destination = symbolLink.destination { result += "<code>\(MarkdownHTML.escape(destination))</code>" }
    }

    /// Not a `javascript:` (or `vbscript:`) link.
    static func allowed(_ destination: String) -> Bool {
        let scheme = destination.trimmingCharacters(in: .whitespaces).lowercased()
        return !scheme.hasPrefix("javascript:") && !scheme.hasPrefix("vbscript:")
    }
}
