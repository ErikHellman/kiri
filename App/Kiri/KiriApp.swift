import KiriKit
import SwiftUI

/// Kiri for macOS: documents as tabs of a window, launching straight into an editor.
///
/// The documents and their windows are AppKit's (`KiriDocument`,
/// `DocumentWindow`), because saving is explicit and a SwiftUI
/// `DocumentGroup` autosaves. Everything else is SwiftUI: the scenes below,
/// the menus (`KiriCommands`) and what the document windows host.
@main
struct KiriApp: App {
    @NSApplicationDelegateAdaptor private var delegate: KiriAppDelegate

    init() {
        // First, so a crash anywhere after it is reported (if allowed).
        Telemetry.start()
        Honey.registerFonts()
        ThemeController.start()
        InterfaceFont.start()
    }

    var body: some Scene {
        // Not a `Settings` scene: that one keeps its system title bar
        // whatever the window style. As a window of its own, Settings looks
        // like every other Kiri window; `KiriCommands` adds Kiri ▸ Settings…
        Window("Settings", id: SettingsView.windowID) {
            AppearanceRoot { SettingsView() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // Files and folders sent to Kiri are the document controller's
        // and the delegate's (`application(_:open:)`): without this,
        // SwiftUI also showed Settings for a folder from the Dock's menu.
        .handlesExternalEvents(matching: [])
        // No "Settings" entry in the Window menu: it lives in the app menu.
        .commandsRemoved()
        // The app's menus hang on its first scene.
        .commands { KiriCommands() }

        Window("Keyboard Shortcuts", id: ShortcutsView.windowID) {
            AppearanceRoot { ShortcutsView() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        // Help ▸ Command Line Tool: the `kiri` command's options and examples.
        Window("Command Line Tool", id: CommandLineHelpView.windowID) {
            AppearanceRoot { CommandLineHelpView() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 720, height: 700)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        // The component gallery is a development tool: Debug builds only,
        // so Release has neither the window nor its Window-menu entry.
        #if DEBUG
        Window("Style Gallery", id: "style-gallery") {
            AppearanceRoot { StyleGallery().frame(minWidth: 900, minHeight: 600) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        #endif
    }
}

/// Launching, quitting and `kiri` command-line requests (kiri:// URLs).
final class KiriAppDelegate: NSObject, NSApplicationDelegate {
    override init() {
        super.init()
        // Before anything asks for the shared document controller: the
        // first one made is it.
        _ = KiriDocumentController()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG || KIRI_SELFTEST
        SelfTest.guardLaunch()
        #endif
        KiriCLI.install()
        FrontEditor.shared.start()
        // Unsaved text is kept for a crash: a recovery copy this long
        // after an edit (AppKit's default is never).
        NSDocumentController.shared.autosavingDelay = KiriDocumentController.recoveryDelay
        ReopenAtLaunch.start()
        LaunchDocument.watchRestoration()
        LastOpened.start()
        // Before Sparkle starts (it leaves keys of its own behind).
        WhatsNew.launch()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // (In case no editor shows, which is what fills it otherwise.)
        LanguageMenu.shared.fill(after: 2)
        // The "open application" event is being handled now if Kiri was simply
        // opened. Documents and a kiri:// request come by themselves a moment
        // later, and no event is current here in that case.
        let simplyOpened = LaunchDocument.simplyOpened(NSAppleEventManager.shared().currentAppleEvent)
        // Again, in case SwiftUI set up its own URL handler in between.
        KiriCLI.install()
        // "Open in Kiri" for a folder in Finder, which can come right away.
        FinderService.start()
        LaunchDocument.finishedLaunching(simplyOpened: simplyOpened)
        // A quit that macOS asks for writes the recovery copies first.
        SessionQuit.start()
        // Sparkle: a check once a day, the first a moment after launch.
        #if !KIRI_APPSTORE
        Updater.start()
        #endif
        // The articles of the help in the Help menu's search.
        HelpMenuSearch.start()
        // Pinch and ⌘-scroll zoom.
        ZoomGestures.start()
    }

    /// What is sent to Kiri (Finder, a drop on the Dock icon, its recent
    /// items, `open -a Kiri`) that the document controller wasn't given: a
    /// folder, which opens in a folder window, as Open Folder… does (by way
    /// of the controller, `KiriDocumentController.openDocument`). Files go
    /// straight to the controller and never come here.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { RecentDocuments.open(url) }
    }

    /// A click on the Dock icon with no window open: a new document.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // With documents open but out of sight, AppKit brings one back.
        guard !flag, NSDocumentController.shared.documents.isEmpty else { return true }
        NSDocumentController.shared.newDocument(nil)
        return false
    }
}

/// Launching into the last file or folder (`LastOpened`), or an empty
/// editor. SwiftUI's app delegate, which is in front of Kiri's, never asks
/// for an untitled document, so it is done here: when Kiri was simply
/// opened and, once launching and window restoration are both over,
/// nothing else is open. Files named on the command line,
/// restored windows and the unsaved documents AppKit brings back after a
/// crash are all there by then. (AppKit's "default launch" flag is no
/// guide: it is off after a crash or a forced quit even when there is
/// nothing to restore, which would leave Kiri without a window.)
enum LaunchDocument {
    private static var launched = false
    private static var restored = false
    private static var wanted = false
    private static var over = false

    static func watchRestoration() {
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                restored = true
                DocumentWindow.joinRestored()
                openIfNothingElse()
            }
        }
    }

    /// Whether `event`, the one that launched Kiri, only opens it. macOS
    /// sends the same event when it starts Kiri for its service
    /// (`FinderService`), with a mark: the folder comes next, and nothing
    /// else is wanted beside it.
    static func simplyOpened(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsServiceItem
    }

    static func finishedLaunching(simplyOpened: Bool) {
        launched = true
        wanted = simplyOpened
        openIfNothingElse()
    }

    private static func openIfNothingElse() {
        guard launched, restored, !over else { return }
        over = true
        DispatchQueue.main.async {
            // Unsaved text that the last quit kept and no window brought
            // back, once every tab is there.
            TabRestoration.whenAllAreBack {
                KeptCopies.reopen()
                guard wanted, NSDocumentController.shared.documents.isEmpty, !KiriCLI.hasOpenedSomething else { return }
                LastOpened.reopen { NSDocumentController.shared.newDocument(nil) }
            }
        }
    }
}

/// The document controller: AppKit's, which also tells the File menu when
/// the recent documents change (the menu is SwiftUI's and has to be told).
final class KiriDocumentController: NSDocumentController {
    /// How long after an edit its recovery copy is written.
    static let recoveryDelay: TimeInterval = 5

    /// Files that are open only to be looked at: shown in the folder
    /// sidebar's preview tab and not kept (`SidebarOpen`). AppKit notes a
    /// document as recent when it is added and again when it closes, and
    /// neither is told whether a window was wanted; Open Recent (and the
    /// command palette's recent files) would otherwise be a log of every
    /// file glanced at. Such a file becomes recent when it is kept
    /// (`PreviewTabs.keep`).
    private var glanced: Set<URL> = []

    /// `url` is about to open in the preview tab.
    func glance(at url: URL) { glanced.insert(url.standardizedFileURL) }

    /// The file at `url` is here to stay (kept, or opened by name): if it
    /// was only being looked at, it is a recent document from now on.
    func kept(_ url: URL?) {
        guard !glanced.isEmpty, let url, glanced.remove(url.standardizedFileURL) != nil else { return }
        noteNewRecentDocumentURL(url)
    }

    /// Large files open without asking whether to open them read-only:
    /// one that is only looked at, and one AppKit reopens (a window
    /// brought back at launch).
    func opensQuietly(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        return reopening.contains(url) || glanced.contains(url) || streams.contains(url) || launching.contains(url)
    }

    /// The file a launch reopens (`LastOpened`), until it has opened.
    private var launching: Set<URL> = []

    func reopensQuietly(_ url: URL) { launching.insert(url.standardizedFileURL) }
    func reopened(_ url: URL) { launching.remove(url.standardizedFileURL) }

    /// A folder is a recent item too, noted when its window opens and
    /// when it closes, as a document is: Open Recent, the command palette
    /// and the Dock's menu reopen it in a folder window.
    func noteFolder(_ url: URL) {
        noteNewRecentDocumentURL(url.remote?.folderURL ?? URL(fileURLWithPath: url.path, isDirectory: true))
    }

    /// A recent item that is a folder (Open Recent, the Dock's menu).
    static func isFolder(_ url: URL) -> Bool {
        if url.hasDirectoryPath { return true }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Piped input that goes on (`adb logcat | kiri -`), copied into a
    /// file by the `kiri` script as it comes: read-only in the large-file
    /// viewer whatever its size, following it as it grows.
    private var streams: Set<URL> = []

    func stream(_ url: URL) { streams.insert(url.standardizedFileURL) }
    /// (Asked with each change of tab: standardizing asks the disk, which
    /// can be a slow one, so not without a stream.)
    func isStream(_ url: URL?) -> Bool {
        guard !streams.isEmpty, let url else { return false }
        return streams.contains(url.standardizedFileURL)
    }

    /// The stream's tab closed: its file goes, with the folder the script
    /// made for it.
    func endStream(_ url: URL) {
        guard streams.remove(url.standardizedFileURL) != nil else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// The files AppKit is reopening, until each has been read (which may
    /// be after `reopenDocument` returns).
    private var reopening: Set<URL> = []

    override func reopenDocument(for urlOrNil: URL?, withContentsOf contentsURL: URL, display displayDocument: Bool,
                                 completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if let urlOrNil, SymbolicLinks.isLink(urlOrNil) {
            // (A link has taken the place of the file that was open.) It
            // opens what it leads to, as ever, and a launch asks nothing.
            SymbolicLinks.follow(urlOrNil, in: nil, on: nil, asks: false) { outcome in
                if case .file(let file) = outcome, !SymbolicLinks.isLink(file) {
                    self.reopenDocument(for: file, withContentsOf: contentsURL == urlOrNil ? file : contentsURL, display: displayDocument,
                                        completionHandler: completionHandler)
                } else {
                    completionHandler(nil, false, CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: urlOrNil.path]))
                }
            }
            return
        }
        let url = contentsURL.standardizedFileURL
        let added = reopening.insert(url).inserted
        super.reopenDocument(for: urlOrNil, withContentsOf: contentsURL, display: displayDocument) { document, alreadyOpen, error in
            var spare: URL?
            MainActor.assumeIsolated {
                if document == nil { spare = KeptCopies.hold(contentsURL, file: urlOrNil) }
                if added { self.reopening.remove(url) }
                if !alreadyOpen, let document = document as? KiriDocument {
                    document.isBack = true
                    if urlOrNil != contentsURL { document.cameBack(from: contentsURL) }
                }
            }
            // (AppKit deletes a recovery copy in here that it can't open.)
            completionHandler(document, alreadyOpen, error)
            if let spare { MainActor.assumeIsolated { KeptCopies.putBack(spare, at: contentsURL) } }
        }
    }

    /// A window that AppKit brings back. It gives up when the file that
    /// showed is gone; the window still has its other tabs, and maybe
    /// unsaved text of that file (`TabRestoration.standIn`).
    override class func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
                                      completionHandler: @escaping (NSWindow?, (any Error)?) -> Void) {
        super.restoreWindow(withIdentifier: identifier, state: state) { window, error in
            MainActor.assumeIsolated {
                if window == nil, let standIn = TabRestoration.standIn(for: state) {
                    standIn.identifier = identifier
                    completionHandler(standIn, nil)
                } else {
                    completionHandler(window, error)
                }
            }
        }
    }

    // MARK: Quitting

    /// Close All is on: the documents close, and Kiri stays.
    private var closingAll = false

    override func closeAllDocuments(withDelegate delegate: Any?, didCloseAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        closingAll = true
        super.closeAllDocuments(withDelegate: delegate, didCloseAllSelector: didCloseAllSelector, contextInfo: contextInfo)
        closingAll = false
    }

    /// Kiri quits (or closes all documents), and AppKit is about to ask
    /// about unsaved changes. A quit that keeps the session asks only what
    /// `SessionQuit` can't keep.
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?,
                                         didReviewAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        guard !closingAll, SessionQuit.keeping || ReopenAtLaunch.keepsSession else {
            super.reviewUnsavedDocuments(withAlertTitle: title, cancellable: cancellable, delegate: delegate,
                                         didReviewAllSelector: didReviewAllSelector, contextInfo: contextInfo)
            return
        }
        SessionQuit.review { [self] reviewed in
            guard let delegate = delegate as? NSObject, let didReviewAllSelector, delegate.responds(to: didReviewAllSelector) else { return }
            typealias Answer = @convention(c) (NSObject, Selector, NSDocumentController, Bool, UnsafeMutableRawPointer?) -> Void
            unsafeBitCast(delegate.method(for: didReviewAllSelector), to: Answer.self)(delegate, didReviewAllSelector, self, reviewed, contextInfo)
        }
    }

    /// The file at `url` did not open after all.
    func forgetGlance(at url: URL) { glanced.remove(url.standardizedFileURL) }

    override func noteNewRecentDocumentURL(_ url: URL) {
        if glanced.contains(url.standardizedFileURL) { return }
        if url.remote != nil {
            RecentDocuments.shared.noteRemote(url)
            return
        }
        #if DEBUG || KIRI_SELFTEST
        selfTestNoted.append(url.standardizedFileURL)
        // A test launch opens temporary files by the dozen: they stay out
        // of the person's Open Recent, which every copy of Kiri shares.
        if SelfTest.isTestLaunch {
            if RecentDocuments.selfTestSystem != nil { RecentDocuments.shared.note(url) }
            return
        }
        #endif
        // (First: the list may be read here for the first time, and macOS
        // answers at once only while it has nothing to write.)
        RecentDocuments.shared.note(url)
        super.noteNewRecentDocumentURL(url)
    }

    #if DEBUG || KIRI_SELFTEST
    /// What would have gone into Open Recent, in order: a test launch
    /// leaves the real list alone and reads this instead.
    private(set) var selfTestNoted: [URL] = []
    #endif

    /// A document that closes is noted once more (by AppKit, as it goes),
    /// and one that was only looked at is forgotten after that.
    override func removeDocument(_ document: NSDocument) {
        let url = (document as? KiriDocument)?.place ?? document.fileURL
        super.removeDocument(document)
        if let url, !glanced.isEmpty { glanced.remove(url.standardizedFileURL) }
    }

    /// A file opened by name (⌘O, Open Recent, `kiri`, a drop) that is
    /// showing in a preview tab is there to stay. (The sidebar opens its
    /// files without a window first, and says itself what is kept.)
    override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                               completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if let location = url.remote, !url.hasDirectoryPath {
            openRemote(location, display: displayDocument, completionHandler: completionHandler)
            return
        }
        // A link that AppKit, or anything that opens a file by its name, asks
        // for. macOS opens none itself ("cannot open files in the “symbolic
        // link” format").
        if url.isFileURL, SymbolicLinks.isLink(url) {
            openLink(url, display: displayDocument, from: DocumentWindow.front, completionHandler: completionHandler)
            return
        }
        // A recent folder (Open Recent, the Dock's menu) opens as Open
        // Folder… does: in a window of its own, with its sidebar.
        if displayDocument, Self.isFolder(url) {
            KiriCLI.open(KiriCLI.Request(entries: [.folder(url)]))
            completionHandler(nil, false, nil)
            return
        }
        super.openDocument(withContentsOf: url, display: displayDocument) { document, alreadyOpen, error in
            // (Asked for by name while it is still opening for the preview
            // tab, it is no longer only being looked at.)
            if displayDocument, let document {
                MainActor.assumeIsolated {
                    (document as? KiriDocument)?.wasAskedFor = true
                    if alreadyOpen { PreviewTabs.keep(document) } else { (NSDocumentController.shared as? KiriDocumentController)?.kept(document.fileURL) }
                }
            }
            completionHandler(document, alreadyOpen, error)
        }
    }

