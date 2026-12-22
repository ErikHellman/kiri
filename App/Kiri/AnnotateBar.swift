import AppKit
import KiriKit
import SwiftUI

/// Marking a PDF's text, for one tab: the bar (`AnnotateBar`), the tool that
/// is on, the color, and what the bar shows of the annotation that is
/// selected. The viewer does the work (`PDFMarking`).
///
/// A tool marks the text that is selected. With none, it stays on, and what
/// is then dragged over is marked, until it is turned off or the bar closes.
@Observable final class AnnotateController {
    @ObservationIgnored weak var model: EditorModel?

    /// What the bar needs to know of the annotation that is selected.
    struct Selected: Equatable {
        /// "Yellow highlight", "Note".
        var name: String
        /// Nil for one that isn't a mark on text.
        var kind: MarkKind?
        /// Nil when it is none of the five.
        var color: MarkColor?
        /// Its color can be changed.
        var takesColor: Bool
    }

    /// The bar shows.
    private(set) var isOpen = false
    /// What is dragged over is marked with this.
    private(set) var tool: MarkKind?
    /// The next mark's color: the last one picked, in any window.
    private(set) var color = AnnotateController.lastColor
    /// The tab shows a PDF's pages.
    private(set) var available = false
    /// Why they can't be annotated, if they can't.
    private(set) var limit: AnnotationLimit?
    private(set) var selected: Selected?
    /// The bar's height: more than a row in a narrow panel, or with an explanation.
    @ObservationIgnored private(set) var height = AnnotateBar.rowHeight

    private var pdf: PDFViewer? { model?.media?.pdf }

    private static var lastColor: MarkColor {
        UserDefaults.standard.string(forKey: Prefs.markColorKey).flatMap(MarkColor.init) ?? .yellow
    }

    // MARK: The bar

    func toggle() { if isOpen { close() } else { open() } }

    func open() {
        guard available, let model, !isOpen else { return }
        // One bar at a time.
        model.find.close()
        model.goToLine.cancel()
        model.palette.close()
        color = Self.lastColor
        isOpen = true
        model.overlayChanged()
    }

    /// Opens it now, or as soon as the pages show.
    func openWhenShown() {
        if available { open() } else { opensWhenShown = true }
    }

    @ObservationIgnored private var opensWhenShown = false

    /// The tool goes with the bar: nothing is marked by a drag unless the
    /// bar says so.
    func close(focusPages: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        tool = nil
        model?.overlayChanged()
        if focusPages { model?.controller?.focus() }
    }

    func resized(to height: CGFloat) {
        guard height > 0, height != self.height else { return }
        self.height = height
        if isOpen { model?.overlayChanged() }
    }

    /// How much of the panel's top the bar covers, with air below it.
    var obstruction: CGFloat { EditorBar.topPadding + height + EditorBar.clearance }

    // MARK: What is pressed

    /// A tool's button, menu item or key.
    func press(_ kind: MarkKind) {
        guard available, let pdf else {
            NSSound.beep()
            return
        }
        // (The bar says why not.)
        guard limit == nil else {
            open()
            return
        }
        if pdf.hasTextSelection {
            _ = pdf.mark(kind, color)
        } else if isOpen, tool == kind {
            tool = nil
        } else {
            open()
            tool = kind
            pdf.deselectAnnotation()
        }
    }

    /// A color's button: the selected annotation's, and the next mark's.
    func pick(_ color: MarkColor) {
        self.color = color
        if selected?.takesColor == true { pdf?.recolorSelected(color) }
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.markColorKey, color.rawValue); return }
        #endif
        UserDefaults.standard.set(color.rawValue, forKey: Prefs.markColorKey)
    }

    func deleteSelected() { pdf?.deleteSelected() }

    func annotateCopy() { model?.controller?.tab?.document.annotateCopy() }

    // MARK: From the viewer

    /// The pages show (another file's, perhaps).
    func pagesShown(limit: AnnotationLimit?) {
        if !available { available = true }
        if self.limit != limit { self.limit = limit }
        if limit != nil { tool = nil }
        if opensWhenShown {
            opensWhenShown = false
            open()
        }
    }

    /// There are no pages: the file is locked or damaged, or the tab shows another.
    func pagesGone() {
        close(focusPages: false)
        if available { available = false }
        if limit != nil { limit = nil }
        select(nil)
    }

    func select(_ new: Selected?) { if selected != new { selected = new } }
}

