import AppKit
import KiriKit

/// Settings ▸ Editor ▸ Reopen at launch: what a launch without a file or a
/// folder brings back.
///
/// macOS has a setting of its own for windows (System Settings ▸ Desktop &
/// Dock ▸ Close windows when quitting an application), and AppKit reads it
/// as `NSQuitAlwaysKeepsWindows`. Kiri writes that key in its own
/// preferences, from this choice, so the choice in Kiri is what counts.
enum ReopenAtLaunch: String, CaseIterable {
    /// Every window with its tabs, and text that isn't saved. Quitting asks
    /// nothing then (`SessionQuit`).
    case allTabs
    /// The last file or folder (`LastOpened`).
    case last
    /// An empty document.
    case nothing

    var label: String {
        switch self {
        case .allTabs: "All tabs"
        case .last: "Last file or folder"
        case .nothing: "Nothing"
        }
    }

    /// AppKit's key: whether a quit keeps the windows for the next launch.
    static let windowsKey = "NSQuitAlwaysKeepsWindows"

    static var choice: ReopenAtLaunch {
        get { UserDefaults.standard.string(forKey: Prefs.reopenKey).flatMap(ReopenAtLaunch.init) ?? .allTabs }
        set {
            set(newValue.rawValue, for: Prefs.reopenKey)
            tellAppKit()
        }
    }

    /// A quit keeps the session. Not in a launch that leaves saved state
    /// alone (`-ApplePersistenceIgnoreState YES`): nothing would bring the
    /// text back, so it asks.
    static var keepsSession: Bool {
        choice == .allTabs && !UserDefaults.standard.bool(forKey: "ApplePersistenceIgnoreState")
    }

    /// Before AppKit restores the windows.
    static func start() {
        takeOverSwitch()
        tellAppKit()
    }

    /// Before version 1.3 the setting was a switch. On (or never touched)
    /// is All tabs. Off is Nothing, unless macOS kept the windows of Kiri
    /// all the same: then they still come back.
    static func takeOverSwitch() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Prefs.reopenKey) == nil,
              defaults.object(forKey: Prefs.reopenSwitchKey) != nil else { return }
        let wasOn = defaults.bool(forKey: Prefs.reopenSwitchKey), macOSKeeps = defaults.bool(forKey: windowsKey)
        set((wasOn || macOSKeeps ? ReopenAtLaunch.allTabs : .nothing).rawValue, for: Prefs.reopenKey)
        set(nil, for: Prefs.reopenSwitchKey)
    }

    private static func tellAppKit() {
        let keeps = choice == .allTabs
        // (Kiri's own value, not one that macOS has for all apps.)
        let own = CFPreferencesCopyValue(windowsKey as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser,
                                         kCFPreferencesAnyHost) as? Bool
        if own != keeps { set(keeps, for: windowsKey) }
    }

    private static func set(_ value: Any?, for key: String) {
        #if DEBUG || KIRI_SELFTEST
        // (A test launch of Kiri itself never writes the person's.)
        if SelfTest.isTestLaunch, SelfTest.isKiriItself { SelfTest.setArgument(key, plist: value); return }
        #endif
        UserDefaults.standard.set(value, forKey: key)
    }
}

extension KiriDocument {
    /// The document is only passing through, and no launch brings it back:
    /// piped input that goes on (`adb logcat | kiri -`), a file that the
    /// `kiri` script made for a request, and a file that `kiri -w` waits
    /// for (a commit message).
    var isPassing: Bool {
        if Waits.shared.isWaiting(on: self) { return true }
        guard remote == nil, let fileURL else { return false }
        if (NSDocumentController.shared as? KiriDocumentController)?.isStream(fileURL) == true { return true }
        // (The name first: standardizing asks the disk, which can be slow.)
        let folder = KiriCLI.requestDirectory
        guard fileURL.path.contains("/\(folder.lastPathComponent)/") else { return false }
        let requests = folder.standardizedFileURL.path + "/"
        return fileURL.standardizedFileURL.path.hasPrefix(requests)
    }

    /// Unsaved text (or marks, or bytes) that a quit can't keep, so it has
    /// to ask: what took sudo to read stays off this Mac's disk, a large PDF
    /// or file in hex has no recovery copy, and `kiri -w` waits for an answer.
    var asksAtQuit: Bool {
        guard isDocumentEdited else { return false }
        return remote?.needsSudoToRead == true || isTooLargeToRecover || isPassing
    }

    /// The recovery copy on disk isn't there, or older than the text.
    var needsRecoveryCopy: Bool {
        // (Text from `kiri -` counts as saved, and is nowhere but here.)
        guard isDocumentEdited || place == nil && holdsText && !text.isEmpty, !asksAtQuit else { return false }
        guard !isPassing else { return false }
        guard !hasUnautosavedChanges, let copy = autosavedContentsFileURL else { return true }
        return !FileManager.default.fileExists(atPath: copy.path)
    }
}
