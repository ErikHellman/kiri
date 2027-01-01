import KiriKit
import KiriMarkdown
import SwiftUI

/// Persisted preferences (UserDefaults keys and helpers).
enum Prefs {
    /// Light, dark or system (`HoneyTheme`); shown as "Appearance".
    static let themeKey = "theme"
    /// The color theme's id (`Honey.Theme`), e.g. "honey" or "tide".
    static let colorThemeKey = "colorTheme"
    /// The font of the interface and the previews (`InterfaceFont`,
    /// `Honey.Typeface`), absent for Nunito.
    static let interfaceFontKey = "interfaceFont"
    static let motionKey = "motion"
    static let textScaleKey = "textScale"
    static let wrapLinesKey = "wrapLines"
    static var wrapLines: Bool { UserDefaults.standard.object(forKey: wrapLinesKey) as? Bool ?? true }
    /// The line numbers left of a text (View ▸ Show Line Numbers); absent
    /// means on. The marks of git changes and the arrows of folding stay.
    static let lineNumbersKey = "lineNumbers"
    static var lineNumbers: Bool { UserDefaults.standard.object(forKey: lineNumbersKey) as? Bool ?? true }
    /// What a file indents with when nothing else decides it
    /// (`IndentStyle.stored`: 0 for tabs, else the spaces); absent means tabs.
    static let indentKey = "indent"
    static var indent: IndentStyle { IndentStyle(stored: UserDefaults.standard.integer(forKey: indentKey)) }
    /// Return, Tab, Backspace and Paste know the lists, quotes and links of
    /// a Markdown file (`MarkdownEditing`); absent means on.
    static let smartMarkdownKey = "smartMarkdown"
    static var smartMarkdown: Bool { UserDefaults.standard.object(forKey: smartMarkdownKey) as? Bool ?? true }
    /// The `#` headings of a Markdown text are larger than the text around
    /// them (`SyntaxHighlighter`); absent means on.
    static let largerHeadingsKey = "largerHeadings"
    static var largerHeadings: Bool { UserDefaults.standard.object(forKey: largerHeadingsKey) as? Bool ?? true }
    static let typingAnimationsKey = "typingAnimations"
    /// The gutter marks lines changed since the last commit (View ▸ Git
    /// Changes, `EditorChanges`); absent means on.
    static let gitChangesKey = "gitChanges"
    /// The editor's font family (`EditorFont`), absent for SF Mono.
    static let editorFontKey = "editorFont"
    /// How wide the folder sidebar is, in points (`SidebarWidth`): set by
    /// dragging its edge, absent until then.
    static let sidebarWidthKey = "sidebarWidth"
    /// The color of the next mark on a PDF (`MarkColor`), absent for yellow.
    static let markColorKey = "annotationColor"
    /// The size of the next text box's text, in points, absent for 14.
    static let textBoxSizeKey = "annotationTextSize"
    /// The width of the pen's lines, the last one picked (`PenWidth`).
    static let penWidthKey = "annotationPenWidth"
    /// Anonymous crash and hang reports (`Telemetry`); absent means on.
    static let crashReportsKey = "crashReports"
    /// Anonymous usage analytics (`Telemetry`); absent means on.
    static let analyticsKey = "usageAnalytics"
    /// What a preview does with pictures and media from the internet or
    /// from outside the document's folder (`PreviewExternalContent`);
    /// absent means ask.
    static let previewExternalKey = "previewExternalContent"
    /// How wide the text of a preview gets (`PreviewWidth`); absent means
    /// standard.
    static let previewWidthKey = "previewWidth"
    /// A Markdown text and the preview beside it scroll together (View ▸
    /// Sync Scrolling, `ScrollSync`); absent means on.
    static let syncScrollingKey = "syncScrolling"
    /// What a plain launch brings back (`ReopenAtLaunch`); absent means
    /// all tabs.
    static let reopenKey = "reopenChoice"
    /// The switch it was before version 1.3: read once
    /// (`ReopenAtLaunch.takeOverSwitch`).
    static let reopenSwitchKey = "reopenAtLaunch"
    /// A folder opens with the subfolders that were open the last time
    /// (`FolderExpansion`); absent means on.
    static let reopenSubfoldersKey = "reopenSubfolders"
    /// What's new after an update (`WhatsNew`); absent means on.
    static let whatsNewKey = "whatsNewAfterUpdates"
    /// The version whose notes What's new last showed, or that last
    /// launched with none to show ("0.3.2").
    static let whatsNewSeenKey = "whatsNewSeenVersion"
    /// Which app each type of file had before Kiri became its default app
    /// (`DefaultApps`): bundle identifiers by type, for Undo.
    static let defaultAppHistoryKey = "defaultAppsBefore"
    /// The one question for feedback (`FeedbackAsk`, `FeedbackAskPlan`): on
    /// how many days a file opened, the last of them, and that it is over.
    static let askDaysKey = "feedbackAskDays"
    static let askLastDayKey = "feedbackAskLastDay"
    static let askedKey = "feedbackAsked"
    /// What Ask AI works with (`AISettings`, `AIMode`): absent until the
    /// person has answered the notice at its first use. The address and the
    /// model of their own server. (Its API key is in the Keychain.)
    static let aiModeKey = "aiMode"
    static let aiServerKey = "aiServer"
    static let aiModelKey = "aiModel"

