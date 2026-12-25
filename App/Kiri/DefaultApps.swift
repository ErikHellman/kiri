import AppKit
import KiriKit
import Observation
import UniformTypeIdentifiers

/// An app that opens files: its bundle identifier and its name.
struct OpeningApp: Equatable {
    let id: String
    let name: String
}

/// What `DefaultApps` asks of macOS. The self-tests have one of their own,
/// as the real one changes the person's Mac.
protocol DefaultAppSystem {
    /// The type of files with this extension, nil when they aren't text to
    /// macOS (a video, a picture).
    func type(of fileExtension: String) -> String?
    /// The app that opens files of `type`.
    func app(for type: String) -> OpeningApp?
    /// The installed app with this bundle identifier.
    func app(id: String) -> OpeningApp?
    /// Makes that app open files of `type`. macOS may ask the person first.
    /// False when it reports that it didn't.
    func open(_ type: String, in id: String) async -> Bool
}

/// macOS itself.
struct LaunchServices: DefaultAppSystem {
    func type(of fileExtension: String) -> String? {
        guard let type = UTType(filenameExtension: fileExtension),
              !type.conforms(to: .audiovisualContent), !type.conforms(to: .image) else { return nil }
        return type.identifier
    }

    func app(for type: String) -> OpeningApp? {
        guard let type = UTType(type), let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        return Self.app(at: url)
    }

    func app(id: String) -> OpeningApp? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return Self.app(at: url)
    }

    func open(_ type: String, in id: String) async -> Bool {
        // This copy of Kiri, not another one that macOS knows.
        let app = id == DefaultApps.kiri ? Bundle.main.bundleURL : NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        guard let app, let type = UTType(type) else { return false }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { error in done.resume(returning: error == nil) }
        }
    }

    private static func app(at url: URL) -> OpeningApp? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return OpeningApp(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
    }
}

/// Settings ▸ Default app: which files a double-click in Finder opens in
/// Kiri. Kiri never becomes the default app by itself (Info.plist only
/// offers it, as an alternate). It changes a type only for a button the
/// person pressed, and then keeps which app had it, for Undo. The other
/// apps stay in Finder's Open With.
///
/// Nothing here runs before Settings opens.
@Observable final class DefaultApps {
    static let shared = DefaultApps()
    static let kiri = Bundle.main.bundleIdentifier ?? "se.hellsoft.kiri"

    /// What opens each file, by `DefaultAppFile.id`. A file macOS takes for
    /// something else than text is missing.
    private(set) var states: [String: DefaultAppState] = [:]
    /// The files of a press that is still being carried out: macOS may be
    /// asking about one.
    private(set) var working: Set<String> = []
    /// What macOS left as it was in the last press, by group.
    private(set) var notes: [String: String] = [:]
    /// Kiri runs from its disk image, or from where macOS put a copy of a
    /// download it doesn't trust yet: a place that is gone tomorrow.
    private(set) var mustMove = false

    @ObservationIgnored var system: any DefaultAppSystem
    /// Which app each type had before Kiri (bundle identifiers).
    @ObservationIgnored private var history: DefaultAppHistory
    @ObservationIgnored private var observer: Any?
    /// How many copies of the rows are up. Settings that is too tall for the
    /// screen moves its panel into a scroll view as it opens: the new rows
    /// appear before the old ones disappear.
    @ObservationIgnored private var shown = 0

    private init() {
        #if DEBUG || KIRI_SELFTEST
        // A test launch never sees, and never changes, this Mac's apps.
        if SelfTest.isTestLaunch {
            system = PretendApps()
            history = DefaultAppHistory()
            refresh()
            return
        }
        #endif
        system = LaunchServices()
        history = DefaultAppHistory(UserDefaults.standard.dictionary(forKey: Prefs.defaultAppHistoryKey) as? [String: String] ?? [:])
    }

