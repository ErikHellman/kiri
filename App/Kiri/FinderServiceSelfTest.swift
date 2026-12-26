#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriFinderServiceTest YES` (and part of `-KiriBehaviorTest`): "Open in
/// Kiri" for a folder in Finder (`FinderService`). It calls the service as
/// macOS does, with a pasteboard of its own, and not through macOS: a
/// request there could reach the person's Kiri. Folders open in folder
/// windows of their own, anything else opens nothing and is an error, and a
/// launch for the service isn't one that reopens the last file.
extension SelfTest {
    static func finderServiceStage() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-finder-service-test-\(getpid())")
            .resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: dir)
        let folders = ["one", "two"].map { dir.appendingPathComponent($0, isDirectory: true) }
        for folder in folders { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = dir.appendingPathComponent("notes.txt")
        try? Data("Notes\n".utf8).write(to: file)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }

        // What Info.plist says, which macOS reads: a name that is wrong there
        // is an item in Finder's menu that does nothing.
        let info = Bundle.main.infoDictionary ?? [:]
        let declared = (info["NSServices"] as? [[String: Any]])?.first ?? [:]
        let message = declared["NSMessage"] as? String ?? ""
        let service = FinderService()
        report(service.responds(to: Selector((message + ":userData:error:"))) && declared["NSRequiredContext"] != nil
               && declared["NSSendFileTypes"] as? [String] == ["public.folder"],
               "Info.plist declares the service for folders, and its message is the method of FinderService (\(message))")
        let claims = (info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).filter {
            ($0["LSItemContentTypes"] as? [String])?.contains("public.folder") == true
        }
        report(claims.count == 1 && claims.first?["LSHandlerRank"] as? String == "Alternate",
               "Kiri declares folders with the rank Alternate, so it never becomes their default app")
        report(NSApp.servicesProvider == nil, "a test launch takes no request that the person sends to Kiri")

        /// Calls the service with `urls`: the error it gives, and the
        /// folder windows that opened, by the path of their folder.
        func send(_ urls: [URL], expecting count: Int) async -> (error: String?, windows: [String: DocumentNSWindow], others: Int) {
            let before = Set(DocumentWindow.all.map { ObjectIdentifier($0) })
            pasteboard.clearContents()
            if urls.isEmpty { pasteboard.setString("text", forType: .string) } else { pasteboard.writeObjects(urls as [NSURL]) }
            var error: NSString = ""
            service.openInKiri(pasteboard, userData: nil, error: &error)
            var windows: [String: DocumentNSWindow] = [:]
            var others = 0
            // (Nothing is expected: long enough for a window to show up.)
            for _ in 0..<(count == 0 ? 20 : 150) {
                await settle(20)
                let new = DocumentWindow.all.filter { !before.contains(ObjectIdentifier($0)) && $0.tabs.selectedTab != nil }
                let roots = new.compactMap { window in FolderSessions.session(for: window).map { ($0.root.url.path, window) } }
                windows = Dictionary(roots) { first, _ in first }
                others = new.count - windows.count
                if count > 0, new.count >= count { break }
            }
            return (error.length == 0 ? nil : error as String, windows, others)
        }
        func close(_ windows: [String: DocumentNSWindow]) async {
            for window in windows.values { for doc in documents(in: window) { closeTab(of: doc) } }
            await settle(300)
        }

        var result = await send([folders[0]], expecting: 1)
        report(result.error == nil && Array(result.windows.keys) == [folders[0].path] && result.others == 0,
               "a folder opens in a folder window of its own (\(result.windows.keys.sorted()), \(result.others) others)")
        await close(result.windows)

        result = await send(folders, expecting: 2)
        report(result.error == nil && result.windows.keys.sorted() == folders.map(\.path).sorted() && result.others == 0,
               "two folders open in two windows (\(result.windows.keys.sorted()), \(result.others) others)")
        await close(result.windows)

        result = await send([], expecting: 0)
        report(result.error != nil && result.windows.isEmpty && result.others == 0,
               "text opens nothing, and macOS is told why (\(result.error ?? "no error"))")
        result = await send([file, dir.appendingPathComponent("gone.txt")], expecting: 0)
        report(result.error != nil && result.windows.isEmpty && result.others == 0,
               "a file, or something that is gone, opens nothing (\(result.error ?? "no error"))")

        // The launch: the same event for both, except for the mark.
        func event(_ id: AEEventID, mark: OSType? = nil) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let mark { event.setParam(NSAppleEventDescriptor(enumCode: mark), forKeyword: AEKeyword(keyAEPropData)) }
            return event
        }
        let plain = LaunchDocument.simplyOpened(event(kAEOpenApplication))
        let login = LaunchDocument.simplyOpened(event(kAEOpenApplication, mark: OSType(keyAELaunchedAsLogInItem)))
        let forService = LaunchDocument.simplyOpened(event(kAEOpenApplication, mark: OSType(keyAELaunchedAsServiceItem)))
        let forFile = LaunchDocument.simplyOpened(event(kAEOpenDocuments)) || LaunchDocument.simplyOpened(nil)
        report(plain && login && !forService && !forFile,
               "a launch for the service, a file or a request opens only that; a plain launch reopens the last file (\(plain), \(login), \(forService), \(forFile))")
    }
}
#endif