    /// Editor text size steps for ⌘+ / ⌘- (the interface keeps its size).
    static let textScales: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.4, 1.6, 1.8, 2]

    /// (A pinch can go past the steps: from there these never go the other way.)
    static func bigger(_ s: Double) -> Double { textScales.first { $0 > s + 0.001 } ?? max(s, textScales[textScales.count - 1]) }
    static func smaller(_ s: Double) -> Double { textScales.last { $0 < s - 0.001 } ?? min(s, textScales[0]) }
}

/// Kiri ▸ Settings…, in six panes: General (`GeneralPane`), Appearance
/// (`AppearancePane`), Editor (`EditorPane`), Files (`FilesPane`), every
/// command's key (`ShortcutsPane`), and what Ask AI works with (`AIPane`).
/// All are as tall as the tallest one (`PaneStack`), so the window keeps its
/// size from pane to pane.
struct SettingsView: View {
    static let windowID = "settings"
    static let paneWidth: CGFloat = 600

    @State private var navigation = SettingsNavigation.shared
    @State private var shortcuts = ShortcutsPaneModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Off for an offscreen render (`ImageRenderer` draws no scroll view).
    private let scrolls: Bool
    init(scrolls: Bool = true) { self.scrolls = scrolls }
    /// The Shortcuts pane is made a moment after the window shows, or when
    /// it is chosen.
    @State private var hasShortcutsPane = false
    private static let shortcutsDelay: Duration = .milliseconds(300)

