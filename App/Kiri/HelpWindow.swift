import AppKit
import KiriKit
import KiriMarkdown
import Observation
import SwiftUI

/// Help ▸ Kiri Help: a search field and the articles at the left, and the
/// article that is open at the right (`HelpPage`). Made when it is asked
/// for, as About Kiri is, and taken apart when it closes: the web view of
/// the article is the largest part of it.
enum HelpWindow {
    static let windowID = "help"
    private static var window: NSWindow?
    private static var closing: NSObjectProtocol?
    private(set) static var model: HelpModel?

    /// Shows the help, with an article open or a text in the search field.
    static func show(_ article: String? = nil, search: String? = nil) {
        let model = model ?? HelpModel()
        if let search { model.query = search }
        if let article { model.open(article) }
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: HelpView.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        let host = NSHostingController(rootView: AppearanceRoot { HelpView(model: model) { [weak window] in window?.close() } })
        host.sizingOptions = [.minSize]
        window.contentViewController = host
        window.title = KiriCommands.helpTitle
        window.identifier = NSUserInterfaceItemIdentifier(windowID)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.setContentSize(HelpView.size)
        window.center()
        self.window = window
        self.model = model
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { closed() }
        }
        HelpLibrary.shared.load()
        window.makeKeyAndOrderFront(nil)
        Telemetry.screen("Help")
    }

    private static func closed() {
        model?.closed()
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        model = nil
        // (After the close is over: the window is still in use here.)
        let window = window
        self.window = nil
        DispatchQueue.main.async { window?.contentViewController = nil }
    }
}

/// What the help window shows.
@Observable final class HelpModel {
    /// What is typed in the search field.
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    /// The article that is open.
    private(set) var article: String?
    /// The row that Return opens: the arrows move it.
    private(set) var highlighted: String?
    /// Why the article's command could not run.
    private(set) var note: String?

    @ObservationIgnored private var log = HelpSearchLog()

    var text: String { query.trimmingCharacters(in: .whitespaces) }

    /// The articles for what is typed: the good matches, or the nearest few
    /// when there is no good one.
    var found: (articles: [HelpArticle], isGood: Bool) {
        let hits = HelpLibrary.shared.isLoaded ? HelpLibrary.shared.search(text) : []
        let good = hits.filter(\.isGood)
        return good.isEmpty ? (hits.prefix(Self.nearest).map(\.article), false) : (good.map(\.article), true)
    }

    /// How many articles show when none is a good match.
    static let nearest = 5

    /// The articles in the list, from the top.
    private var listed: [HelpArticle] { text.isEmpty ? HelpLibrary.shared.articles : found.articles }

    private func queryChanged() {
        if let given = log.changed(to: text) { Telemetry.helpSearch(given, place: .window) }
        highlighted = text.isEmpty ? nil : listed.first?.id
    }

    /// ↑ and ↓ in the search field.
    func move(by step: Int) {
        let ids = listed.map(\.id)
        guard !ids.isEmpty else { return }
        guard let at = (highlighted ?? article).flatMap(ids.firstIndex) else { highlighted = ids.first; return }
        highlighted = ids[min(max(at + step, 0), ids.count - 1)]
    }

    /// Return in the search field.
    func openHighlighted() {
        if let id = highlighted ?? (text.isEmpty ? nil : listed.first?.id) { open(id) }
    }

    /// Opens an article. From the list, it is the answer to the search.
    func open(_ id: String, fromList: Bool = true) {
        if fromList, let asked = log.opened(for: text) { Telemetry.helpSearch(asked, place: .window, opened: id) }
        article = id
        highlighted = id
        note = nil
    }

    /// The button of an article: runs its command.
    func run(_ command: ShortcutCommand) {
        note = nil
        HelpCommands.run(command) { [weak self] ran in
            Telemetry.track("help_command", ["command": command.rawValue, "ran": ran])
            if !ran { self?.note = "This command does not work on the file in front." }
        }
    }

    func closed() {
        if let given = log.end() { Telemetry.helpSearch(given, place: .window) }
    }
}

struct HelpView: View {
    static let size = CGSize(width: 900, height: 640)
    private static let listWidth: CGFloat = 290
    private static let margin: CGFloat = 12

