import KiriKit
import KiriMarkdown
import SwiftUI

// The four panes of Settings that are rows of switches and choices. Shortcuts
// (`ShortcutsPane`) and AI (`AIPane`) have a file of their own.

/// Settings ▸ General: updates, what Kiri sends, and the feedback window.
struct GeneralPane: View {
    @AppStorage(Prefs.crashReportsKey) private var crashReports = true
    @AppStorage(Prefs.analyticsKey) private var analytics = true
    @AppStorage(Prefs.previewExternalKey) private var previewExternal = PreviewExternalContent.ask
    @AppStorage(Prefs.whatsNewKey) private var whatsNew = true
    #if !KIRI_APPSTORE
    @State private var updater = Updater.shared
    #endif

    var body: some View {
        SettingsGroup("Updates") { updatesGroup }
        SettingsLine()
        SettingsGroup("Privacy") { privacyGroup }
    }

    /// Updates, and what Kiri shows after one.
    private var updatesGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if !KIRI_APPSTORE
            updatesRow
            #endif
            SettingsRow("What's new", detail: "After an update, the first editor shows what changed, once. Help ▸ What's New in Kiri shows it any time.") {
                Toggle("Show what's new after updates", isOn: $whatsNew).toggleStyle(.switch).labelsHidden()
            }
        }
    }

    #if !KIRI_APPSTORE
    /// Sparkle's daily check (`Updater`), a button for one now, and which
    /// version this is.
    @ViewBuilder private var updatesRow: some View {
        if updater.isAvailable {
            SettingsRow("Check automatically", detail: "Once a day. A new version installs when you quit Kiri. This is \(Updater.version).") {
                HStack(spacing: 12) {
                    Button("Check Now") { updater.checkForUpdates() }.buttonStyle(.honeyGlass)
                        .disabled(!updater.canCheck)
                        .accessibilityLabel("Check for Updates")
                    Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
                        .toggleStyle(.switch).labelsHidden()
                }
            }
        } else {
            SettingsRow("Check automatically", detail: "This build of Kiri (\(Updater.version)) doesn't update itself. Downloads from the releases page do.") {
                Toggle("Check for updates automatically", isOn: .constant(false))
                    .toggleStyle(.switch).labelsHidden().disabled(true)
            }
        }
    }
    #endif

    /// Vaka's two switches (`Telemetry`), what a preview loads from
    /// elsewhere, where to read what Kiri sends, and the feedback window.
    private var privacyGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow("Crash reports", detail: "When Kiri crashes or stops responding, send an anonymous report so it can be fixed.") {
                Toggle("Send crash reports", isOn: $crashReports).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Usage analytics", detail: "Anonymous counts of which features, settings and languages are used, and what you type in the search of the help. Never the names or the text of your files.") {
                Toggle("Send usage analytics", isOn: $analytics).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Pictures from elsewhere in previews",
                        detail: "Pictures and media a Markdown file loads from the internet or from outside its folder. Loading them can tell a server that you opened the file. For the scripts and other content of an HTML file, Kiri asks each time, or never loads them with Always Deny.") {
                HoneySegmentedPicker([(value: PreviewExternalContent.ask, label: "Ask"),
                                      (value: .deny, label: "Always Deny"), (value: .allow, label: "Always Allow")],
                                     selection: $previewExternal)
                    .accessibilityLabel("Pictures from elsewhere in previews")
            }
            HStack(spacing: 12) {
                // In the accent's ink with an arrow, so it reads as a link
                // to the website (plain, it looked like a label).
                Link(destination: Telemetry.privacyPage) {
                    HStack(spacing: 3) {
                        Text("What Kiri collects")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.honey(.caption, weight: .bold))
                    .foregroundStyle(Color.honeyAccentInk)
                }
                .pointerStyle(.link)
                .help(Telemetry.privacyPage.absoluteString)
                Spacer(minLength: 12)
                Button("Send Feedback…") { FeedbackWindow.show() }.buttonStyle(.honeyGlass)
            }
        }
        .onChange(of: crashReports) { Telemetry.switchesChanged() }
        .onChange(of: analytics) { Telemetry.switchesChanged() }
    }
}

/// Settings ▸ Appearance: the color theme, light or dark, the interface's
/// font, and how much moves.
struct AppearancePane: View {
    @AppStorage(Prefs.themeKey) private var theme = HoneyTheme.system
    @AppStorage(Prefs.colorThemeKey) private var colorTheme = Honey.Theme.honey.id
    @AppStorage(Prefs.motionKey) private var motion = HoneyMotionLevel.system
    @AppStorage(Prefs.typingAnimationsKey) private var typingAnimations = true

    var body: some View {
        SettingsGroup("Colors and font") { lookGroup }
        SettingsLine()
        SettingsGroup("Motion") { motionGroup }
    }

