#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

extension SelfTest {
    private static var startedAbout = false

    /// Debug flags of the About window (`AboutWindow`), read when an editor
    /// comes up.
    ///
    /// - `-KiriShowAbout YES`: the window, for a picture of it.
    /// - `-KiriAboutTest YES`: `aboutStage` alone.
    static func aboutFlags(_ textView: NSTextView) -> Bool {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "KiriShowAbout"), !startedAbout {
            startedAbout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AboutWindow.show() }
            return true
        }
        if defaults.bool(forKey: "KiriAboutTest"), !startedAbout {
            startedAbout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let window = textView.window else { report(false, "a window for the About checks"); quit(); return }
                FrontEditor.shared.selfTestMain(window)
                Task { @MainActor in
                    await aboutStage()
                    reportStayedInTheBackground()
                    print("SELFTEST DONE about")
                    fflush(stdout)
                    quit()
                }
            }
            return true
        }
        return false
    }

    /// Kiri ▸ About Kiri: the first item of the menu (and the order and the
    /// keys of the others), one window however often it is chosen, the
    /// version, the pages that its buttons open (never in a browser here),
    /// Send Feedback… and Escape.
    static func aboutStage() async {
        func wait(until done: () -> Bool) async -> Bool {
            for _ in 0..<80 {
                if done() { return true }
                await settle(25)
            }
            return done()
        }
        func windows(_ id: String) -> [NSWindow] {
            NSApp.windows.filter { $0.identifier?.rawValue == id && $0.isVisible }
        }
        func about() -> NSWindow? { windows(AboutWindow.windowID).first }

        guard let main = NSApp.mainMenu, let menu = main.items.first?.submenu else { report(false, "an app menu"); return }
        updateMenu(main)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #if KIRI_APPSTORE
        // (The App Store updates Kiri.)
        let first = ["About Kiri"], noKeys = [""]
        report(!titles.contains { $0.contains("Update") }, "no Check for Updates… in the App Store edition")
        #else
        let first = ["About Kiri", "Check for Updates…"], noKeys = ["", ""]
        #endif
        report(titles.starts(with: first), "About Kiri is first in the Kiri menu (\(titles))")
        // (Between them are the items of macOS: Services, Hide.)
        let own = first + ["Settings…", "Install Command Line Tool…", "Quit Kiri"]
        let items = menu.items.filter { own.contains($0.title) }
        let keys = items.map { $0.keyEquivalent.isEmpty ? "" : ($0.keyEquivalentModifierMask == .command ? "⌘" : "?") + $0.keyEquivalent }
        report(items.map(\.title) == own && keys == noKeys + ["⌘,", "", "⌘q"] && titles.last == "Quit Kiri",
               "Kiri's own items are in their order, with their keys, and Quit is last (\(zip(items.map(\.title), keys).map { "\($0) \($1)" }))")
        guard let i = menu.items.firstIndex(where: { $0.title == "About Kiri" }) else { return }
        menu.performActionForItem(at: i)
        guard await wait(until: { about() != nil }), let window = about() else {
            report(false, "Kiri ▸ About Kiri opens the window"); return
        }
        menu.performActionForItem(at: i)
        await settle(300)
        report(windows(AboutWindow.windowID).count == 1, "chosen again, About Kiri is still one window")

        if let content = window.contentView {
            let fitting = content.fittingSize.height
            report(abs(fitting - content.frame.height) < 1.5,
                   "the window is as tall as its content (\(Int(content.frame.height)) pt, the content \(Int(fitting)) pt)")
        }
        await wakeAccessibility()
        let words = accessibilityElements(of: window).flatMap { [$0.name, $0.value] }
        report(words.contains(AboutView.versionText), "the window has the version (\(AboutView.versionText))")

        func press(_ name: String) async -> Bool {
            await wakeAccessibility()
            guard let button = accessibilityElements(of: window).first(where: { $0.name == name }) else { return false }
            button.press()
            return true
        }
        for (name, page) in [("Kiri Website", "https://kiri.hellsoft.se"),
                             ("Issues on GitHub", "https://github.com/ErikHellman/kiri/issues")] {
            var opened: [URL] = []
            DocumentLink.openedForTests = { opened.append($0) }
            let pressed = await press(name)
            _ = await wait { !opened.isEmpty }
            DocumentLink.openedForTests = nil
            report(pressed && opened.map(\.absoluteString) == [page], "\(name) opens \(page) (\(opened))")
        }

        let pressed = await press("Send Feedback…")
        let swapped = await wait { about() == nil && !windows(FeedbackWindow.windowID).isEmpty }
        report(pressed && swapped, "Send Feedback… opens the feedback form in place of About Kiri")
        windows(FeedbackWindow.windowID).forEach { $0.close() }

        AboutWindow.show()
        if await wait(until: { about() != nil }), let again = about() {
            await settle(300)
            await typeKeys("\u{1b}", in: again, anywhere: true)
            report(await wait { about() == nil }, "Escape closes About Kiri")
        } else {
            report(false, "About Kiri opens again")
        }
    }
}
#endif