    var body: some View {
        let motion = HoneyMotion(appearance, systemReduced: reduce)
        VStack(spacing: Honey.gap) {
            HoneySegmentedPicker(SettingsPane.allCases.map { (value: $0, label: $0.rawValue) }, selection: $navigation.pane)
                .accessibilityLabel("Settings pane")
                .help(SettingsPane.allCases.map { "⌘\($0.number) \($0.rawValue)" }.joined(separator: ", "))
            // The panes stay laid out, those not chosen hidden: the window
            // keeps its size and nothing jumps.
            PaneStack(tallest: Self.tallestPanel) {
                panel(.general, motion) { GeneralPane() }
                panel(.appearance, motion) { AppearancePane() }
                panel(.editor, motion) { EditorPane() }
                panel(.files, motion) { FilesPane(isShown: navigation.pane == .files) }
                if hasShortcutsPane || navigation.pane == .shortcuts {
                    ShortcutsPane()
                        .modifier(PaneVisibility(shown: navigation.pane == .shortcuts, motion: motion))
                        // (A list that scrolls: as tall as the others make it.)
                        .layoutValue(key: TakesHeight.self, value: true)
                }
                // (Not made before it is chosen: it loads Apple's model.)
                if navigation.pane == .ai { SettingsPanel(scrolls: scrolls) { AIPane() }.transition(.opacity) }
            }
        }
        // (The list of every command takes a while to make: the window
        // shows first.)
        .task {
            try? await Task.sleep(for: Self.shortcutsDelay)
            hasShortcutsPane = true
        }
        .animation(motion.quick, value: navigation.pane)
        .onAppear {
            Telemetry.screen("Settings")
            shortcuts.appeared()
            if navigation.pane == .shortcuts { shortcuts.focusSearch() }
        }
        .onDisappear { shortcuts.disappeared() }
        .onChange(of: navigation.pane) { _, pane in
            Telemetry.screen(pane == .general ? "Settings" : "Settings " + pane.rawValue)
            shortcuts.cancel()
            // (⌘2 with the pointer on a theme: the swatch never says it left.)
            SwatchPreview.reset()
            // The keyboard goes where the pane is used from: the search.
            // In the others nothing has it, as when the window opens.
            if pane == .shortcuts {
                shortcuts.focusSearch()
            } else if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == Self.windowID }) {
                window.makeFirstResponder(nil)
            }
        }
        .padding([.horizontal, .bottom], Honey.gap)
        .honeyCanvas()
        .escapeCloses {
            // A search clears first, as in Keyboard Shortcuts.
            if navigation.pane == .shortcuts, !shortcuts.query.isEmpty { shortcuts.query = "" } else { dismiss() }
        }
            // Honey on macOS (DESIGN.md §5): no title bar. The title sits on
            // the canvas in the band the hidden title bar leaves (the top
            // safe area), level with the traffic lights, the panel below it.
            .overlay {
                GeometryReader { window in
                    // Without a band (an offscreen render) there is no room for it.
                    if window.safeAreaInsets.top > 0 {
                        Text("Settings")
                            .font(.honey(.headline, weight: .heavy))
                            .accessibilityAddTraits(.isHeader)
                            .padding(.leading, 84) // the traffic lights
                            .frame(height: window.safeAreaInsets.top)
                            .offset(y: -window.safeAreaInsets.top)
                    }
                }
                .allowsHitTesting(false) // the band still drags the window
            }
    }

    @ViewBuilder private func panel(_ pane: SettingsPane, _ motion: HoneyMotion, @ViewBuilder _ content: () -> some View) -> some View {
        let panel = SettingsPanel(scrolls: scrolls, content: content)
        if scrolls || navigation.pane == pane {
            panel.modifier(PaneVisibility(shown: navigation.pane == pane, motion: motion))
        } else {
            // (`ImageRenderer` draws glass with no opacity all the same.)
            panel.hidden()
        }
    }

    /// The tallest the panel may be: the screen's visible height less the
    /// hidden title bar's band, the pane picker, the gaps and some air.
    private static var tallestPanel: CGFloat {
        var screen = NSScreen.main?.visibleFrame.height ?? .infinity
        #if DEBUG || KIRI_SELFTEST
        // -KiriSettingsScreenHeight 800: as on a screen that tall.
        let forced = UserDefaults.standard.double(forKey: "KiriSettingsScreenHeight")
        if forced > 0 { screen = forced }
        #endif
        return screen - 28 - Honey.gap - 24 - (30 + Honey.gap)
    }
}

/// A pane's panel, its groups from the top. It scrolls when the screen has
/// no room for all of it.
private struct SettingsPanel<Content: View>: View {
    let scrolls: Bool
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if scrolls {
                ScrollView(.vertical) { rows }.scrollBounceBehavior(.basedOnSize)
            } else {
                rows.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: SettingsView.paneWidth)
        .honeyPanel()
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(22)
            .frame(width: SettingsView.paneWidth, alignment: .leading)
    }
}

/// The panes on top of each other, all as tall as the tallest one, and never
/// taller than the screen leaves room for.
nonisolated private struct PaneStack: Layout {
    let tallest: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = subviews.filter { !$0[TakesHeight.self] }
            .map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height }
        return CGSize(width: subviews.first?.sizeThatFits(.unspecified).width ?? 0, height: min(heights.max() ?? 0, tallest))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for pane in subviews { pane.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// A pane that takes the height of the others and has no say in it.
nonisolated private struct TakesHeight: LayoutValueKey {
    static let defaultValue = false
}

/// A pane shown, or hidden in place: it keeps its room, and neither the
/// pointer, the keyboard nor VoiceOver reaches it. The one coming in rises
/// a little as it fades in (a fade alone with reduced motion).
private struct PaneVisibility: ViewModifier {
    let shown: Bool
    let motion: HoneyMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || motion.reduced ? 0 : 6)
            .allowsHitTesting(shown)
            .disabled(!shown)
            .accessibilityHidden(!shown)
    }
}

