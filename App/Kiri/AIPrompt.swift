import KiriKit
import SwiftUI

/// Ask AI over the editor: the prompt or the review, under the selection,
/// or at the top of the panel when it is about the whole document. It
/// follows the text as that scrolls, and always stays in sight.
struct AIOverlay: View {
    let ai: AIAssistant
    let panel: CGSize
    @State private var height: CGFloat = 0

    var body: some View {
        let width = min(ai.phase == .review ? AIReviewCard.width : AIPrompt.width, panel.width - 2 * EditorBar.sideMargin)
        Group {
            if ai.phase == .review, let review = ai.review {
                AIReviewCard(ai: ai, review: review, most: max(panel.height * 0.6, 160))
            } else {
                AIPrompt(ai: ai)
            }
        }
        .frame(width: max(width, 240))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .offset(x: left(width), y: top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: ai.anchor == nil ? .top : .topLeading)
    }

    private func left(_ width: CGFloat) -> CGFloat {
        guard let anchor = ai.anchor else { return 0 }
        return max(EditorBar.sideMargin, min(anchor.left + 8, panel.width - width - EditorBar.sideMargin))
    }

    /// Clear of the status bar.
    private var top: CGFloat {
        guard let anchor = ai.anchor else { return EditorBar.topPadding }
        return max(EditorBar.topPadding, min(anchor.bottom + 6, panel.height - height - 52))
    }
}

/// The prompt: what to do with the text, and under it who does it with how
/// much of it, or why that didn't work. While the model writes, it says so.
struct AIPrompt: View {
    @Bindable var ai: AIAssistant
    @FocusState private var focused: Bool
    @Environment(\.honeyOffscreen) private var offscreen

    static let width: CGFloat = 520
    /// How much of the editor's top the prompt covers.
    static let obstruction: CGFloat = EditorBar.topPadding + 68 + EditorBar.clearance

