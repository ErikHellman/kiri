import AppKit
import KiriKit

/// "Open in Kiri" in the context menu of a folder, in Finder and in other
/// apps that offer services for folders. Finder has no Open With for a
/// folder, so this is a macOS service: `NSServices` in App/project.yml
/// declares it, and macOS starts Kiri when it isn't running. (The person
/// turns it off in System Settings, with the other services.)
final class FinderService: NSObject {
    private static let shared = FinderService()

    /// From now on macOS may call the service, at once if Kiri was started
    /// for it. Not in a test launch: it must not take a folder that the
    /// person sends to their own Kiri.
    static func start() {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { return }
        #endif
        NSApp.servicesProvider = shared
    }

    /// The service itself: `NSMessage` in `NSServices` names this method.
    @objc(openInKiri:userData:error:)
    func openInKiri(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard Self.open(pasteboard) else {
            error.pointee = "Kiri found no folder to open."
            return
        }
        // (A test launch stays behind: `SelfTest.stayInTheBackground`.)
        NSApp.activate()
    }

    /// Opens each folder on `pasteboard` in a folder window of its own, as
    /// Open Folder… does. False if there is none.
    static func open(_ pasteboard: NSPasteboard) -> Bool {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let folders = urls.filter(KiriDocumentController.isFolder)
        for folder in folders { RecentDocuments.open(folder) }
        return !folders.isEmpty
    }
}