/// The color themes as swatches, each in its own colors (`ThemeSwatchArt`).
/// The pointer on a swatch, or the keyboard moved onto one, shows that
/// theme in every window (`SwatchPreview`); a click, or Space, chooses it.
struct ThemePicker: View {
    /// The theme in the settings.
    let chosen: String
    /// The theme just clicked. A test launch keeps its choice among the
    /// launch's arguments, which nothing announces, so the ring follows
    /// the click from here until the setting says something else.
    @State private var clicked: String?
    @FocusState private var focus: String?
    /// The swatch that shows it has the keyboard: only once a key has put
    /// the keyboard there. A window that opens with the keyboard on the
    /// first swatch (keyboard navigation on) must not look as if that
    /// swatch were picked out.
    @State private var keyboardShown: String?

    private var selection: String { clicked ?? chosen }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Honey.Theme.all) { theme in
                ThemeSwatch(theme: theme, selected: theme.id == selection, focused: keyboardShown == theme.id) {
                    SwatchPreview.choose(theme)
                    clicked = theme.id
                } hover: { inside in
                    SwatchPreview.pointer(inside ? theme : nil, leaving: theme)
                }
                .focused($focus, equals: theme.id)
            }
        }
        // ← and → go from swatch to swatch (with keyboard navigation on,
        // Tab reaches the first one).
        .onMoveCommand { direction in
            guard let focus, let i = Honey.Theme.all.firstIndex(where: { $0.id == focus }) else { return }
            let step = direction == .left ? -1 : direction == .right ? 1 : 0
            let j = min(max(i + step, 0), Honey.Theme.all.count - 1)
            if j != i { self.focus = Honey.Theme.all[j].id }
        }
        .onChange(of: focus) { _, id in
            let byKey = SwatchPreview.keyMovedFocus
            keyboardShown = byKey ? id : nil
            SwatchPreview.keyboard(id.map(Honey.Theme.named), byKey: byKey)
        }
        .onChange(of: chosen) { clicked = nil }
        // The window going to the back, or closing, puts the chosen theme
        // back (a pointer that was on a swatch never says it left).
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard (note.object as? NSWindow)?.identifier?.rawValue == SettingsView.windowID else { return }
            keyboardShown = nil
            SwatchPreview.keyboard(nil, byKey: false)
        }
        .onDisappear { SwatchPreview.reset() }
    }
}

/// What the theme swatches show in the windows: the theme under the
/// pointer, or else the one the keyboard is on, through `ThemePreview`
/// (held in memory: nothing is written); with neither, the chosen theme
/// again. Choosing goes through `ThemePreview.keep`, as Return in the
/// command palette does, so a test launch writes no saved preference.
enum SwatchPreview {
    private(set) static var pointer: Honey.Theme?
    private(set) static var keyboard: Honey.Theme?
    /// A preview of the swatches' is up: ending it must not end one that
    /// the command palette began.
    private static var showing = false

    /// The pointer came onto a swatch (`theme`), or left `leaving`. (The
    /// next swatch can say it was entered before the last says it was left.)
    static func pointer(_ theme: Honey.Theme?, leaving: Honey.Theme? = nil) {
        if theme == nil, let leaving, pointer != leaving { return }
        pointer = theme
        update()
    }

    /// The keyboard came onto a swatch, or left them. Only a key that moved
    /// it there shows the theme: a window that opens with the keyboard on
    /// a swatch, or a click that leaves it there, shows nothing.
    static func keyboard(_ theme: Honey.Theme?, byKey: Bool) {
        if theme != nil, !byKey { return }
        keyboard = theme
        update()
    }