    var body: some View {
        let isWorking = ai.phase == .working
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.honeyAccentInk)
                    .frame(width: 18, height: 26)
                    .accessibilityHidden(true)
                field(isWorking)
                if isWorking {
                    Button("Stop") { ai.stop() }
                        .buttonStyle(BarButtonStyle(filled: true))
                        .modifier(BarFocusRing())
                        .keyboardShortcut(.cancelAction)
                        .help("Stop (esc)")
                } else {
                    Button { ai.send() } label: { Label("Ask", systemImage: "arrow.up") }
                        .buttonStyle(BarButtonStyle(isOn: canSend))
                        .modifier(BarFocusRing())
                        .disabled(!canSend)
                        .help("Ask (return)")
                    Button { ai.close() } label: { Label("Close Ask AI", systemImage: "xmark") }
                        .buttonStyle(BarButtonStyle())
                        .modifier(BarFocusRing())
                        .help("Close (esc)")
                }
            }
            line(isWorking)
                .font(.honey(.caption, weight: .semibold))
                .padding(.leading, 26)
                .padding(.trailing, 6)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .honeyGlass(.chrome, radius: .control)
        .onExitCommand { ai.escape() }
        .onAppear { focused = true }
        .onChange(of: ai.focusRequest) { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask AI")
    }

    private var canSend: Bool { ai.instruction.contains { !$0.isWhitespace } }

    private var placeholder: String { ai.selectedLines == nil ? "Ask for a change to this document" : "Ask for a change to the selected text" }

    @ViewBuilder private func field(_ isWorking: Bool) -> some View {
        Group {
            if offscreen {
                Text(ai.instruction.isEmpty ? placeholder : ai.instruction)
                    .foregroundStyle(ai.instruction.isEmpty ? Color.honeyMuted : Color.honeyFg)
            } else {
                // (⌥Return makes a new line, as in every such field.)
                TextField(placeholder, text: $ai.instruction, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit { ai.send() }
                    .disabled(isWorking)
                    .accessibilityLabel("What to do with the text")
            }
        }
        .font(.honey(.body))
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
    }

    @ViewBuilder private func line(_ isWorking: Bool) -> some View {
        if isWorking {
            HStack(spacing: 6) {
                if !offscreen { ProgressView().controlSize(.mini) }
                Text(progress).monospacedDigit().lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(Color.honeyMuted)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        } else if let problem = ai.problem {
            Label(problem.text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.honeyDanger)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("\(scope) · \(ai.modelName)")
                .foregroundStyle(Color.honeyMuted)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var scope: String {
        let text = switch ai.selectedLines {
        case nil: "The whole document"
        case 1: "The selection in 1 line"
        case let lines?: "The selected \(lines) lines"
        }
        return ai.folderName.map { "\(text) and the files of “\($0)”" } ?? text
    }

    private var progress: String {
        switch ai.progress.step {
        case .search(let text): return text.isEmpty ? "Looking at the names of the files…" : "Searching for “\(text.prefix(40))”…"
        case .read(let path): return "Reading \(path)…"
        case .propose(let path): return "Proposing a change in \(path)…"
        case nil: break
        }
        if ai.progress.isThinking { return "The model thinks…" }
        let words = ai.progress.text.split(whereSeparator: \.isWhitespace).count
        return words == 0 ? "Waiting for the model…" : words == 1 ? "1 word…" : "\(words) words…"
    }
}

/// The change as it would be: the lines that go and come, with the words
/// that differ marked, and Accept and Discard.
struct AIReviewCard: View {
    let ai: AIAssistant
    let review: AIReview
    /// The most the lines take before they scroll.
    let most: CGFloat
    @State private var rowsHeight: CGFloat = 0
    @AppStorage(Prefs.textScaleKey) private var textScale = 1.0
    @State private var editorFont = EditorFont.shared
    @Environment(\.honeyOffscreen) private var offscreen

    static let width: CGFloat = 760
    /// More of one line than this doesn't show (a minified file).
    private static let longestLine = 4_000
    /// With more rows, only those in sight are made.
    private static let lazyRows = 120

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.card.value, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.honeyAccentInk)
                    .accessibilityHidden(true)
                Text("Proposed change").font(.honey(.subheadline, weight: .bold)).foregroundStyle(Color.honeyFg)
                Text([ai.batch?.place, review.summary].compactMap(\.self).joined(separator: " · ")).font(.honey(.footnote)).foregroundStyle(Color.honeyMuted).monospacedDigit()
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Rectangle().fill(Color.honeyLine).frame(height: 1)
            rows
            Rectangle().fill(Color.honeyLine).frame(height: 1)
            buttons
        }
        .background(Color.honeySurface, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.honeyLine))
        .compositingGroup()
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Proposed change, \(review.summary)")
    }

    // MARK: The lines

    @ViewBuilder private var rows: some View {
        let font = Font(EditorFont.font(editorFont.shown, size: Honey.editorFontSize * textScale))
        let list = ForEach(review.rows.indices, id: \.self) { row(review.rows[$0], font) }
        if offscreen {
            VStack(alignment: .leading, spacing: 0) { list }.padding(.vertical, 6)
        } else if review.rows.count > Self.lazyRows {
            ScrollView { LazyVStack(alignment: .leading, spacing: 0) { list }.padding(.vertical, 6) }.frame(height: most)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { list }
                    .padding(.vertical, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(rowsHeight, 20), most))
        }
    }

    @ViewBuilder private func row(_ row: AIReview.Row, _ font: Font) -> some View {
        if case .gap(let lines) = row.kind {
            Text(lines == 1 ? "1 line stays" : "\(lines) lines stay")
                .font(.honey(.caption, weight: .semibold))
                .foregroundStyle(Color.honeyMuted)
                .padding(.leading, 32)
                .padding(.vertical, 4)
        } else {
            let color = row.kind == .removed ? Color.honeyDanger : row.kind == .added ? Color.honeyOK : Color.clear
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.kind == .removed ? "−" : row.kind == .added ? "+" : " ")
                    .foregroundStyle(color)
                    .frame(width: 12)
                    .accessibilityLabel(row.kind == .removed ? "Removed" : row.kind == .added ? "Added" : "")
                Text(Self.words(row, color))
                    .foregroundStyle(row.kind == .kept ? Color.honeyMuted : Color.honeyFg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .font(font)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.07))
            .accessibilityElement(children: .combine)
        }
    }

    /// The line, with what differs on a stronger ground and underlined: the
    /// color alone doesn't say it.
    static func words(_ row: AIReview.Row, _ color: Color) -> AttributedString {
        let text = row.text as NSString, length = min(text.length, longestLine)
        guard length > 0 else { return AttributedString(" ") }
        var result = AttributedString(), at = 0
        func add(_ range: Range<Int>, marked: Bool) {
            guard !range.isEmpty else { return }
            var part = AttributedString(text.substring(with: NSRange(range)))
            if marked {
                part.backgroundColor = color.opacity(0.22)
                part.underlineStyle = .single
            }
            result += part
        }
        for mark in row.marks where mark.lowerBound < length {
            add(at..<mark.lowerBound, marked: false)
            at = min(mark.upperBound, length)
            add(mark.lowerBound..<at, marked: true)
        }
        add(at..<length, marked: false)
        if text.length > length { result += AttributedString("… (\(text.length - length) more characters)") }
        return result
    }

    // MARK: The buttons

    private var buttons: some View {
        HStack(spacing: 8) {
            if ai.batch?.hasNext == true {
                Button("Discard All") { ai.discardAll() }
                    .buttonStyle(.honeyGlass)
                    .help("Leave this file and the next ones as they are")
            } else {
                Button("Ask Again") { ai.askAgain() }
                    .buttonStyle(.honeyGlass)
                    .help("Change the request")
            }
            Spacer(minLength: 8)
            if let place = ai.placement {
                Picker("Put the text", selection: Binding(get: { place }, set: { ai.put(at: $0) })) {
                    ForEach(AIPlacement.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .tint(Color.honeyAccentInk)
                .fixedSize()
                .help("Where the new text goes")
                .accessibilityLabel("Where the new text goes")
            }
            // (Keys of the window: the prompt that had the keyboard is gone.)
            Button("Discard") { ai.discard() }
                .buttonStyle(.honeyGlass)
                .keyboardShortcut(.cancelAction)
                .help("Leave the text as it is (esc)")
            Button("Accept") { ai.accept() }
                .buttonStyle(.honeyProminent)
                .keyboardShortcut(.defaultAction)
                .help("Make this change (return)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

/// The notice at the first use of Ask AI, in the look of What's new.
struct AINoticeCard: View {
    let notice: AINotice
    /// On the paper of an empty document (the hint's place), or over text.
    var onPaper: Bool
    var accept: () -> Void
    var decline: () -> Void

    var body: some View {
        card
            .padding(.horizontal, 16)
            // Clear of line 1 and its number, and of the status capsule.
            .padding(.top, 40)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var card: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(notice.title)
                    .font(.honey(.headline, weight: .heavy))
                    .foregroundStyle(Color.honeyFg)
                    .accessibilityAddTraits(.isHeader)
                Text(notice.text)
                    .font(.honey(.subheadline))
                    .foregroundStyle(Color.honeyMuted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 2) {
                StartHintLine(notice.action, shortcut: nil, link: true, hovered: false, action: accept)
                StartHintLine("Not now", shortcut: KeyboardShortcut(.escape, modifiers: []), hovered: false, action: decline)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, -8) // the lines' own inset, level with the text
            Text("Not now takes Ask AI out of the menus. Settings ▸ AI brings it back.")
                .font(.honey(.caption))
                .foregroundStyle(Color.honeyMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 340)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask AI")
        if onPaper {
            content.padding(.horizontal, 2)
        } else {
            content.padding(18).honeyPanel(radius: .card)
        }
    }
}