    /// Opens a file that something in `window` leads to: a link in its text.
    /// The folder of that window is the one that a symbolic link may lead
    /// into without a question.
    func openDocument(withContentsOf url: URL, from window: NSWindow?,
                      completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if url.isFileURL, SymbolicLinks.isLink(url) {
            openLink(url, display: true, from: window, completionHandler: completionHandler)
        } else {
            openDocument(withContentsOf: url, display: true, completionHandler: completionHandler)
        }
    }

    /// Opens what the symbolic link at `url` leads to. A no to the question,
    /// and a link that leads nowhere, is `userCancelled`: the person has
    /// been told.
    private func openLink(_ url: URL, display: Bool, from window: NSWindow?,
                          completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        let isBack = launching.contains(url.standardizedFileURL)
        SymbolicLinks.follow(url, in: window.flatMap(FolderSessions.session(for:)), on: window, asks: !isBack) { outcome in
            switch outcome {
            case .file(let file) where !SymbolicLinks.isLink(file):
                if isBack { self.reopensQuietly(file) }
                self.openDocument(withContentsOf: file, display: display) { document, alreadyOpen, error in
                    if isBack { MainActor.assumeIsolated { self.reopened(file) } }
                    completionHandler(document, alreadyOpen, error)
                }
            case .folder(let folder, let isInside):
                SymbolicLinks.open(folder: folder, isInside: isInside, from: window)
                completionHandler(nil, false, nil)
            case .file, .stopped:
                completionHandler(nil, false, CocoaError(.userCancelled))
            }
        }
    }