    @Bindable var model: HelpModel
    let close: () -> Void
    @State private var library = HelpLibrary.shared
    @AppStorage(Prefs.analyticsKey) private var analytics = true
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: Self.margin) {
            VStack(alignment: .leading, spacing: 8) {
                Text(KiriCommands.helpTitle).font(.honey(.title, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                HoneySearchField("What do you want to do?", text: $model.query, focused: $searching)
                    .onKeyPress(.upArrow) { model.move(by: -1); return .handled }
                    .onKeyPress(.downArrow) { model.move(by: 1); return .handled }
                    .onSubmit { model.openHighlighted() }
                if analytics {
                    Text("What you type here is sent anonymously, so that we can write better help. You can turn that off in Settings ▸ General ▸ Privacy.")
                        .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                list
            }
            .padding(.top, 34) // clear of the traffic lights
            .padding(.leading, Self.margin)
            .frame(width: Self.listWidth)

            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .honeyPanel()
                .padding([.vertical, .trailing], Self.margin)
        }
        .frame(minWidth: 680, minHeight: 440)
        .honeyCanvas()
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { DispatchQueue.main.async { searching = true } }
        .escapeCloses { if model.query.isEmpty { close() } else { model.query = "" } }
    }

    // MARK: The list

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.text.isEmpty {
                        ForEach(library.book?.sections ?? []) { section in
                            HoneySectionLabel(section.title)
                                .padding(.top, 12).padding(.bottom, 2).padding(.leading, 10)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.articles) { row($0) }
                        }
                    } else {
                        results
                    }
                }
                .padding(.bottom, Self.margin)
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.highlighted) { if let id = model.highlighted { proxy.scrollTo(id) } }
            .onChange(of: library.isLoaded, initial: true) {
                // (Opened at an article: its row is in sight, with others
                // around it and not at the edge of the window.)
                if let id = model.article { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    @ViewBuilder private var results: some View {
        let found = model.found
        if library.isLoaded, !found.isGood {
            Text(found.articles.isEmpty ? "No article matches this." : "No good match. The nearest articles:")
                .font(.honey(.subheadline, weight: .semibold)).foregroundStyle(Color.honeyMuted)
                .padding(.horizontal, 10).padding(.vertical, 6)
        }
        ForEach(found.articles) { row($0) }
        if library.isLoaded {
            HStack(spacing: 8) {
                Text("Not what you need?").font(.honey(.caption, weight: .semibold)).foregroundStyle(Color.honeyMuted)
                Button("Send Feedback…") { FeedbackWindow.show() }.buttonStyle(.honeyGlass)
            }
            .padding(.horizontal, 10).padding(.top, 12)
        }
    }

    private func row(_ article: HelpArticle) -> some View {
        HelpRow(title: article.title, isOpen: model.article == article.id, isHighlighted: model.highlighted == article.id) {
            model.open(article.id)
        }
        .id(article.id)
    }

    // MARK: The article

    @ViewBuilder private var page: some View {
        if let article = model.article.flatMap({ library.book?[$0] }) {
            VStack(spacing: 0) {
                HelpPage(article: article, open: { model.open($0, fromList: false) })
                    .clipShape(RoundedRectangle(cornerRadius: Honey.Radius.panel.value, style: .continuous))
                if let command = article.command.flatMap(ShortcutCommand.init) { runBar(command) }
            }
        } else {
            HoneyEmptyState(title: "What do you want to do?", message: "Type it in the search field, or choose an article.")
        }
    }

    /// The article's command, as a button.
    private func runBar(_ command: ShortcutCommand) -> some View {
        HStack(spacing: 10) {
            Button { model.run(command) } label: {
                HStack(spacing: 8) {
                    Text(command.info.title)
                    if let key = HelpCommands.key(command) { KeyCaps(key.glyphs) }
                }
            }
            .buttonStyle(.honeyGlass)
            .help(command.info.place + " ▸ " + command.info.title)
            if let note = model.note {
                Text(note).font(.honey(.caption, weight: .semibold)).foregroundStyle(Color.honeyMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Color.honeyLine).frame(height: 1) }
    }
}

/// An article in the list: the open one has the capsule of the sidebar's
/// current file, and the one that Return opens has an outline.
private struct HelpRow: View {
    let title: String
    let isOpen: Bool
    let isHighlighted: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.honey(.subheadline, weight: .semibold))
                .foregroundStyle(Color.honeyFg)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Honey.Radius.control.value, style: .continuous)
                    if isOpen {
                        shape.fill(Color.honeyAccentSoft)
                    } else if hovering {
                        shape.fill(Color.honeySurface2.opacity(0.7))
                    }
                    if isHighlighted, !isOpen { shape.strokeBorder(Color.honeyFocus, lineWidth: 1.5) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
