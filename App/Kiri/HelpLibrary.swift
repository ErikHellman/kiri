import AppKit
import KiriKit
import KiriMarkdown
import Observation
import SwiftUI

/// The articles of the built-in help, from the app's `help` folder (the
/// repository's `docs/help`), and the search in them.
///
/// They are read the first time that something needs them (the help window,
/// a search in the palette or in the Help menu), in the background, and
/// never at launch. They stay in memory: less than 1 MB with the index.
@Observable final class HelpLibrary {
    static let shared = HelpLibrary()

    private(set) var book: HelpBook?
    @ObservationIgnored private var index: HelpSearch?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var waiting: [() -> Void] = []

    var isLoaded: Bool { book != nil }
    var articles: [HelpArticle] { book?.articles ?? [] }

    /// Where the articles and their pictures are.
    static var folder: URL { Bundle.main.resourceURL?.appendingPathComponent("help", isDirectory: true) ?? Bundle.main.bundleURL }

    /// Reads the articles if they aren't read yet, and then calls `done`.
    func load(_ done: (() -> Void)? = nil) {
        if isLoaded { done?(); return }
        if let done { waiting.append(done) }
        guard !isLoading else { return }
        isLoading = true
        let folder = Self.folder
        Task { [self] in
            let (book, index) = await Self.read(folder)
            self.index = index
            self.book = book
            isLoading = false
            let waiting = waiting
            self.waiting = []
            waiting.forEach { $0() }
        }
    }

    @concurrent private static func read(_ folder: URL) async -> (HelpBook, HelpSearch) {
        // (Without its folder, a broken build, the help is empty.)
        let book = HelpBook(folder: folder) ?? HelpBook(index: "") { _ in nil }
        return (book, HelpSearch(book.articles))
    }

    /// The articles for what is typed, best first. A key ("cmd+w") finds
    /// the articles about its command.
    func search(_ query: String, limit: Int = 20) -> [HelpSearch.Hit] {
        let commands = KeyCombo(typed: query).map { ShortcutStore.shared.commands(with: $0).map(\.rawValue) } ?? []
        return index?.search(query, commands: commands, limit: limit) ?? []
    }
}

/// The commands that the articles name: their keys as they are now, and
/// running them.
enum HelpCommands {
    /// The key of `command` as its menu item has it: macOS moves some of
    /// Kiri's keys to others on some keyboards.
    static func key(_ command: ShortcutCommand) -> KeyboardShortcut? {
        guard ShortcutStore.shared[command] != nil else { return nil }
        if let (menu, index) = place(command), let shortcut = MenuCommands.shortcut(of: menu.items[index]) { return shortcut }
        return ShortcutStore.shared.shortcut(command)
    }

    /// What an article says for `{name}`, as HTML: the key, or where the
    /// command is in the menus. A command that comes without a key is
    /// always named, so that the sentence around it stays right when a key
    /// was given to it.
    static func html(_ name: String) -> String? {
        #if KIRI_APPSTORE
        // (Not one of Kiri's commands in this edition.)
        if name == "checkForUpdates" { return "<strong>App Store ▸ Updates</strong>" }
        #endif
        guard let command = ShortcutCommand(rawValue: name) else { return nil }
        let key = key(command).map { "<kbd>\(escaped($0.glyphs))</kbd>" }
        if let key, ShortcutCommand.defaults[command] != nil { return key }
        let menus = "<strong>\(escaped(command.info.place + " ▸ " + title(command)))</strong>"
        return key.map { "\(menus) (\($0))" } ?? menus
    }

    /// The command's name, without the dots of a menu item that asks for
    /// more.
    static func title(_ command: ShortcutCommand) -> String {
        command.info.title.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private static func place(_ command: ShortcutCommand) -> (menu: NSMenu, index: Int)? {
        for title in command.info.titles {
            if let found = MenuCommands.find(path(command, title)) { return found }
        }
        return nil
    }

    private static func path(_ command: ShortcutCommand, _ title: String) -> [String] {
        let info = command.info
        return [info.menu == .app ? MenuCommands.appName : info.menu.rawValue] + [info.submenu].compactMap(\.self) + [title]
    }

    /// The command is about the app, not about the document in front.
    private static func isForApp(_ command: ShortcutCommand) -> Bool {
        [.app, .help].contains(command.info.menu) || [.new, .open, .openFolder, .openRemote].contains(command)
    }

    /// Chooses the command's menu item. A command of a document acts on the
    /// last document window, which comes to the front first. `done` says if
    /// it could run: many commands are off for some kinds of files.
    static func run(_ command: ShortcutCommand, done: @escaping (Bool) -> Void) {
        if isForApp(command) { return done(choose(command)) }
        guard let window = NSApp.orderedWindows.lazy.compactMap({ $0 as? DocumentNSWindow }).first(where: { $0.isVisible }) else { return done(false) }
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { FrontEditor.shared.selfTestMain(window) }
        #endif
        window.makeKeyAndOrderFront(nil)
        FrontEditor.shared.editor(in: window)?.controller?.focus()
        // The menus' items follow the window in a later turn of the run loop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            MainActor.assumeIsolated { done(choose(command)) }
        }
    }

    private static func choose(_ command: ShortcutCommand) -> Bool {
        MainMenu.refresh()
        guard let (menu, index) = place(command) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        return true
    }
}

/// The articles in the search field of the Help menu, below the menu items
/// that macOS finds there itself. What is typed in that field is not
/// counted: it is a search of the menus, and macOS's own.
final class HelpMenuSearch: NSObject, NSUserInterfaceItemSearching {
    private static let shared = HelpMenuSearch()

    /// An article in the menu. It has its title with it, because AppKit
    /// doesn't say on which thread it asks for the title.
    private nonisolated struct Item: Sendable {
        let article: String
        let title: String
    }

    /// A moment after launch, so that it costs the launch nothing. The
    /// articles are read when somebody types in the menu.
    static func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { NSApp.registerUserInterfaceItemSearchHandler(shared) }
        }
    }

    /// (AppKit may ask on any thread.)
    nonisolated func searchForItems(withSearch searchString: String, resultLimit: Int,
                                    matchedItemHandler handleMatchedItems: @escaping ([Any]) -> Void) {
        nonisolated(unsafe) let answer = handleMatchedItems
        Task { @MainActor in
            HelpLibrary.shared.load {
                let found = HelpLibrary.shared.search(searchString, limit: min(resultLimit, 5)).filter(\.isGood)
                answer(found.map { Item(article: $0.article.id, title: $0.article.title) })
            }
        }
    }

    nonisolated func localizedTitles(forItem item: Any) -> [String] {
        (item as? Item).map { [$0.title] } ?? []
    }

    nonisolated func performAction(forItem item: Any) {
        guard let article = (item as? Item)?.article else { return }
        Task { @MainActor in HelpWindow.show(article) }
    }

    /// "Show All Help Topics" of the menu.
    nonisolated func showAllHelpTopics(forSearch searchString: String) {
        Task { @MainActor in HelpWindow.show(search: searchString) }
    }
}