    private var lookGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Theme").font(.honey(.body, weight: .bold))
                    Text("Colors for the window, the text and the Dock icon. Point at one to try it.")
                        .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                }
                ThemePicker(chosen: colorTheme)
            }
            SettingsRow("Light or dark", detail: "Follow macOS, or always light or always dark.") {
                HoneySegmentedPicker(selection: $theme).accessibilityLabel("Light or dark")
            }
            SettingsRow("Interface font", detail: "For windows and previews. The editor has its own font.") {
                HoneySegmentedPicker(selection: Binding(get: { Honey.typeface }, set: { InterfaceFont.choose($0) }))
                    .accessibilityLabel("Interface font")
            }
        }
    }

    private var motionGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow("Motion", detail: "System follows macOS. Reduced only fades.") {
                HoneySegmentedPicker(selection: $motion).accessibilityLabel("Motion")
            }
            SettingsRow("Typing animations", detail: "The caret glides, lines and brackets glow. Off with Motion Off.") {
                Toggle("Typing animations", isOn: $typingAnimations).toggleStyle(.switch).labelsHidden()
                    .disabled(motion == .off)
            }
        }
    }
}

/// Settings ▸ Editor: the text that is edited, and what is special for
/// Markdown and the previews.
struct EditorPane: View {
    @AppStorage(Prefs.textScaleKey) private var textScale = 1.0
    @AppStorage(Prefs.wrapLinesKey) private var wrapLines = true
    @AppStorage(Prefs.lineNumbersKey) private var lineNumbers = true
    @AppStorage(Prefs.indentKey) private var indent = 0
    @AppStorage(Prefs.smartMarkdownKey) private var smartMarkdown = true
    @AppStorage(Prefs.largerHeadingsKey) private var largerHeadings = true
    @AppStorage(Prefs.previewWidthKey) private var previewWidth = PreviewWidth.standard
    @State private var editorFont = EditorFont.shared

    var body: some View {
        SettingsGroup("Text") { textGroup }
        SettingsLine()
        SettingsGroup("Markdown and previews") { markdownGroup }
    }

    private var textGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            fontRow
            SettingsRow("Text size", detail: textSizeDetail) {
                HStack(spacing: 8) {
                    Button { textScale = Prefs.smaller(textScale) } label: { Label("Smaller Text", systemImage: "minus") }
                        .buttonStyle(.honeyIcon)
                    Text("\(Int((textScale * 100).rounded()))%")
                        .font(.honey(.subheadline, weight: .bold)).monospacedDigit().frame(width: 52)
                    Button { textScale = Prefs.bigger(textScale) } label: { Label("Bigger Text", systemImage: "plus") }
                        .buttonStyle(.honeyIcon)
                }
            }
            SettingsRow("Wrap lines", detail: nil) {
                Toggle("Wrap lines", isOn: $wrapLines).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Show line numbers", detail: "Without them, the marks of git changes and the arrows for folding stay.") {
                Toggle("Show line numbers", isOn: $lineNumbers).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Indentation", detail: "For a file with no indented lines, in a language without a usual style. An .editorconfig comes first.") {
                HoneySegmentedPicker(IndentStyle.choices.map { (value: $0.stored, label: $0.choice) }, selection: $indent)
                    .accessibilityLabel("Indentation")
            }
        }
    }

    private var markdownGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow("Smart Markdown", detail: "Return continues a list or a quote, Tab nests an item, and a pasted web address makes a link.") {
                Toggle("Smart Markdown editing", isOn: $smartMarkdown).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Larger Markdown headings", detail: "The # headings are larger than the text. Very long files keep one size.") {
                Toggle("Larger Markdown headings", isOn: $largerHeadings).toggleStyle(.switch).labelsHidden()
            }
            SettingsRow("Preview width", detail: "How wide the text of a Markdown, calendar or mail preview gets. Wide is three quarters of the panel.") {
                HoneySegmentedPicker(selection: $previewWidth).accessibilityLabel("Preview width")
            }
        }
    }

    private var textSizeDetail: String {
        let keys = [Keys.bigger, Keys.smaller].compactMap { $0?.glyphs }
        return keys.count == 2 ? "The text and line numbers. \(keys[0]) and \(keys[1]) change it from any window."
            : "The text and line numbers. View ▸ Bigger Text and Smaller Text change it from any window."
    }

    /// The editor's typeface: a menu of the installed monospaced families,
    /// each in its own face, and a line of code in the chosen one at the
    /// editor's size, under it.
    private var fontRow: some View {
        // (Until the list is read, the menu has the font in use.)
        let shown = editorFont.shown
        let families = editorFont.families.contains(shown) || shown.isEmpty ? editorFont.families : [shown] + editorFont.families
        return VStack(alignment: .leading, spacing: 10) {
            SettingsRow("Font", detail: "The editor's typeface. The size is the text size's.") {
                Picker("Font", selection: Binding(get: { editorFont.shown }, set: { editorFont.choose($0) })) {
                    Text(EditorFont.systemName).font(Font(EditorFont.font("", size: 13))).tag("")
                    Divider()
                    ForEach(families, id: \.self) { family in
                        Text(family).font(Font(EditorFont.font(family, size: 13))).tag(family)
                    }
                }
                .labelsHidden()
                // (The accent itself is too light for text on paper.)
                .tint(Color.honeyAccentInk)
                .frame(width: 200)
            }
            FontSample(family: editorFont.shown, scale: textScale)
        }
        .task { await editorFont.loadFamilies() }
    }
}

