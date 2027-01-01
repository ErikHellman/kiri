import AppKit
import KiriKit

/// Which tabs are previews. A file clicked once in the folder sidebar
/// shows in the window's preview tab (its title slanted), and the next
/// file clicked takes that tab over, so looking through a folder leaves
/// one tab and not one for each file. A preview becomes a tab like any
/// other when it is kept: by an edit, a save, a double-click on its row
/// or its tab, or Return on its row.
///
/// A preview never has unsaved changes: the first edit keeps it.
enum PreviewTabs {
    /// Posted when a tab becomes a preview or stops being one, so the tab
    /// strips show it in the same turn.
    static let didChange = Notification.Name("KiriPreviewTabsDidChange")

    static func isPreview(_ tab: DocumentTab) -> Bool { tab.preview }

    static func mark(_ tab: DocumentTab) {
        guard !tab.preview else { return }
        tab.preview = true
        NotificationCenter.default.post(name: didChange, object: tab.window)
    }

    /// The preview stays: it is a tab like any other from here on, and
    /// its file a recent document (`KiriDocumentController.kept`).
    static func keep(_ tab: DocumentTab?) {
        guard let tab else { return }
        unmark(tab)
        (NSDocumentController.shared as? KiriDocumentController)?.kept(tab.document.place)
    }

    /// `tab` is not the preview tab any more, whatever becomes of the
    /// document it shows (another may be about to take its place).
    static func unmark(_ tab: DocumentTab) {
        guard tab.preview else { return }
        tab.preview = false
        NotificationCenter.default.post(name: didChange, object: tab.window)
    }

    static func keep(_ document: NSDocument) {
        keep(DocumentWindow.tab(of: document))
    }

    /// The preview among `window`'s tabs, if there is one.
    static func preview(among window: NSWindow) -> DocumentTab? {
        (window as? DocumentNSWindow)?.tabs.list.first { $0.preview }
    }
}

/// Opening a file from the folder sidebar.
enum SidebarOpen {
    /// Where the keyboard is afterwards.
    enum Keyboard {
        /// Where it was (a click).
        case stays
        /// In the sidebar, also when the file shows in another tab (Space).
        case sidebar
        /// In the file's editor (Return).
        case editor
    }

    /// The latest request, and its file: a file that finishes opening
    /// after another was asked for is not shown.
    private static var request = 0
    private static var requested: URL?

    /// Shows `url` among the tabs of `window`, the tab whose sidebar it
    /// was picked in.
    ///
    /// A file that is open already is selected. Otherwise it takes the
    /// place of the document in the window's preview tab, or of an empty
    /// untitled document (what a folder window starts with), in that same
    /// tab: the tab strip keeps its tabs and only a title changes. With
    /// neither, it opens as a new tab after this one. Unless `keep`, the
    /// tab it shows in is the preview from then on.
    ///
    /// - Parameter toSide: Open to the Side (⌥-click, ⌥↩), and from where:
    ///   the file shows on the side without the keyboard, in a tab of its
    ///   own (never the preview tab), and the keyboard goes with it.
    /// - Parameter done: called with the window the file shows in, or nil
    ///   when it could not be opened or another file was asked for first.
    ///
    /// A symbolic link opens what it leads to (`SymbolicLinks`): the real
    /// file, or the folder.
    static func open(_ url: URL, keep: Bool, from window: NSWindow, keyboard: Keyboard = .stays, toSide: SplitSource? = nil,
                     side: SplitLayout.Side? = nil, then done: ((NSWindow?) -> Void)? = nil) {
        // (Before anything else asks the disk about it: that would be the
        // disk of the target.)
        guard SymbolicLinks.isLink(url, in: window) else {
            link = nil
            openFile(url, keep: keep, from: window, keyboard: keyboard, toSide: toSide, side: side, then: done)
            return
        }
        link = url
        let session = FolderSessions.session(for: window)
        var keeps = keep
        let second = keep ? nil : SecondClick(in: window) { keeps = true }
        SymbolicLinks.follow(url, in: session, on: window, isWanted: { link == url }) { outcome in
            second?.end()
            session?.links.refresh()
            switch outcome {
            case .file(let file):
                openFile(file, keep: keeps, from: window, keyboard: keyboard, toSide: toSide, side: side, then: done)
            case .folder(let folder, let isInside):
                SymbolicLinks.open(folder: folder, isInside: isInside, from: window)
                done?(nil)
            case .stopped:
                done?(nil)
            }
        }
    }

    /// The link that was asked for last, unless a file was after it.
    private static var link: URL?

    /// The second click of a double-click on a link, which keeps the file's
    /// tab, can come when the question is up already: the row doesn't get
    /// it then, and no button of the question may.
    private final class SecondClick {
        private var monitor: Any?

