import Foundation

/// One article of the built-in help: a Markdown file of `docs/help`, which
/// the app has in its resources. The front matter says what the article is
/// found by, and the text says `{save}` where the key of a command goes
/// (AGENTS.md, "Help articles").
public struct HelpArticle: Identifiable, Equatable, Sendable {
    /// The file's name without `.md`: `multi-caret`.
    public let id: String
    public let title: String
    /// The section of the index that it is in.
    public let section: String
    /// What a person may ask, in their words.
    public let questions: [String]
    /// More words that it is found by ("multi cursor", "column mode").
    public let phrases: [String]
    /// The command that the article is about: a button runs it.
    public let command: String?
    /// The articles to read after it.
    public let related: [String]
    /// The Markdown text, with its heading.
    public let body: String

    /// Nil for a file without front matter or a title.
    public init?(id: String, section: String, text: String) {
        let (front, body) = FrontMatter.split(text)
        guard let entries = front?.entries else { return nil }
        func list(_ key: String) -> [String] {
            guard case .list(let items)? = entries.first(where: { $0.key == key })?.value else { return [] }
            return items.compactMap { if case .scalar(let text) = $0 { text } else { nil } }
        }
        func scalar(_ key: String) -> String? {
            guard case .scalar(let text)? = entries.first(where: { $0.key == key })?.value, !text.isEmpty else { return nil }
            return text
        }
        guard let title = scalar("title") else { return nil }
        self.id = id
        self.section = section
        self.title = title
        questions = list("questions")
        phrases = (scalar("phrases") ?? "").components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        command = scalar("command")
        related = list("related")
        self.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first paragraph after the heading: the short answer.
    public var answer: String {
        body.components(separatedBy: "\n\n").first { !$0.hasPrefix("#") && !$0.isEmpty } ?? ""
    }

    /// The commands that the text names, `{save}`.
    public var namedCommands: [String] {
        body.matches(of: Self.commandName).map { String($0.output.1) }
    }

    /// The text with each `{command}` replaced by what `name` gives for it
    /// (HTML: a key, or where the command is in the menus). A name that
    /// `name` doesn't know stays as it is written.
    public func markdown(naming name: (String) -> String?) -> String {
        body.replacing(Self.commandName) { match in name(String(match.output.1)) ?? String(match.output.0) }
    }

    // (A regex literal is not Sendable, so it is made each time.)
    private static var commandName: Regex<(Substring, Substring)> { /\{([a-z][A-Za-z]+)\}/ }
}

/// All articles, in the order of the index (`docs/help/README.md`).
public struct HelpBook: Sendable {
    public struct Section: Identifiable, Sendable {
        public let title: String
        public let articles: [HelpArticle]
        public var id: String { title }
    }

    public let sections: [Section]
    public let articles: [HelpArticle]
    private let byID: [String: HelpArticle]

    /// The articles that the `index` lists, `## Section` and
    /// `- [Title](id.md)`. `read` gives the text of a file.
    public init(index: String, read: (String) -> String?) {
        var sections: [(title: String, articles: [HelpArticle])] = []
        for line in index.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                sections.append((String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), []))
            } else if let file = Self.article(in: line), let section = sections.last, let text = read(file + ".md"),
                      let article = HelpArticle(id: file, section: section.title, text: text) {
                sections[sections.count - 1].articles.append(article)
            }
        }
        self.sections = sections.filter { !$0.articles.isEmpty }.map { Section(title: $0.title, articles: $0.articles) }
        articles = self.sections.flatMap(\.articles)
        byID = Dictionary(articles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The help in `folder`; nil when it has no index.
    public init?(folder: URL) {
        guard let index = try? String(contentsOf: folder.appendingPathComponent("README.md"), encoding: .utf8) else { return nil }
        self.init(index: index) { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
    }

    public subscript(id: String) -> HelpArticle? { byID[id] }

    /// `multi-caret` in "- [Edit many lines at once](multi-caret.md)".
    private static func article(in line: Substring) -> String? {
        guard line.hasPrefix("- ["), let open = line.range(of: "](", options: .backwards), line.hasSuffix(".md)") else { return nil }
        let file = line[open.upperBound...].dropLast(4)
        return file.isEmpty || file.contains("/") ? nil : String(file)
    }
}
