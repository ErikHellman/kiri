#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// The apps of a Mac that isn't there: every test launch gets this in
/// place of macOS (`DefaultApps`), so no test and no picture can change
/// which app opens the person's files, or make macOS ask about it.
final class PretendApps: DefaultAppSystem {
    static let names = ["com.apple.TextEdit": "TextEdit", "com.apple.Console": "Console", "com.apple.dt.Xcode": "Xcode",
                        "com.apple.iWork.Numbers": "Numbers", "com.apple.Terminal": "Terminal", DefaultApps.kiri: "Kiri"]
    /// The types that aren't "test.<extension>": extensions that share one,
    /// and a video.
    static let types: [String: String?] = ["text": "test.txt", "markdown": "test.md", "yml": "test.yaml", "mjs": "test.js", "tsx": nil]

    var apps: [String: String] = ["test.txt": "com.apple.TextEdit", "test.log": "com.apple.Console", "test.csv": "com.apple.iWork.Numbers",
                                  "test.sh": "com.apple.Terminal", "test.md": "com.apple.dt.Xcode", "test.json": "com.apple.dt.Xcode",
                                  "test.yaml": "com.apple.dt.Xcode", "test.xml": "com.apple.dt.Xcode", "test.swift": "com.apple.dt.Xcode",
                                  "test.py": "com.apple.dt.Xcode"]
    var installed = Set(PretendApps.names.keys)
    /// The types for which the person presses Keep in macOS' question.
    var kept: Set<String> = []
    /// What was asked of macOS, in order.
    private(set) var asked: [String] = []

    func type(of fileExtension: String) -> String? {
        if let known = Self.types[fileExtension] { return known }
        return "test.\(fileExtension)"
    }

    func app(for type: String) -> OpeningApp? { apps[type].flatMap(named) }
    func app(id: String) -> OpeningApp? { installed.contains(id) ? named(id) : nil }
    private func named(_ id: String) -> OpeningApp? { Self.names[id].map { OpeningApp(id: id, name: $0) } }

    func open(_ type: String, in id: String) async -> Bool {
        asked.append("\(type) \(Self.names[id] ?? id)")
        try? await Task.sleep(for: .milliseconds(20))
        guard !kept.contains(type) else { return false }
        apps[type] = id
        return true
    }
}