/// Settings ▸ Files: what opens again at the next launch, which files Finder
/// opens in Kiri, and the command line tool.
struct FilesPane: View {
    /// The pane is the one chosen: only then are the default apps read.
    let isShown: Bool

    @AppStorage(Prefs.reopenKey) private var reopen = ReopenAtLaunch.allTabs
    @AppStorage(Prefs.reopenSubfoldersKey) private var reopenSubfolders = true
    @State private var commandLineTool = CommandLineTool.shared

    var body: some View {
        SettingsGroup("Reopen") { reopenGroup }
        SettingsLine()
        SettingsGroup("Default app") { DefaultAppsRows(isShown: isShown) }
        SettingsLine()
        SettingsGroup("Command line tool") { commandLineToolRow }
    }

    private var reopenGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow("Reopen at launch", detail: "With All tabs, unsaved text comes back too, and quitting does not ask about it.") {
                HoneySegmentedPicker(ReopenAtLaunch.allCases.map { (value: $0, label: $0.label) },
                                     selection: Binding(get: { reopen }, set: { ReopenAtLaunch.choice = $0 }))
                    .accessibilityLabel("Reopen at launch")
            }
            SettingsRow("Reopen subfolders", detail: "A folder opens with the subfolders that were open in its sidebar the last time.") {
                Toggle("Reopen the subfolders that were open in the sidebar",
                       isOn: Binding(get: { reopenSubfolders }, set: { FolderExpansion.turn(on: $0) })).toggleStyle(.switch).labelsHidden()
            }
        }
    }

    /// The `kiri` command: whether a terminal has it, and where; a button
    /// to install it until it is this copy's.
    @ViewBuilder private var commandLineToolRow: some View {
        switch commandLineTool.status {
        case .installed:
            SettingsRow("The kiri command", detail: "Opens files and folders from a terminal. It is at \(CLIInstaller.linkPath).") {
                Label("Installed", systemImage: "checkmark")
                    .font(.honey(.subheadline, weight: .semibold)).foregroundStyle(Color.honeyMuted)
            }
        case .missing:
            SettingsRow("The kiri command", detail: "Not installed. It opens files and folders from a terminal; installing links \(CLIInstaller.linkPath) to this app.") {
                installButton
            }
        case .other(let path):
            // The app the script is in, not the script.
            let app = path.hasSuffix("/Contents/Resources/kiri") ? String(path.dropLast("/Contents/Resources/kiri".count)) : path
            SettingsRow("The kiri command", detail: "\(CLIInstaller.linkPath) opens another copy of Kiri (\(TabNames.abbreviatingHome(app, home: NSHomeDirectory()))). Install links it to this one.") {
                installButton
            }
        }
    }

    private var installButton: some View {
        Button("Install…") { CLIInstaller.install() }.buttonStyle(.honeyGlass)
            .accessibilityLabel("Install Command Line Tool")
    }
}

// MARK: Parts

/// Rows under a quiet title: a section label (DESIGN.md §4).
private struct SettingsGroup<Rows: View>: View {
    let title: String
    let rows: Rows

    init(_ title: String, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.localizedUppercase)
                .font(.honeySectionLabel)
                .tracking(0.7)
                .foregroundStyle(Color.honeyMuted)
                // In words as written: capitals are only how it looks.
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
            rows
        }
    }
}

/// The hairline between two groups.
struct SettingsLine: View {
    var body: some View { Rectangle().fill(Color.honeyLine).frame(height: 1).padding(.vertical, 14) }
}

/// A setting: its name, what it does, and the control at the end.
private struct SettingsRow<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, detail: String?, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.honey(.body, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(0)
            Spacer(minLength: 12)
            // Controls keep their natural size; the text column wraps instead.
            control.fixedSize().layoutPriority(1)
        }
    }
}

/// A line of code in the editor's font, size and colors: what the text
/// will look like.
private struct FontSample: View {
    let family: String
    let scale: Double

    var body: some View {
        let font = EditorFont.font(family, size: Honey.editorFontSize * scale)
        Text(sample)
            .font(Font(font))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.honeyCurrentLine, in: RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous).strokeBorder(Color.honeyLine, lineWidth: 1))
            .accessibilityLabel("Sample in \(family.isEmpty ? "SF Mono" : family)")
    }

    /// `let greeting = "Hello, Kiri" // 0O 1lI {}`: the letters people tell
    /// fonts apart by, in the syntax colors.
    private var sample: AttributedString {
        func part(_ text: String, _ token: Honey.Token) -> AttributedString {
            var a = AttributedString(text)
            a.foregroundColor = Color.honey(token)
            return a
        }
        return part("let ", Honey.synKeyword) + part("greeting", Honey.fg) + part(" = ", Honey.synPunctuation)
            + part("\"Hello, Kiri\"", Honey.synString) + part(" // 0O 1lI {}", Honey.synComment)
    }
}