    /// The rows of Settings came up: reads what opens the files, now and
    /// whenever Kiri comes back to the front (Finder can change it too).
    func appeared() {
        shown += 1
        guard shown == 1 else { return }
        refresh()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DefaultApps.shared.refresh() }
        }
    }

    func disappeared() {
        shown -= 1
        guard shown == 0 else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        notes = [:]
    }

    func states(of group: DefaultAppGroup) -> [DefaultAppState] { group.files.compactMap { states[$0.id] } }

    func refresh() {
        // (A press reads its own files as it goes, and all at its end.)
        guard working.isEmpty else { return }
        mustMove = (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        var now: [String: DefaultAppState] = [:]
        var seen: Set<String> = []
        for file in DefaultAppGroup.all.flatMap(\.files) {
            // Two files can be of one type on some Macs: the first has it.
            guard let type = system.type(of: file.fileExtension), seen.insert(type).inserted else { continue }
            now[file.id] = state(of: file, type: type)
        }
        if now != states { states = now }
        save()
    }

    private func state(of file: DefaultAppFile, type: String) -> DefaultAppState {
        let app = system.app(for: type)
        history.opens(type, in: app?.id, kiri: Self.kiri)
        return DefaultAppState(file: file, type: type, extensions: [file.fileExtension] + file.more.filter { system.type(of: $0) == type },
                               app: app?.name, isKiri: app?.id == Self.kiri,
                               previous: history[type].flatMap { system.app(id: $0)?.name })
    }

    // MARK: Changing it

    /// Kiri opens these files from now on.
    func use(_ files: [DefaultAppFile], in group: DefaultAppGroup) async {
        await change(files.filter { states[$0.id]?.isKiri == false }, in: group) { [self] state in
            let before = system.app(for: state.type)
            guard await system.open(state.type, in: Self.kiri), await opens(state.type, in: Self.kiri) else { return false }
            history.tookOver(state.type, from: before?.id)
            return true
        }
    }

    /// The app that had these files before Kiri gets them back.
    func undo(_ files: [DefaultAppFile], in group: DefaultAppGroup) async {
        await change(files.filter { states[$0.id]?.previous != nil }, in: group) { [self] state in
            guard let before = history[state.type] else { return false }
            guard await system.open(state.type, in: before) else { return false }
            return await opens(state.type, in: before)
        }
    }

    /// One file after the other, as macOS asks about each.
    private func change(_ files: [DefaultAppFile], in group: DefaultAppGroup,
                        _ step: @MainActor (DefaultAppState) async -> Bool) async {
        guard working.isEmpty, !files.isEmpty else { return }
        working = Set(files.map(\.id))
        notes[group.id] = nil
        var unchanged: [String] = []
        for file in files {
            guard let state = states[file.id] else { continue }
            if await step(state) == false { unchanged.append(file.name) }
            states[file.id] = self.state(of: file, type: state.type)
            working.remove(file.id)
            save()
        }
        working = []
        if !unchanged.isEmpty { notes[group.id] = DefaultAppText.unchanged(unchanged) }
        refresh()
    }

    /// macOS may need a moment before it answers with the new app.
    private func opens(_ type: String, in id: String) async -> Bool {
        for _ in 0..<20 {
            if system.app(for: type)?.id == id { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func save() {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { return }
        #endif
        let key = Prefs.defaultAppHistoryKey, d = UserDefaults.standard
        guard (d.dictionary(forKey: key) as? [String: String] ?? [:]) != history.apps else { return }
        if history.apps.isEmpty { d.removeObject(forKey: key) } else { d.set(history.apps, forKey: key) }
    }

    #if DEBUG || KIRI_SELFTEST
    /// Starts over with `system`, for a check.
    func testStart(_ system: any DefaultAppSystem) {
        self.system = system
        history = DefaultAppHistory()
        notes = [:]
        refresh()
    }
    var historyForTests: DefaultAppHistory { history }
    /// Settings is open, and Kiri coming to the front reads the apps again.
    var followsFinder: Bool { observer != nil }
    #endif
}
