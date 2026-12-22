import AppKit
import KiriKit
import SwiftUI

/// Annotating a PDF, for one tab: the bar (`AnnotateBar`), the tool that
/// is on, the color, and what the bar shows of the annotation that is
/// selected. The viewer does the work (`PDFMarking`, `PDFWriting`).
///
/// A tool for text marks what is selected. With nothing selected, it stays
/// on, and what is then dragged over is marked, until it is turned off or
/// the bar closes. So does the pen, for line after line. Note and Text Box put one on the page, where the next
/// click is, and are off again: that click would otherwise be followed by
/// one more item for each click that only closes it.
@Observable final class AnnotateController {
    @ObservationIgnored weak var model: EditorModel?

    /// What the bar needs to know of the annotation that is selected.
    struct Selected: Equatable {
        /// "Yellow highlight", "Blue text box".
        var name: String
        /// The tool that makes such a one; nil for a shape, a stamp.
        var tool: AnnotationTool?
        /// Nil when it is none of the five.
        var color: MarkColor?
        /// Its color can be changed.
        var takesColor: Bool
        /// Of a text box whose text size can be changed.
        var size: Double?
        /// Of a drawing whose lines can get another width.
        var width: Double?
    }

    /// The bar shows.
    private(set) var isOpen = false
    /// What is dragged over is marked with this, or put where the next
    /// click is.
    private(set) var tool: AnnotationTool?
    /// The next mark's color: the last one picked, in any window.
    private(set) var color = AnnotateController.lastColor
    /// The next text box's size, in points: the last one picked.
    private(set) var textSize = AnnotateController.lastSize
    /// The next line's width: the last one picked.
    private(set) var penWidth = AnnotateController.lastWidth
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

    private static var lastSize: Double {
        let size = UserDefaults.standard.double(forKey: Prefs.textBoxSizeKey)
        return TextBoxStyle.sizes.contains(size) ? size : TextBoxStyle.usualSize
    }

    private static var lastWidth: PenWidth { PenWidth(rawValue: UserDefaults.standard.double(forKey: Prefs.penWidthKey)) ?? .medium }

    var textStyle: TextBoxStyle { TextBoxStyle(size: textSize, color: color.parts(with: .text)) }

    // MARK: The bar

    func toggle() { if isOpen { close() } else { open() } }

