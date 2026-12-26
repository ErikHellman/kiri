import AppKit
import KiriKit
import SwiftUI

/// Kiri ▸ About Kiri: the version, and where to get help (the website, the
/// issues on GitHub, and the feedback form).
///
/// Kiri's own window in place of the panel of macOS, so that it has the
/// theme, the appearance and the font of every other Kiri window. It is made
/// when it is asked for: a SwiftUI scene would be one more at each launch.
enum AboutWindow {
    static let windowID = "about"
    private static var window: NSWindow?

    static func show() {
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: AboutView.width, height: 400),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        let host = NSHostingController(rootView: AppearanceRoot {
            AboutView { [weak window] in window?.close() }
        })
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.title = "About Kiri"
        window.identifier = NSUserInterfaceItemIdentifier(windowID)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        // At its own size before centering, so it is centered as it shows.
        window.setContentSize(host.view.fittingSize)
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        Telemetry.screen("About")
    }
}

struct AboutView: View {
    static let width: CGFloat = 320
    static let website = URL(string: "https://kiri.hellsoft.se")!
    static let issues = URL(string: "https://github.com/ErikHellman/kiri/issues")!
    static let versionText = "Version \(Updater.version)"

    let close: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                // The icon of the theme that shows, as in the Dock.
                if let icon = Bundle.main.image(forResource: "ThemeIcon-\(Honey.theme.id)") {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 112, height: 112)
                        .accessibilityHidden(true)
                }
                Text("Kiri")
                    .font(.honey(.largeTitle, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                // Selectable: a report of a problem needs it.
                Text(Self.versionText)
                    .font(.honey(.subheadline)).foregroundStyle(Color.honeyMuted)
                    .textSelection(.enabled)
            }

            VStack(spacing: 12) {
                Text("Need help, found a problem or have an idea?")
                    .font(.honey(.subheadline)).foregroundStyle(Color.honeyMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HoneyGlassGroup {
                    VStack(spacing: Honey.gap) {
                        button("Kiri Website", systemImage: "globe", help: Self.website.absoluteString) {
                            DocumentLink.open(Self.website, from: nil)
                        }
                        button("Issues on GitHub", systemImage: "ladybug", help: Self.issues.absoluteString) {
                            DocumentLink.open(Self.issues, from: nil)
                        }
                        // The form comes in this window's place.
                        button("Send Feedback…", systemImage: "bubble.left", help: "Write to the maker of Kiri. No account needed.") {
                            close()
                            FeedbackWindow.show()
                        }
                    }
                }
            }

            Text("Made with honey in Sweden\nby Hellman Software AB")
                .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding([.horizontal, .bottom], 22)
        .frame(width: Self.width)
        .honeyCanvas()
        .escapeCloses(close)
    }

    private func button(_ title: String, systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).frame(maxWidth: .infinity)
        }
        .buttonStyle(.honeyGlass)
        .help(help)
    }
}
