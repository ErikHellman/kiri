#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriTitleBarTest YES` (and part of `-KiriBehaviorTest`): a
/// double-click on the empty canvas of the top bar zooms, fills or
/// minimizes the window, or does nothing, as System Settings says. The
/// setting is given among this launch's arguments, so the person's own
/// stays as it is.
extension SelfTest {
    static func titleBarStage(_ window: NSWindow) async {
        guard window.occlusionState.contains(.visible), let screen = window.screen else {
            print("SELFTEST SKIP a double-click on the top bar (the window is covered or the screen locked: SwiftUI isn't updating it)")
            fflush(stdout)
            return
        }
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[TitleBarAction.key] as? String
        let start = window.frame
        defer {
            setArgument(TitleBarAction.key, given)
            window.setFrame(start, display: true)
        }
        func wait(_ seconds: Double = 3, until done: () -> Bool) async -> Bool {
            let clock = ContinuousClock()
            let begin = clock.now
            while clock.now - begin < .seconds(seconds) {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return done()
        }
        /// Clicks between the traffic lights and the first button, where
        /// the top bar is empty at any width (posted to this app only).
        func click(_ count: Int) async {
            for number in 1...count {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 86, y: window.frame.height - 26), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: number,
                                                  pressure: type == .leftMouseDown ? 1 : 0) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
            // Longer than a double-click may take, so the next one is its own.
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.3))
        }
        func size() -> String { "\(Int(window.frame.width)) × \(Int(window.frame.height))" }
        func isBig() -> Bool {
            window.frame.width >= screen.visibleFrame.width * 0.9 && window.frame.height >= screen.visibleFrame.height * 0.9
        }

        // The size to come back to, smaller than any screen.
        var small = start
        small.size = NSSize(width: 700, height: 480)
        window.setFrame(small, display: true)
        for (setting, name) in [("Maximize", "zooms"), ("Fill", "fills the screen with")] {
            setArgument(TitleBarAction.key, setting)
            await click(1)
            report(window.frame == small, "one click on the top bar changes nothing (\(setting), \(size()))")
            await click(2)
            report(await wait(until: isBig), "a double-click on the top bar \(name) the window (\(size()))")
            await click(2)
            if setting == "Fill" {
                // macOS does the same with the title bar of any window.
                report(isBig(), "another one leaves it filled (\(size()))")
            } else {
                report(await wait { window.frame == small }, "another one brings its size and place back (\(setting), \(size()))")
            }
            window.setFrame(small, display: true)
        }

        setArgument(TitleBarAction.key, "None")
        await click(2)
        report(window.frame == small && !window.isMiniaturized, "with the setting on Do Nothing it does nothing (\(size()))")

        setArgument(TitleBarAction.key, "Minimize")
        await click(2)
        report(await wait { window.isMiniaturized }, "with the setting on Minimize it minimizes the window")
        window.deminiaturize(nil)
        _ = await wait { !window.isMiniaturized && window.occlusionState.contains(.visible) }
    }
}

#endif