    func open() {
        guard available, let model, !isOpen else { return }
        // One bar at a time.
        model.find.close()
        model.goToLine.cancel()
        model.palette.close()
        color = Self.lastColor
        textSize = Self.lastSize
        penWidth = Self.lastWidth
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
    func press(_ pressed: AnnotationTool) {
        guard available, let pdf else {
            NSSound.beep()
            return
        }
        // (The bar says why not.)
        guard limit == nil else {
            open()
            return
        }
        if let kind = pressed.mark, pdf.hasTextSelection {
            _ = pdf.mark(kind, color)
        } else if pressed == .note, let selected, selected.tool?.mark != nil, let mark = pdf.selectedMark {
            // The note on that mark.
            pdf.open(mark)
        } else if isOpen, tool == pressed {
            tool = nil
        } else {
            open()
            tool = pressed
            hasDrawn = false
            pdf.finishWriting()
            pdf.deselectAnnotation()
            if pressed.mark == nil { pdf.pdfView.clearSelection() }
            // (A click on a page, and Escape, are the pages' to hear.)
            model?.controller?.focus()
        }
    }

    /// Note and Text Box are for one.
    func toolUsed() { tool = nil }

    /// A color's button: the selected annotation's, and the next mark's.
    func pick(_ color: MarkColor) {
        self.color = color
        if selected?.takesColor == true { pdf?.recolorSelected(color) }
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.markColorKey, color.rawValue); return }
        #endif
        UserDefaults.standard.set(color.rawValue, forKey: Prefs.markColorKey)
    }

    /// The size of the text box that is selected, or of the next one.
    var shownSize: Double { selected?.size ?? textSize }

    /// The next of the sizes, or the one before; nil at the end of them.
    func nextSize(larger: Bool) -> Double? {
        larger ? TextBoxStyle.sizes.first { $0 > shownSize + 0.01 } : TextBoxStyle.sizes.last { $0 < shownSize - 0.01 }
    }

    func changeSize(larger: Bool) {
        guard let size = nextSize(larger: larger) else { return }
        textSize = size
        if var style = pdf?.selectedStyle {
            style.size = size
            pdf?.restyleSelected(style, named: "Change Text Size")
        }
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.textBoxSizeKey, "\(size)"); return }
        #endif
        UserDefaults.standard.set(size, forKey: Prefs.textBoxSizeKey)
    }

    /// A width's button: the selected drawing's, and the next line's.
    func pick(_ width: PenWidth) {
        penWidth = width
        if selected?.width != nil { pdf?.setWidthOfSelected(width) }
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.penWidthKey, "\(width.rawValue)"); return }
        #endif
        UserDefaults.standard.set(width.rawValue, forKey: Prefs.penWidthKey)
    }

    /// A line was drawn. (Counted once each time the pen is taken, not for
    /// every stroke of a letter.)
    func drew() {
        guard !hasDrawn else { return }
        hasDrawn = true
        Telemetry.track("pdf_annotate", ["tool": AnnotationTool.pen.rawValue])
    }

    @ObservationIgnored private var hasDrawn = false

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
/// tools, the five colors, the text size for a text box, the three widths
/// for the pen, Delete while an annotation is selected, and Close; two rows
/// in a narrow panel. For a PDF that can't be annotated, it says why.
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
                        size
                        widths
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
                            size
                            widths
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
        ForEach(AnnotationTool.allCases, id: \.self) { tool in
            let on = annotate.tool == tool
            Button { annotate.press(tool) } label: { Label(tool.name, systemImage: tool.symbol) }
                .buttonStyle(BarButtonStyle(isOn: on))
                .modifier(BarFocusRing())
                .help(Keys.help(on ? "Stop" : tool.help(markSelected: annotate.selected?.tool?.mark != nil), tool.command))
                .accessibilityValue(on ? "on" : "off")
                .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    /// Each as it will look: pale for a highlight and a note, strong for a
    /// line, darker for text.
    private var colors: some View {
        let tool = annotate.selected.map { $0.tool ?? .underline } ?? annotate.tool ?? .highlight
        let shown = annotate.selected.map(\.color) ?? annotate.color
        return ForEach(MarkColor.allCases, id: \.self) { color in
            let on = shown == color
            Button { annotate.pick(color) } label: {
                Circle().fill(Color(nsColor: color.nsColor(with: tool)))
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

    /// Smaller, the size, larger: for a text box.
    @ViewBuilder private var size: some View {
        if annotate.selected?.size != nil || annotate.selected == nil && annotate.tool == .text {
            let shown = "\(annotate.shownSize.formatted()) pt"
            HStack(spacing: 2) {
                sizeButton("Smaller Text", "textformat.size.smaller", larger: false)
                Text(annotate.shownSize.formatted())
                    .font(.honey(.subheadline, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.honeyFg)
                    .frame(minWidth: 20)
                    .accessibilityLabel("Text size")
                    .accessibilityValue(shown)
                sizeButton("Larger Text", "textformat.size.larger", larger: true)
            }
            .padding(.leading, 6)
            .transition(.opacity)
        }
    }

    /// Thin, medium and thick, each as a line of that width: for the pen.
    @ViewBuilder private var widths: some View {
        if annotate.selected?.width != nil || annotate.selected == nil && annotate.tool == .pen {
            let shown = annotate.selected.map { $0.width.flatMap(PenWidth.init(near:)) } ?? annotate.penWidth
            HStack(spacing: 2) {
                ForEach(PenWidth.allCases, id: \.self) { width in
                    let on = shown == width
                    Button { annotate.pick(width) } label: {
                        Capsule().frame(width: 14, height: width.rawValue)
                    }
                    .buttonStyle(BarButtonStyle(isOn: on))
                    .modifier(BarFocusRing())
                    .help("\(width.name) line")
                    .accessibilityLabel("\(width.name) line")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.leading, 6)
            .transition(.opacity)
        }
    }

    private func sizeButton(_ title: String, _ symbol: String, larger: Bool) -> some View {
        Button { annotate.changeSize(larger: larger) } label: { Label(title, systemImage: symbol) }
            .buttonStyle(BarButtonStyle())
            .modifier(BarFocusRing())
            .disabled(annotate.nextSize(larger: larger) == nil)
            .help(title)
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

extension AnnotationTool {
    var symbol: String {
        switch self {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        case .pen: "pencil.tip"
        case .note: "note.text"
        case .text: "character.textbox"
        }
    }

    var command: ShortcutCommand {
        switch self {
        case .highlight: .highlightText
        case .underline: .underlineText
        case .strikethrough: .strikethroughText
        case .pen: .drawOnPage
        case .note: .addNote
        case .text: .addTextBox
        }
    }

    func help(markSelected: Bool) -> String {
        switch self {
        case .pen: "Pen: draw on the page"
        case .note: markSelected ? "Note: on the selected mark" : "Note: where you click"
        case .text: "Text Box: where you click, or as wide as you drag"
        default: "\(name): the selected text, or what you drag over"
        }
    }
}

extension MarkColor {
    func nsColor(for kind: MarkKind) -> NSColor { NSColor(honeyRGB: value(for: kind)) }
    func nsColor(with tool: AnnotationTool) -> NSColor { NSColor(honeyRGB: value(with: tool)) }
}
