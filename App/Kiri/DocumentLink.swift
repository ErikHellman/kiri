import AppKit
import KiriKit
import KiriMarkdown
import UniformTypeIdentifiers

/// Opens a link clicked in a document Kiri shows (a Markdown preview, a
/// PDF): `PreviewLink` says what kind it is. A web page goes to the browser
/// and an address to the mail app; a text file opens in Kiri. Anything else
/// would open another app, or run one, with something the document's
/// author chose, so the person is asked first (`LinkQuestion`).
enum DocumentLink {
    /// `asksForFiles`: also before a file that opens in Kiri (a PDF's
    /// links; a Markdown document's are how its pages hang together).
    static func open(_ url: URL, from window: NSWindow?, asksForFiles: Bool = false) {
        switch PreviewLink(url) {
        case .web:
            launch(url)
        case .file(let file):
            if SymbolicLinks.isLink(file) { return openSymbolicLink(file, link: url, from: window, asksForFiles: asksForFiles) }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) else {
                #if DEBUG || KIRI_SELFTEST
                if let opened = openedForTests { return opened(url) }
                #endif
                NSSound.beep()
                return
            }
            if !isFolder.boolValue, opensInKiri(file, asksForFiles: asksForFiles) {
                if asksForFiles {
                    ask(LinkQuestion(inKiri: file), on: window) { openInKiri(file, link: url) }
                } else {
                    openInKiri(file, link: url)
                }
            } else {
                ask(LinkQuestion(file: file), on: window) { launch(file) }
            }
        case .app:
            // (A kind of link no app on this Mac opens.)
            guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return NSSound.beep() }
            ask(LinkQuestion(link: url, app: app), on: window) { launch(url) }
        }
    }

    private static func opensInKiri(_ file: URL, asksForFiles: Bool) -> Bool {
        let type = UTType(filenameExtension: file.pathExtension)
        let isText = type.map { $0.conforms(to: .text) || $0.conforms(to: .kiriMarkdown) } ?? false
        return isText || asksForFiles && type == .pdf
    }

    /// A file of the document's that is a symbolic link. What it leads to
    /// decides, not its name: “notes.md” can lead to a program. There is one
    /// question at most.
    private static func openSymbolicLink(_ file: URL, link: URL, from window: NSWindow?, asksForFiles: Bool) {
        let session = window.flatMap(FolderSessions.session(for:))
        SymbolicLinks.find(file, in: session) { found in
            switch found {
            case .inside(let real, isFolder: false) where opensInKiri(real, asksForFiles: asksForFiles):
                if asksForFiles {
                    ask(LinkQuestion(inKiri: real), on: window) { openInKiri(real, link: link) }
                } else {
                    openInKiri(real, link: link)
                }
            case .outside(let real, let notice) where !notice.isFolder && opensInKiri(real, asksForFiles: asksForFiles):
                SymbolicLinks.ask(notice, on: window) { if $0 { openInKiri(real, link: link) } }
            case .inside(let real, _), .outside(let real, _):
                ask(LinkQuestion(file: real), on: window) { launch(real) }
            case .broken(let notice):
                SymbolicLinks.ask(notice, on: window) { _ in }
            }
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// What a self-test is told of links instead of opening them, and its
    /// answer to the question before a link opens an app.
    static var openedForTests: ((URL) -> Void)?
    static var askedForTests: ((LinkQuestion) -> Bool)?
    #endif

    private static func openInKiri(_ file: URL, link: URL) {
        #if DEBUG || KIRI_SELFTEST
        if let opened = openedForTests { return opened(link) }
        #endif
        NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, _ in }
    }

    /// View ▸ Open in Browser: an HTML `file`, as it is on disk, in the
    /// browser that opens web links. (Not in the app that opens HTML files,
    /// which can be an editor: Kiri itself, for one.)
    static func openInBrowser(_ file: URL) {
        #if DEBUG || KIRI_SELFTEST
        if let opened = openedForTests { return opened(file) }
        #endif
        guard let link = URL(string: "https://kiri.hellsoft.se"), let browser = NSWorkspace.shared.urlForApplication(toOpen: link) else {
            return NSSound.beep()
        }
        NSWorkspace.shared.open([file], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Hands `url` to the app for it.
    private static func launch(_ url: URL) {
        #if DEBUG || KIRI_SELFTEST
        if let opened = openedForTests { return opened(url) }
        #endif
        // (Not `open(url)`: the main thread waits in it until the app has it.)
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Asks, on the window, and goes on only on Open.
    private static func ask(_ question: LinkQuestion, on window: NSWindow?, thenOpen open: @escaping () -> Void) {
        #if DEBUG || KIRI_SELFTEST
        if let asked = askedForTests {
            if asked(question) { open() }
            return
        }
        #endif
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.detail
        let openButton = alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        // Return doesn't run a program: that takes a click on Open.
        if question.runs { openButton.keyEquivalent = "" }
        guard let window else {
            if alert.runModal() == .alertFirstButtonReturn { open() }
            return
        }
        Task { @MainActor in
            if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn { open() }
        }
    }
}

/// What a link in a document would open, put to the person before it does:
/// a file that isn't text (in its app), an app or another program (which
/// runs), or another app's own kind of link. A PDF's link asks for a file
/// Kiri opens too.
struct LinkQuestion {
    var title: String
    var detail: String
    /// Opening it runs a program.
    var runs: Bool

    /// The apps that run what they are given.
    private static let runners: Set<String> = ["com.apple.Terminal", "com.apple.JavaLauncher", "com.apple.installer"]

    /// For a file that is there and opens in Kiri.
    init(inKiri file: URL) {
        runs = false
        title = "Open “\(file.lastPathComponent)”?"
        detail = Self.shortened(TabNames.abbreviatingHome(file.path, home: NSHomeDirectory())) + "\n\n"
            + "A link in this document opens this file in Kiri."
    }

    /// For a file or folder that is there.
    init(file: URL) {
        let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isApplicationKey, .isExecutableKey, .contentTypeKey])
        let app = NSWorkspace.shared.urlForApplication(toOpen: file)
        let isApp = values?.isApplication == true
        runs = isApp || values?.contentType?.conforms(to: .executable) == true
            || (values?.isDirectory != true && values?.isExecutable == true)
            || app.flatMap { Bundle(url: $0)?.bundleIdentifier }.map(Self.runners.contains) == true
        let name = file.lastPathComponent
        if isApp {
            title = "Open the app “\(file.deletingPathExtension().lastPathComponent)”?"
        } else if let app, !runs {
            title = "Open “\(name)” in \(Self.name(of: app))?"
        } else {
            title = "Open “\(name)”?"
        }
        let path = TabNames.abbreviatingHome(file.path, home: NSHomeDirectory())
        detail = Self.shortened(path) + "\n\n"
            + (runs ? "A link in this document points to a program, and opening it runs it. "
                    : "A link in this document opens it outside Kiri. ")
            + "Open it only if you trust the document."
    }

    /// For a link that `app` opens.
    init(link: URL, app: URL) {
        runs = false
        title = "Open this link in \(Self.name(of: app))?"
        detail = Self.shortened(link.absoluteString) + "\n\n"
            + "A link in this document opens another app. Open it only if you trust the document."
    }

    private static func name(of app: URL) -> String { app.deletingPathExtension().lastPathComponent }

    /// The start and the end of a long one.
    private static func shortened(_ text: String) -> String {
        guard text.count > 240 else { return text }
        return String(text.prefix(160)) + "…" + String(text.suffix(60))
    }
}