/// The annotation bar: glass over the top of a PDF's pages, one row of the
/// tools, the five colors, Delete while an annotation is selected, and
/// Close; two rows in a narrow panel. For a PDF that can't be annotated, it
/// says why.
struct AnnotateBar: View {
    let annotate: AnnotateController
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let rowHeight: CGFloat = 38

    var body: some View {
        let motion = HoneyMotion(appearance, systemReduced: reduceMotion)
        Group {
            if let limit = annotate.limit {
                explanation(limit)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        tools
                        divider
                        colors
                        delete
                        divider
                        close
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 2) {
                            tools
                            divider
                            close
                        }
                        HStack(spacing: 2) {
                            colors
                            delete
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .honeyGlass(.chrome, radius: .control)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { annotate.resized(to: $0) }
        .padding(.horizontal, EditorBar.sideMargin)
        .animation(motion.quick, value: annotate.selected == nil)
        .onExitCommand { annotate.close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotate")
    }

    private var tools: some View {
        ForEach(MarkKind.allCases, id: \.self) { kind in
            let on = annotate.tool == kind
            Button { annotate.press(kind) } label: { Label(kind.name, systemImage: kind.symbol) }
                .buttonStyle(BarButtonStyle(isOn: on))
                .modifier(BarFocusRing())
                .help(Keys.help(on ? "Stop marking" : "\(kind.name): the selected text, or what you drag over", kind.command))
                .accessibilityValue(on ? "on" : "off")
                .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    /// Each as it will look: pale for a highlight, strong for a line.
    private var colors: some View {
        let kind = annotate.selected.map { $0.kind ?? .underline } ?? annotate.tool ?? .highlight
        let shown = annotate.selected.map(\.color) ?? annotate.color
        return ForEach(MarkColor.allCases, id: \.self) { color in
            let on = shown == color
            Button { annotate.pick(color) } label: {
                Circle().fill(Color(nsColor: color.nsColor(for: kind)))
                    .overlay { Circle().strokeBorder(Color.honeyFg.opacity(0.35), lineWidth: 1) }
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(BarButtonStyle(isOn: on))
            .modifier(BarFocusRing())
            .disabled(annotate.selected?.takesColor == false)
            .help(annotate.selected?.takesColor == true ? "Make it \(color.name.lowercased())" : color.name)
            .accessibilityLabel(color.name)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    @ViewBuilder private var delete: some View {
        if let selected = annotate.selected {
            Button { annotate.deleteSelected() } label: { Label("Delete \(selected.name)", systemImage: "trash") }
                .buttonStyle(BarButtonStyle())
                .modifier(BarFocusRing())
                .help("Delete (⌫)")
                .transition(.opacity)
        }
    }

    private var close: some View {
        Button { annotate.close() } label: { Label("Close Annotate", systemImage: "xmark") }
            .buttonStyle(BarButtonStyle())
            .modifier(BarFocusRing())
            .help("Close (esc)")
    }

    private var divider: some View {
        Rectangle().fill(Color.honeyLine).frame(width: 1, height: 16).padding(.horizontal, 4).accessibilityHidden(true)
    }

    /// Why the PDF can't be annotated; what can be done goes under it in a
    /// narrow panel.
    private func explanation(_ limit: AnnotationLimit) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                reason(limit).frame(idealWidth: 240, maxWidth: 440)
                copy(limit)
                close
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    reason(limit)
                    close
                }
                copy(limit)
            }
        }
    }

    private func reason(_ limit: AnnotationLimit) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.honeyMuted)
                .padding(.leading, 6)
                .accessibilityHidden(true)
            Text(limit.explanation)
                .font(.honey(.subheadline, weight: .semibold))
                .foregroundStyle(Color.honeyFg)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func copy(_ limit: AnnotationLimit) -> some View {
        if limit.offersCopy {
            Button("Annotate a Copy") { annotate.annotateCopy() }
                .buttonStyle(BarButtonStyle(filled: true))
                .modifier(BarFocusRing())
                .fixedSize()
                .help("Open a copy without a valid signature, not saved yet")
        }
    }
}

extension MarkKind {
    var symbol: String {
        switch self {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        }
    }

    var command: ShortcutCommand {
        switch self {
        case .highlight: .highlightText
        case .underline: .underlineText
        case .strikethrough: .strikethroughText
        }
    }
}

extension MarkColor {
    func nsColor(for kind: MarkKind) -> NSColor {
        let value = value(for: kind)
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