extension SelfTest {
    /// Settings ▸ Default app, on a pretend Mac (`PretendApps`): nothing
    /// changes until a button is pressed, a press asks macOS once for each
    /// type that isn't Kiri's yet, Undo gives each back to the app it had,
    /// and what the person keeps in macOS' question stays and is said.
    /// Part of `-KiriSettingsTest YES`.
    static func defaultAppChecks(_ settings: NSWindow) async {
        let model = DefaultApps.shared, mac = PretendApps(), before = mac.apps
        report(model.system is PretendApps, "a test launch never reads or changes this Mac's default apps")
        // A panel too tall for the screen moves into a scroll view as Settings
        // opens: its rows appear twice, and the first ones disappear.
        report(model.followsFinder, "while Settings is open, Default app reads the apps again when Kiri comes to the front")
        model.testStart(mac)
        defer { model.testStart(PretendApps()) }
        await settle(150)

        func names() -> [String] { accessibilityElements(of: settings).flatMap { [$0.name, $0.value] } }
        func press(_ name: String, in window: NSWindow) async -> Bool {
            guard let button = accessibilityElements(of: window).first(where: { $0.name == name && $0.role == NSAccessibility.Role.button.rawValue })
            else { return false }
            button.press()
            for _ in 0..<100 { await settle(20); if model.working.isEmpty { break } }
            await settle(150)
            return true
        }

        let summary = "TextEdit, Xcode and Console open these files now."
        report(names().contains(summary) && mac.asked.isEmpty,
               "Default app says what opens the text files and asks macOS to change nothing (\(names().filter { $0.contains("open") }), \(mac.asked))")

        // The whole group, except what the person keeps in macOS' question.
        mac.kept = ["test.log"]
        var pressed = await press("Use Kiri for Text and Markdown", in: settings)
        report(pressed && mac.asked == ["test.txt Kiri", "test.md Kiri", "test.log Kiri"] && mac.apps["test.txt"] == DefaultApps.kiri
               && mac.apps["test.log"] == before["test.log"],
               "Use Kiri asks macOS once for each type of the group, and Keep leaves that type as it was (\(mac.asked))")
        report(names().contains("macOS did not change Logs.") && names().contains("Kiri opens Plain text and Markdown. Console opens the others."),
               "what stayed as it was is said (\(names().filter { $0.contains("macOS did") || $0.contains("Kiri opens") }))")

        // Again: only the one that is left.
        mac.kept = []
        pressed = await press("Use Kiri for Text and Markdown", in: settings)
        report(pressed && mac.asked.count == 4 && mac.asked.last == "test.log Kiri" && !names().contains("macOS did not change Logs."),
               "pressing it again asks only about the type that is left (\(mac.asked.dropFirst(3)))")

        pressed = await press("Undo for Text and Markdown", in: settings)
        report(pressed && mac.apps == before && model.historyForTests.apps.isEmpty, "Undo gives each type back to the app it had (\(mac.asked.dropFirst(4)))")

        await defaultAppSheetChecks(settings, mac, press)

        // Given to Kiri here, then to another app in Finder: nothing to undo.
        await model.use([DefaultAppGroup.data.files[0]], in: .data)
        let undoable = model.states["csv"]?.previous == "Numbers"
        mac.apps["test.csv"] = "com.apple.TextEdit"
        model.refresh()
        let forgotten = model.states["csv"]?.previous == nil && model.historyForTests.apps.isEmpty
        // An app that is gone can't have its files back.
        await model.use([DefaultAppGroup.data.files[0]], in: .data)
        mac.installed.remove("com.apple.TextEdit")
        model.refresh()
        report(undoable && forgotten && model.states["csv"]?.isKiri == true && model.states["csv"]?.previous == nil,
               "a type given to another app in Finder, or whose app is gone, has no Undo (\(undoable), \(forgotten), \(model.states["csv"]?.previous ?? "none"))")
        let started = ContinuousClock.now
        for file in DefaultAppGroup.all.flatMap(\.files) {
            let real = LaunchServices()
            if let type = real.type(of: file.fileExtension) { _ = real.app(for: type) }
        }
        print("SELFTEST info reading this Mac's default apps takes \(ContinuousClock.now - started)")
    }

    /// Choose…: a sheet with each file of the group.
    private static func defaultAppSheetChecks(_ settings: NSWindow, _ mac: PretendApps, _ press: @MainActor (String, NSWindow) async -> Bool) async {
        let count = mac.asked.count
        _ = await press("Choose for Source code", settings)
        for _ in 0..<40 where settings.attachedSheet == nil { await settle(25) }
        guard let sheet = settings.attachedSheet else { report(false, "Choose… opens a sheet"); return }
        await settle(400)
        let buttons = accessibilityElements(of: sheet).map(\.name)
        report(buttons.contains("Use Kiri for Swift") && !buttons.contains("Use Kiri for TSX") && mac.asked.count == count,
               "Choose… lists the languages one by one, without a type that is a video to macOS (\(buttons.filter { $0.hasPrefix("Use Kiri") }))")
        let used = await press("Use Kiri for Swift", sheet)
        let took = mac.apps["test.swift"] == DefaultApps.kiri && mac.apps["test.py"] == "com.apple.dt.Xcode"
        let undone = await press("Undo for Swift", sheet)
        report(used && took && undone && mac.apps["test.swift"] == "com.apple.dt.Xcode",
               "a language goes to Kiri alone, and back (\(mac.asked.dropFirst(count)))")
        _ = await press("Done", sheet)
        for _ in 0..<40 where settings.attachedSheet != nil { await settle(25) }
        report(settings.attachedSheet == nil && settings.isVisible, "Done closes the sheet, and Settings stays")
    }
}
#endif
