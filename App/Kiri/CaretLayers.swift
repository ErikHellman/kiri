import AppKit
import KiriKit
import QuartzCore

/// The carets besides the text view's own in multi-line editing
/// (`EditorCarets`), as Core Animation layers like the caret's
/// (`EditorEffects`): a bar each, their selections, and a lighter
/// current-line band on each one's line. Only those in the viewport have
/// any.
///
/// With typing animations a new caret glides in from the one it was added
/// from, all of them glide as they move and breathe in step with the first;
/// with Reduce Motion they only fade, and with the animations off they are
/// simply there.
final class CaretLayers {
    private weak var textView: KiriTextView?
    private var bars: [Int: CALayer] = [:]
    private var bands: [CALayer] = []
    private var fills: [CALayer] = []
    private var colors = (caret: CGColor.clear, line: CGColor.clear, selection: CGColor.clear)
    /// The first caret's bar as last drawn, for one that grows from it.
    private var mainFrame: NSRect?

    /// How strong a line's band is beside the current line's.
    static let bandOpacity: Float = 0.6
    /// At most this many are drawn at once (a screen of lines is far fewer).
    static let limit = 1000

    init(textView: KiriTextView) {
        self.textView = textView
        textView.wantsLayer = true
        updateColors()
    }

    var isEmpty: Bool { bars.isEmpty && bands.isEmpty && fills.isEmpty }
    #if DEBUG || KIRI_SELFTEST
    var caretFrames: [NSRect] { bars.values.filter { !$0.isHidden }.map(\.frame).sorted { $0.minY < $1.minY } }
    var lineCount: Int { bands.count }
    var selectionCount: Int { fills.count }
    #endif

    func updateColors() {
        guard let textView else { return }
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = (NSColor.honey(Honey.caret).cgColor, NSColor.honey(Honey.currentLine).cgColor, NSColor.honey(Honey.selection).cgColor)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.values.forEach { $0.backgroundColor = colors.caret }
        bands.forEach { $0.backgroundColor = colors.line }
        fills.forEach { $0.backgroundColor = colors.selection }
        CATransaction.commit()
    }

    func update(_ carets: MultiCaret?, animated: Bool) {
        guard let textView, let host = textView.layer else { return }
        // (The first caret far away is not measured, as in `EditorEffects`.)
        let measures = textView.caretIsNearViewport
        let mode = textView.animation
        var frames: [(id: Int, parent: Int?, frame: NSRect)] = []
        var lines: [NSRect] = []
        var selected: [NSRect] = []
        if let carets, let visible = textView.visibleCharacters() {
            let scale = textView.window?.backingScaleFactor ?? 2
            let active = textView.isCaretActive
            let current = measures && textView.highlightsCurrentLine ? textView.currentLineRect() : nil
            for caret in carets.carets.dropFirst() where caret.range.lowerBound <= visible.range.upperBound
                && caret.range.upperBound >= visible.range.lowerBound {
                guard frames.count + selected.count < Self.limit else { break }
                guard caret.isEmpty else {
                    selected += textView.rects(for: caret.range.clamped(to: visible.range), near: visible)
                    continue
                }
                guard let at = textView.rects(for: caret.head..<caret.head, near: visible).first else { continue }
                if current.map({ abs($0.minY - at.minY) > 1 }) ?? true, !lines.contains(where: { abs($0.minY - at.minY) < 1 }) {
                    lines.append(NSRect(x: 0, y: at.minY, width: textView.bounds.width, height: current?.height ?? at.height))
                }
                guard active else { continue }
                let ink = textView.caretInkGaps(at: at, offset: caret.head)
                frames.append((caret.id, caret.parent,
                               EditorEffects.caretFrame(insertion: at, inkBefore: ink.before, inkAfter: ink.after, scale: scale)))
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(&bands, lines, in: host, color: colors.line, z: -0.95) { $0.opacity = Self.bandOpacity }
        place(&fills, selected, in: host, color: colors.selection, z: -0.6) { _ in }

        let before = bars.mapValues(\.frame)
        for (id, bar) in bars where !frames.contains(where: { $0.id == id }) {
            bars[id] = nil
            // One taken away fades; with the last of them the mode ends.
            if animated, mode != .none { Self.fadeOut(bar) } else { bar.removeFromSuperlayer() }
        }
        for (id, parent, frame) in frames {
            let isNew = bars[id] == nil
            let bar = bars[id] ?? CALayer()
            if isNew {
                bar.backgroundColor = colors.caret
                bar.cornerRadius = 1
                bar.zPosition = 10
                host.addSublayer(bar)
                bars[id] = bar
            }
            let from = isNew ? parent.flatMap { before[$0] } ?? (parent == nil ? nil : mainFrame) : before[id]
            bar.frame = frame
            guard mode != .none else { continue }
            if let effects = textView.effects { EditorEffects.breathe(bar, from: effects.breathesFrom) }
            guard animated else { continue }
            if mode == .full, let from, hypot(from.midX - frame.midX, from.midY - frame.midY) > 0.5 {
                let start = CGPoint(x: from.midX, y: from.midY)
                if isNew { bar.removeAnimation(forKey: "position") }
                EditorEffects.ease(bar, key: "position", from: start, to: CGPoint(x: frame.midX, y: frame.midY),
                                   duration: EditorEffects.caretGlide, presented: !isNew)
            } else if isNew {
                EditorEffects.fade(bar, from: 0, duration: Honey.quick)
            }
        }
        mainFrame = (measures ? textView.caretRect() : nil).map {
            NSRect(x: $0.minX - 1, y: $0.minY, width: EditorEffects.caretWidth, height: $0.height)
        }
        CATransaction.commit()
    }

    private func place(_ layers: inout [CALayer], _ rects: [NSRect], in host: CALayer, color: CGColor, z: CGFloat, style: (CALayer) -> Void) {
        while layers.count > rects.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < rects.count {
            let layer = CALayer()
            layer.backgroundColor = color
            layer.zPosition = z
            style(layer)
            EditorMarks.add(layer, to: host)
            layers.append(layer)
        }
        for (layer, rect) in zip(layers, rects) { layer.frame = rect }
    }

    private static func fadeOut(_ layer: CALayer) {
        layer.removeAnimation(forKey: "breathe")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = Honey.quick
        layer.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}