    /// What `LastOpened` brings back at launch.
    func isLaunching(_ url: URL) -> Bool { !launching.isEmpty && launching.contains(url.standardizedFileURL) }

    /// A file on a host: its tab is there at once, and the file comes into
    /// it. (One that a launch reopens waits until it is asked for.)
    private func openRemote(_ location: RemoteLocation, display: Bool, completionHandler: (NSDocument?, Bool, (any Error)?) -> Void) {
        let url = location.url
        if let open = document(for: url) {
            if display {
                PreviewTabs.keep(open)
                open.showWindows()
            }
            completionHandler(open, true, nil)
            return
        }
        let document = KiriDocument(remote: location)
        let waits = launching.contains(url)
        document.remote?.asksAboutLink = !waits
        if display {
            addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
        }
        completionHandler(document, false, nil)
        if !waits { document.remote?.load() }
    }

    /// Also finds the document of a file on a host (`RemoteLocation.url`).
    override func document(for url: URL) -> NSDocument? {
        guard let location = url.remote else { return super.document(for: url) }
        return documents.first { ($0 as? KiriDocument)?.remote?.location == location }
    }

    override func clearRecentDocuments(_ sender: Any?) {
        super.clearRecentDocuments(sender)
        RecentDocuments.shared.cleared()
    }
}

