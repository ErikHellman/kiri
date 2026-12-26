import Foundation
import Testing
@testable import KiriMarkdown

/// The articles of `docs/help` and the search in them.
@Suite struct HelpTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let folder = root.appendingPathComponent("docs/help")

    private static func book() throws -> HelpBook { try #require(HelpBook(folder: folder)) }

    /// The commands of the menus, read from the app's source.
    private static func commands() throws -> Set<String> {
        let source = try String(contentsOf: root.appendingPathComponent("App/Kiri/ShortcutStore.swift"), encoding: .utf8)
        return Set(source.matches(of: /case \.([A-Za-z]+): Info\(/).map { String($0.output.1) })
    }

    // MARK: The articles

    @Test func everyFileIsInTheIndex() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { $0.hasSuffix(".md") && $0 != "README.md" }.map { String($0.dropLast(3)) }
        let articles = try Self.book().articles
        #expect(Set(files) == Set(articles.map(\.id)))
        #expect(articles.count == Set(articles.map(\.id)).count)
        #expect(articles.count >= 63)
    }

    @Test func articlesAreComplete() throws {
        let book = try Self.book()
        let index = try String(contentsOf: Self.folder.appendingPathComponent("README.md"), encoding: .utf8)
        for article in book.articles {
            #expect(index.contains("- [\(article.title)](\(article.id).md)"), "\(article.id): the index has another title")
            #expect(article.body.hasPrefix("# \(article.title)\n"), "\(article.id): the heading is not the title")
            #expect(article.questions.count >= 2, "\(article.id): too few questions")
            #expect(article.phrases.count >= 5, "\(article.id): too few phrases")
            #expect(!article.answer.isEmpty, "\(article.id): no answer")
            #expect(!article.related.isEmpty, "\(article.id): no related article")
            for related in article.related { #expect(book[related] != nil && related != article.id, "\(article.id): no article \(related)") }
        }
    }

    /// Short: at most 120 words (without code blocks) and one picture.
    @Test func articlesAreShort() throws {
        for article in try Self.book().articles {
            let text = article.body.replacing(/(?s)```.*?```/, with: "")
            let words = text.split { !$0.isLetter && !$0.isNumber && !"-'’".contains($0) }.count
            #expect(words <= 120, "\(article.id): \(words) words")
            #expect(article.body.matches(of: /!\[/).count <= 1, "\(article.id): more than one picture")
        }
    }

    @Test func linksAndPicturesAreThere() throws {
        let book = try Self.book()
        for article in book.articles {
            for match in article.body.matches(of: /\]\(([^)]+)\)/) {
                let target = String(match.output.1)
                if target.hasPrefix("https://") { continue }
                #expect(FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent(target).path), "\(article.id): no \(target)")
                if target.hasSuffix(".md") { #expect(book[String(target.dropLast(3))] != nil, "\(article.id): no article \(target)") }
            }
        }
    }

    /// Every command of the menus is in an article, and every command that
    /// an article names is in the menus.
    @Test func articlesNameTheCommands() throws {
        let commands = try Self.commands()
        #expect(commands.count > 70)
        /// Nobody asks for these.
        let left: Set<String> = ["bringAllToFront", "kiriHelp"]
        var named: Set<String> = []
        for article in try Self.book().articles {
            let names = Set(article.namedCommands + [article.command].compactMap(\.self))
            #expect(names.subtracting(commands).isEmpty, "\(article.id): \(names.subtracting(commands)) are not commands")
            named.formUnion(names)
        }
        #expect(commands.subtracting(named).subtracting(left).isEmpty)
    }

    @Test func keysGoInTheText() throws {
        let article = try #require(HelpArticle(id: "x", section: "S", text: """
            ---
            title: Save
            questions:
              - Keep it
            phrases: $1, \\d, cmd s
            related: [a, b]
            ---

            # Save

            Press {save}. Not {this one} or {unknown}.
            """))
        #expect(article.phrases == ["$1", "\\d", "cmd s"])
        #expect(article.related == ["a", "b"])
        #expect(article.command == nil)
        #expect(article.namedCommands == ["save", "unknown"])
        #expect(article.markdown { $0 == "save" ? "<kbd>⌘S</kbd>" : nil } == "# Save\n\nPress <kbd>⌘S</kbd>. Not {this one} or {unknown}.")
        #expect(HelpArticle(id: "x", section: "S", text: "# No front matter") == nil)
    }

    // MARK: The search

    /// The right article is one of the first three for at least 90% of the
    /// questions.
    @Test func questionsFindTheirArticle() throws {
        let book = try Self.book()
        let search = HelpSearch(book.articles)
        var asked = 0, missed: [String] = []
        for line in HelpQuestions.answered.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            let id = String(parts[0])
            #expect(book[id] != nil, "no article \(id)")
            for question in parts[1].split(separator: ";") {
                let also = question.firstMatch(of: /\(also ([a-z-]+)\)/).map { String($0.output.1) }
                let text = question.replacing(/\(also .*\)/, with: "").trimmingCharacters(in: .whitespaces)
                let found = search.search(text, limit: 3).map(\.article.id)
                asked += 1
                if !found.contains(id), also.map(found.contains) != true { missed.append("\(text) → \(found), not \(id)") }
            }
        }
        #expect(asked >= 126)
        #expect(Double(asked - missed.count) >= 0.9 * Double(asked), "\(missed.joined(separator: "\n"))")
    }

    /// The questions that an article itself gives find it.
    @Test func articlesFindThemselves() throws {
        let book = try Self.book()
        let search = HelpSearch(book.articles)
        for article in book.articles {
            for question in [article.title] + article.questions {
                #expect(search.search(question, limit: 3).contains { $0.article.id == article.id }, "\(question) → \(article.id)")
            }
        }
    }

    @Test func typingMistakesAndBeginnings() throws {
        let search = HelpSearch(try Self.book().articles)
        #expect(search.search("shortcts").first?.article.id == "shortcuts")
        #expect(search.search("multi cur").prefix(3).contains { $0.article.id == "multi-caret" })
        #expect(search.search("ENCODING").first?.article.id == "encoding")
        #expect(search.search("").isEmpty)
        #expect(search.search("how do I").isEmpty)
        #expect(search.search("qqqqqq").isEmpty)
    }

    @Test func aKeyFindsItsCommand() throws {
        let search = HelpSearch(try Self.book().articles)
        #expect(search.search("cmd+w", commands: ["close"], limit: 3).contains { $0.article.id == "tabs" && $0.isGood })
        #expect(search.search("cmd+o", commands: ["open"]).first?.article.id == "open-file")
    }

    /// Something else than help finds nothing that counts as good.
    @Test func otherThingsAreNoGoodMatch() throws {
        let search = HelpSearch(try Self.book().articles)
        let good = HelpQuestions.unanswered.split(whereSeparator: \.isNewline).filter { search.search(String($0)).first?.isGood == true }
        #expect(good.count <= 2, "\(good)")
    }

    @Test func words() {
        #expect(HelpSearch.words("How do I wrap the Files?") == ["wrap", "fil"])
        #expect(HelpSearch.stem("wrapping") == "wrap")
        #expect(HelpSearch.stem("wrapped") == "wrap")
        #expect(HelpSearch.stem("files") == HelpSearch.stem("file"))
        #expect(HelpSearch.stem("libraries") == "library")
        #expect(HelpSearch.stem("css") == "css")
        #expect(HelpSearch.isOneMistake("algin", "align"))
        #expect(HelpSearch.isOneMistake("shortct", "shortcut"))
        #expect(HelpSearch.isOneMistake("themme", "theme"))
        #expect(HelpSearch.isOneMistake("tabz", "tabs"))
        #expect(!HelpSearch.isOneMistake("theme", "theme"))
        #expect(!HelpSearch.isOneMistake("thmee", "themes"))
    }

    // MARK: When a search is over

    @Test func aSearchIsCountedOnce() {
        var log = HelpSearchLog()
        for text in ["w", "wr", "wrap", "wra", "wrap", "wrap l"] { #expect(log.changed(to: text) == nil) }
        #expect(log.opened(for: "wrap l") == "wrap l")
        // The next article of the same search, and then taking the text away.
        #expect(log.opened(for: "wrap l") == nil)
        #expect(log.changed(to: "wrap") == nil)
        #expect(log.changed(to: "") == nil)
        #expect(log.end() == nil)
    }

    @Test func aSearchThatIsGivenUpIsCounted() {
        var log = HelpSearchLog()
        #expect(log.changed(to: "print") == nil)
        #expect(log.changed(to: "pr") == nil)
        #expect(log.changed(to: "") == "print")
        #expect(log.end() == nil)
        // Another text in its place.
        #expect(log.changed(to: "macro") == nil)
        #expect(log.changed(to: "vim") == "macro")
        #expect(log.end() == "vim")
        // Closed without a search.
        #expect(log.end() == nil)
        #expect(log.opened(for: "") == nil)
    }

    @Test func aSearchThatGoesOnIsANewOne() {
        var log = HelpSearchLog()
        #expect(log.changed(to: "save") == nil)
        #expect(log.opened(for: "save") == "save")
        #expect(log.changed(to: "save as root") == nil)
        #expect(log.end() == "save as root")
    }

    // MARK: What is sent

    @Test func searchesThatAreSent() {
        for text in ["multiple cursors", "cmd+shift+p", "utf-16", "tail -f", "read/write", "core.editor", "$1 in regex", "mp4 h264"] {
            #expect(HelpSearch.report(text) == text)
        }
        #expect(HelpSearch.report("  save \n as root ") == "save as root")
    }

    @Test func searchesThatAreNotSent() {
        for text in ["", "a", "me@example.com wrote", "https://example.com/x", "www.example.com", "/Users/someone/notes.txt", "~/.ssh/config",
                     "src/app/main.swift", "C:\\Users\\someone", "ghp_a81kd92kfk20dkw92kd", "sk-abc123def456", "0701234567",
                     "070 123 45 67", String(repeating: "long ", count: 30), String(repeating: "x", count: 30)] {
            #expect(HelpSearch.report(text) == nil, "\(text)")
        }
    }
}