        init(in window: NSWindow, then: @escaping () -> Void) {
            let first = ProcessInfo.processInfo.systemUptime
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak window] event in
                guard event.clickCount == 2, event.timestamp - first < NSEvent.doubleClickInterval, let window,
                      event.window === window || event.window === window.attachedSheet else { return event }
                then()
                return window.attachedSheet == nil ? event : nil
            }
        }

        func end() {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
        }
    }

    private static func openFile(_ url: URL, keep: Bool, from window: NSWindow, keyboard: Keyboard, toSide: SplitSource?,
                                 side: SplitLayout.Side?, then done: ((NSWindow?) -> Void)?) {
        let url = url.standardizedFileURL
        request += 1
        requested = url
        let mine = request
        /// The keyboard goes where it was asked to, once `shown` has its
        /// screen (a tab that was just made has not, for a moment).
        func place(in shown: NSWindow, tries: Int = 0) {
            guard keyboard != .stays else { return }
            guard let editor = FrontEditor.shared.editor(in: shown) else {
                if tries < 40 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { place(in: shown, tries: tries + 1) } }
                return
            }
            switch keyboard {
            case .stays: break
            // The window's one sidebar has it, whichever tab shows.
            case .sidebar: if !editor.sidebarHasFocus { editor.sidebarFocusRequest += 1 }
            case .editor: editor.controller?.focus()
            }
        }
        /// `shown` is a tab that was there already: it comes forward (on
        /// the keyboard's side, or to the side asked for). A preview tab
        /// that has just taken the file (`reused`) comes to the keyboard's
        /// side if it showed on the other; a file that shows already gets
        /// the keyboard where it is.
        func finish(_ shown: DocumentTab, reused: Bool = false) {
            if keep { PreviewTabs.keep(shown) }
            guard let window = shown.window else { done?(nil); return }
            if let toSide {
                if !window.tabs.show(shown, on: side ?? window.tabs.keyboardSide?.other ?? .right, source: toSide) {
                    window.tabs.select(shown)
                }
            } else if reused, shown === window.tabs.besideTab, let side = window.tabs.keyboardSide {
                window.tabs.show(shown, on: side, source: .sidebar)
            } else {
                window.tabs.select(shown)
            }
            window.makeKeyAndOrderFront(nil)
            shown.document.remote?.connectIfIdle()
            if toSide == nil { place(in: window) }
            done?(window)
        }
        if let open = NSDocumentController.shared.document(for: url), let shown = DocumentWindow.tab(of: open) {
            finish(shown)
            return
        }
        // A file that is only looked at is not a recent document yet.
        let recents = NSDocumentController.shared as? KiriDocumentController
        if !keep { recents?.glance(at: url) }
        // Without a window: where it shows is decided once it is read.
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { document, alreadyOpen, error in
            MainActor.assumeIsolated {
                if let error {
                    recents?.forgetGlance(at: url)
                    if (error as? CocoaError)?.code != .userCancelled { _ = NSApp.presentError(error) }
                    done?(nil)
                    return
                }
                guard let document = document as? KiriDocument else { recents?.forgetGlance(at: url); done?(nil); return }
                if let shown = DocumentWindow.tab(of: document) {
                    finish(shown)
                    return
                }
                guard mine == request else {
                    // Another file was asked for in the meantime. A document
                    // without a window would stay open unseen. (The same
                    // file asked for again, the second click of a
                    // double-click, is this document: that request shows it.)
                    if !alreadyOpen, requested != url { document.close() }
                    done?(nil)
                    return
                }
                if !NSDocumentController.shared.documents.contains(document) {
                    NSDocumentController.shared.addDocument(document)
                }
                if toSide == nil, let tab = reusableTab(for: window) {
                    // Said first, so the strip shows the new title and
                    // whether it slants in one step.
                    // (The document that is there now is on its way out:
                    // the mark alone changes, and nothing is kept.)
                    let was = PreviewTabs.isPreview(tab)
                    if keep { PreviewTabs.unmark(tab) } else { PreviewTabs.mark(tab) }
                    if DocumentWindow.show(document, in: tab) {
                        finish(tab, reused: true)
                        return
                    }
                    if was { PreviewTabs.mark(tab) } else { PreviewTabs.unmark(tab) }
                }
                // A tab of its own, after the one it was picked in.
                if let host = window as? DocumentNSWindow {
                    WindowPlacement.next = .init(host: host, after: host.tabs.document, toSide: toSide, side: side)
                }
                document.makeWindowControllers()
                WindowPlacement.next = nil
                guard let shown = DocumentWindow.tab(of: document), let shownWindow = shown.window else {
                    document.close()
                    done?(nil)
                    return
                }
                if keep { recents?.kept(url) } else { PreviewTabs.mark(shown) }
                document.showWindows()
                if toSide == nil { place(in: shownWindow) }
                done?(shownWindow)
            }
        }
    }

    /// The tab a file from the sidebar may take over: the preview among
    /// `window`'s tabs, or the tab that shows while it holds nothing (an
    /// untitled document that is empty and unedited).
    private static func reusableTab(for window: NSWindow) -> DocumentTab? {
        if let preview = PreviewTabs.preview(among: window) {
            // Never a tab with unsaved changes: that one is kept instead.
            if preview.document.isDocumentEdited {
                PreviewTabs.keep(preview)
            } else {
                return preview
            }
        }
        if let tab = (window as? DocumentNSWindow)?.tabs.selectedTab,
           tab.document.place == nil, !tab.document.isDocumentEdited, tab.document.text.isEmpty {
            return tab
        }
        return nil
    }
}