    /// The event being handled is a key pressed in the Settings window (Tab,
    /// an arrow): not the ⌘, that opened it, which another window got.
    static var keyMovedFocus: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.window?.identifier?.rawValue == SettingsView.windowID
    }

    /// A click (or Space, or VoiceOver's press) on a swatch: that theme is
    /// the setting from now on.
    static func choose(_ theme: Honey.Theme) {
        ThemePreview.shared.show(.theme(theme))
        ThemePreview.shared.keep()
        showing = false
    }

    /// Nothing is on a swatch any more.
    static func reset() {
        pointer = nil
        keyboard = nil
        update()
    }

    private static func update() {
        if let theme = pointer ?? keyboard {
            ThemePreview.shared.show(.theme(theme))
            showing = true
        } else if showing {
            ThemePreview.shared.end()
            showing = false
        }
    }
}

private struct ThemeSwatch: View {
    let theme: Honey.Theme
    let selected: Bool
    /// The keyboard is on it.
    let focused: Bool
    let action: () -> Void
    let hover: (Bool) -> Void
    @State private var hovering = false
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let lifted = hovering || focused
        Button(action: action) {
            VStack(spacing: 7) {
                ThemeSwatchArt(theme: theme)
                    .frame(height: 60)
                    .overlay {
                        RoundedRectangle(cornerRadius: Honey.Radius.control.value + 4, style: .continuous)
                            .strokeBorder(selected ? Color.honeyFocus : lifted ? Color.honeyMuted.opacity(0.6) : .clear,
                                          lineWidth: selected ? 2.5 : 2)
                            .padding(-4)
                    }
                    .scaleEffect(lifted ? 1.04 : 1)
                Text(theme.name)
                    .font(.honey(.caption, weight: selected ? .heavy : .semibold))
                    .foregroundStyle(selected ? Color.honeyFg : Color.honeyMuted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Its own rings say where the keyboard is (the system's would sit
        // on top of the selected one).
        .focusEffectDisabled()
        .onHover { inside in
            hovering = inside
            hover(inside)
        }
        .animation(HoneyMotion(appearance, systemReduced: reduce).quick, value: selected)
        .animation(HoneyMotion(appearance, systemReduced: reduce).quick, value: lifted)
        .accessibilityLabel(theme.name)
        .accessibilityHint(theme.blurb)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(theme.blurb)
    }
}

/// A theme at a glance, in its own colors: its accent at full strength
/// over its canvas, and a corner of the editor's paper with a few lines of
/// code in its syntax colors. The light version is above the diagonal and
/// the dark one below it, so one swatch shows both.
struct ThemeSwatchArt: View {
    let theme: Honey.Theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.control.value, style: .continuous)
        ZStack {
            version(dark: false)
            version(dark: true).clipShape(BelowDiagonal())
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.honeyFg.opacity(0.12), lineWidth: 1))
        .accessibilityHidden(true)
    }

    private func version(dark: Bool) -> some View {
        let high = contrast == .increased
        func c(_ t: Honey.Token) -> Color { Color(nsColor: NSColor(honeyRGB: theme[t].value(dark: dark, highContrast: high))) }
        func bar(_ t: Honey.Token, _ width: CGFloat) -> some View { Capsule().fill(c(t)).frame(width: width, height: 4) }
        return GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                c(Honey.canvas)
                c(Honey.accent).frame(height: h * 0.5)
                VStack(alignment: .leading, spacing: 4.5) {
                    HStack(spacing: 3) { bar(Honey.synKeyword, 10); bar(Honey.synType, 17) }
                    HStack(spacing: 3) { bar(Honey.synFunction, 15); bar(Honey.synString, 20) }
                    HStack(spacing: 3) { bar(Honey.synComment, 24) }
                }
                .padding(.leading, 7)
                .padding(.top, 7)
                .frame(width: w * 0.82, height: h * 0.64, alignment: .topLeading)
                .background(c(Honey.surface), in: UnevenRoundedRectangle(topLeadingRadius: 6, style: .continuous))
                .offset(x: w * 0.18, y: h * 0.36)
            }
        }
    }
}

/// The half of a rectangle below the line from its bottom-left corner to
/// its top-right one.
nonisolated private struct BelowDiagonal: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