/// The recent files and folders, newest first: File ▸ Open Recent shows
/// the first `menuCount`, the empty editor's first-run hint the same
/// (`StartHint`), and the command palette all of them.
///
/// macOS keeps the list, and Kiri keeps a copy of it (`local`). Do not read
/// `recentDocumentURLs` after a file was noted: the main thread then waits
/// until macOS has written the list, which can take seconds. The copy is
/// read at launch, and again a while after Kiri comes to the front.
@Observable final class RecentDocuments {
    static let shared = RecentDocuments()
    static let menuCount = 5
    /// How long after Kiri comes to the front the list is read again, and
    /// how long nothing must have been noted then.
    static let readDelay: Duration = .seconds(2), quiet: Duration = .seconds(10)

    private(set) var urls: [URL] = []
    /// Those of this Mac.
    @ObservationIgnored private var local: [URL] = []
    /// The most that macOS keeps (System Settings ▸ Desktop & Dock).
    @ObservationIgnored private var limit = 10
    @ObservationIgnored private var lastNoted: ContinuousClock.Instant?
    @ObservationIgnored private var reading: Task<Void, Never>?

    private init() {
        read()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RecentDocuments.shared.readSoon() }
        }
    }

    /// `url` was opened, or closed: it is the newest.
    func note(_ url: URL) {
        lastNoted = .now
        local = RecentList.noting(url, in: local, limit: limit)
        show()
    }

    /// The same for one on a host.
    func noteRemote(_ url: URL) {
        RemoteRecents.note(url, before: local.first)
        show()
    }

    func cleared() {
        lastNoted = .now
        local = []
        RemoteRecents.clear()
        show()
    }

    /// The remote ones changed.
    func show() {
        let now = RemoteRecents.merged(with: local)
        if now != urls { urls = now }
    }

    /// Takes over what macOS has. Something else can change its list:
    /// another copy of Kiri, System Settings, a file that got another name.
    private func read() {
        local = Self.system()
        limit = NSDocumentController.shared.maximumRecentDocumentCount
        show()
    }

    /// Reads the list again, unless a file was noted a moment ago: Kiri
    /// comes to the front with each file that Finder opens in it.
    private func readSoon() {
        reading?.cancel()
        reading = Task {
            try? await Task.sleep(for: Self.readDelay)
            guard !Task.isCancelled, lastNoted.map({ ContinuousClock.now - $0 >= Self.quiet }) ?? true else { return }
            read()
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// A test launch has no recent files: its own never go in the person's
    /// list, and the person's aren't shown. A test that sets this has a
    /// list of its own, to which what it opens is added.
    static var selfTestSystem: [URL]?
    /// How often the list of macOS was asked for.
    private(set) static var selfTestReads = 0

    private static func system() -> [URL] {
        selfTestReads += 1
        return SelfTest.isTestLaunch ? selfTestSystem ?? [] : NSDocumentController.shared.recentDocumentURLs
    }

    /// The test's list starts (or ends, with nil).
    func selfTestFollow(_ list: [URL]?) {
        Self.selfTestSystem = list
        lastNoted = nil
        read()
    }

    func selfTestBecomeActive() { readSoon() }
    #else
    private static func system() -> [URL] { NSDocumentController.shared.recentDocumentURLs }
    #endif

    /// What Open Recent and the hint list.
    var latest: [URL] { Array(urls.prefix(Self.menuCount)) }

    /// How `urls` are listed: by name, two of a name with their folders
    /// ("notes.md — a"), as tabs are told apart.
    static func titles(_ urls: [URL]) -> [String] {
        let folders = TabNames.details(titles: urls.map(\.lastPathComponent), paths: urls.map(\.path))
        return zip(urls, folders).map { url, folder in
            // One on a host says which.
            if let remote = url.remote { return "\(remote.name) — \([remote.hostName, folder].compactMap { $0 }.joined(separator: ", "))" }
            return folder.map { "\(url.lastPathComponent) — \($0)" } ?? url.lastPathComponent
        }
    }

    /// Opens a recent file in a tab of the front window, or a recent
    /// folder in a window of its own.
    static func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            MainActor.assumeIsolated {
                // (Not Cancel on "Open it read-only?".)
                if let error, (error as? CocoaError)?.code != .userCancelled { _ = NSApp.presentError(error) }
            }
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// The self-test shows a list of its own: its files never go into the
    /// real one.
    func selfTestShow(_ list: [URL]) { urls = list }
    #endif
}
