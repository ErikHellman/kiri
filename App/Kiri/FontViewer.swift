import AppKit
import CoreText
import KiriKit
import SwiftUI

/// A font (`MediaKind.font`): what it is called and who made it, a text in
/// some sizes, and all its characters. The font is only read; it isn't
/// installed, and no other app sees it.
final class FontViewer: MediaContent {
    let model = FontModel()
    private let root: FontPage
    private var generation = 0
    var onDetails: (([String]) -> Void)?

    init() {
        root = FontPage(model: model)
        model.choose = { [weak self] in self?.show($0) }
        root.grid.onSelect = { [weak self] in self?.publish() }
    }

    var view: NSView { root }
    var keyView: NSView { root.grid }

    func load(_ url: URL) {
        generation += 1
        let generation = generation
        model.url = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let faces = FontFace.read(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.model.faces = faces
                    self.model.failed = faces.isEmpty
                    self.show(faces.indices.contains(self.model.index) ? self.model.index : 0)
                }
            }
        }
    }

    private func show(_ index: Int) {
        model.index = index
        root.grid.face = model.face
        root.update()
        publish()
    }

    private func publish() {
        guard let face = model.face else { return onDetails?([]) ?? () }
        let count = face.characters.count
        onDetails?([root.grid.selected.map(FontText.name) ?? (count == 1 ? "1 character" : "\(count.formatted()) characters")])
    }

    func stop() { generation += 1 }
    func zoom(_ step: MediaZoom) -> Bool { false }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }

    #if DEBUG || KIRI_SELFTEST
    /// For the self-test.
    var gridForTests: FontGrid { root.grid }
    #endif
}

enum FontText {
    /// "U+00E5 Latin Small Letter A With Ring Above"
    static func name(_ scalar: Unicode.Scalar) -> String {
        let code = "U+" + String(format: "%04X", scalar.value)
        guard let name = scalar.properties.name ?? scalar.properties.nameAlias else { return code }
        return "\(code) \(name.capitalized)"
    }
}

/// One font of a file (a collection has more), read off the main thread.
/// (A `CTFont` never changes, and can be used on any thread.)
nonisolated struct FontFace: @unchecked Sendable {
    let font: CTFont
    let family: String
    let style: String
    let facts: [(name: String, value: String)]
    let characters: [Unicode.Scalar]
    /// The text to show it with, of characters that it has.
    let sample: String

    /// No font is larger than this.
    private static let limit = 512 << 20

    static func read(_ url: URL) -> [FontFace] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit),
              let found = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] else { return [] }
        return found.map { FontFace(CTFontCreateWithFontDescriptor($0, 24, nil)) }
    }

    init(_ font: CTFont) {
        self.font = font
        func name(_ key: CFString) -> String {
            (CTFontCopyName(font, key) as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        family = CTFontCopyFamilyName(font) as String
        style = name(kCTFontSubFamilyNameKey)
        let characters = Self.characters(of: font)
        self.characters = characters
        let has = Set(characters)
        sample = Self.samples.first { $0.unicodeScalars.allSatisfy { $0 == " " || has.contains($0) } }
            ?? String(String.UnicodeScalarView(characters.filter { !$0.properties.isWhitespace }.prefix(24)))
        let axes = (CTFontCopyVariationAxes(font) as? [[CFString: Any]] ?? []).compactMap { axis -> String? in
            guard let name = axis[kCTFontVariationAxisNameKey] as? String, let low = axis[kCTFontVariationAxisMinimumValueKey] as? Double,
                  let high = axis[kCTFontVariationAxisMaximumValueKey] as? Double else { return nil }
            return "\(name), \(low.formatted()) to \(high.formatted())"
        }
        facts = [
            ("Full name", name(kCTFontFullNameKey)), ("Version", name(kCTFontVersionNameKey)), ("Can vary in", axes.joined(separator: "\n")),
            ("Glyphs", CTFontGetGlyphCount(font).formatted()), ("Designer", name(kCTFontDesignerNameKey)),
            ("Made by", name(kCTFontManufacturerNameKey)), ("Copyright", name(kCTFontCopyrightNameKey)),
            ("License", String(name(kCTFontLicenseNameKey).prefix(600))),
        ].filter { !$0.1.isEmpty }
    }

    private static let samples = [
        "The quick brown fox jumps over the lazy dog 0123456789", "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG",
        "Съешь ещё этих мягких французских булок", "Ξεσκεπάζω την ψυχοφθόρα βδελυγμία", "いろはにほへと ちりぬるを", "天地玄黄 宇宙洪荒", "다람쥐 헌 쳇바퀴에 타고파",
        "نص حكيم له سر قاطع", "דג סקרן שט בים",
    ]

    private static func characters(of font: CTFont) -> [Unicode.Scalar] {
        let set = CTFontCopyCharacterSet(font) as CharacterSet
        var found: [Unicode.Scalar] = []
        for plane in UInt8(0)...16 where set.hasMember(inPlane: plane) {
            for value in UInt32(plane) << 16...UInt32(plane) << 16 | 0xFFFF {
                guard let scalar = Unicode.Scalar(value), set.contains(scalar), value >= 0x20, !(0x7F..<0xA0).contains(value) else { continue }
                found.append(scalar)
            }
        }
        return found
    }
}

@Observable final class FontModel {
    var url: URL?
    var faces: [FontFace] = []
    var index = 0
    var failed = false
    @ObservationIgnored var choose: ((Int) -> Void)?
    @ObservationIgnored var headerResized: ((CGFloat) -> Void)?
    var face: FontFace? { faces.indices.contains(index) ? faces[index] : nil }
}

/// The name, the samples and the facts, above the characters.
private struct FontHeader: View {
    let model: FontModel
    @AppStorage(Prefs.textScaleKey) private var textScale = 1.0

    private var scale: CGFloat { CGFloat(textScale) }

    var body: some View {
        if let face = model.face {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(face.family).font(.honey(.title2, weight: .bold, scale: scale)).foregroundStyle(Color.honeyFg)
                        Text(face.style).font(.honey(.subheadline, weight: .semibold, scale: scale)).foregroundStyle(Color.honeyMuted)
                    }
                    .textSelection(.enabled)
                    Spacer(minLength: 12)
                    if model.faces.count > 1 {
                        Menu {
                            Picker("Font", selection: Binding(get: { model.index }, set: { model.choose?($0) })) {
                                ForEach(model.faces.indices, id: \.self) { Text(model.faces[$0].family + " " + model.faces[$0].style).tag($0) }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        } label: {
                            Label("\(model.index + 1) of \(model.faces.count) fonts", systemImage: "textformat")
                        }
                        .menuStyle(.button)
                        .buttonStyle(.honeyGlass)
                        .fixedSize()
                        .help("The file holds \(model.faces.count) fonts")
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    ForEach([14, 18, 24, 36, 48, 72], id: \.self) { size in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("\(size)").font(.honey(.footnote, weight: .semibold)).monospacedDigit().foregroundStyle(Color.honeyMuted)
                                .frame(width: 24, alignment: .trailing)
                                .accessibilityHidden(true)
                            Text(face.sample).font(Font(CTFontCreateCopyWithAttributes(face.font, CGFloat(size) * scale, nil, nil)))
                                .foregroundStyle(Color.honeyFg).lineLimit(1).fixedSize()
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
                                .accessibilityLabel("Sample, \(size) points")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                FactsTable("About", face.facts.map { ($0.name, $0.value) }, scale: scale).textSelection(.enabled)
                FactsLabel("Characters", scale: scale)
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 10)
            // As high as it needs at this width, whatever room it has now.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.headerResized?($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// The header and the characters, which scroll together.
final class FontPage: NSView {
    private let model: FontModel
    private let scroll = NSScrollView()
    private let page = FlippedView()
    private let header: NSHostingView<AnyView>
    let grid = FontGrid()
    private var message: NSView?
    /// How high the header is at this width, once SwiftUI has laid it out.
    private var headerHeight: CGFloat = 400

    init(model: FontModel) {
        self.model = model
        header = NSHostingView(rootView: AnyView(FontHeader(model: model)))
        super.init(frame: .zero)
        header.sizingOptions = []
        model.headerResized = { [weak self] in
            self?.headerHeight = $0
            self?.needsLayout = true
        }
        page.addSubview(header)
        page.addSubview(grid)
        scroll.documentView = page
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(redraw), name: .honeyThemeDidChange, object: nil)
        center.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        message?.frame = bounds
        arrange()
    }

    private func arrange() {
        let width = scroll.contentSize.width
        guard width > 0 else { return }
        let top = model.face == nil ? 0 : headerHeight
        header.frame = NSRect(x: 0, y: 0, width: width, height: top)
        let height = grid.height(for: width - 56)
        grid.frame = NSRect(x: 28, y: top, width: max(0, width - 56), height: height)
        // Clear of the status bar.
        page.frame = NSRect(x: 0, y: 0, width: width, height: max(top + height + 60, scroll.contentSize.height))
    }

    func update() {
        message?.removeFromSuperview()
        message = nil
        scroll.isHidden = model.failed
        if model.failed {
            let view = ViewerMessage(symbol: FileIcon.font.symbol, title: "Kiri can’t show this font",
                                     detail: "The file is damaged, or is a kind of font that macOS doesn’t read.", url: model.url).hosted()
            view.frame = bounds
            addSubview(view)
            message = view
        }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    @objc private func redraw() { grid.needsDisplay = true }

    /// The text size. (Posted on the thread that changed a setting.)
    @objc private nonisolated func defaultsChanged() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.grid.applyScale() else { return }
                self.needsLayout = true
            }
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// All the characters of a font, in cells. Only those that show are drawn.
/// A click or the arrow keys select one, and ⌘C copies it.
final class FontGrid: NSView {
    var face: FontFace? {
        didSet {
            index = nil
            needsDisplay = true
        }
    }
    var onSelect: (() -> Void)?
    private var index: Int?
    private var scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1

    var selected: Unicode.Scalar? { index.flatMap { i in face.flatMap { $0.characters.indices.contains(i) ? $0.characters[i] : nil } } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    private var side: CGFloat { (52 * scale).rounded() }
    private func columns(_ width: CGFloat) -> Int { max(1, Int(width / side)) }
    func height(for width: CGFloat) -> CGFloat {
        let count = face?.characters.count ?? 0, columns = columns(width)
        return CGFloat((count + columns - 1) / columns) * side
    }

    /// False when it is the same.
    func applyScale() -> Bool {
        let new = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        guard new != scale else { return false }
        scale = new
        needsDisplay = true
        return true
    }

    private func cell(_ i: Int) -> NSRect {
        let columns = columns(bounds.width), width = bounds.width / CGFloat(columns)
        return NSRect(x: CGFloat(i % columns) * width, y: CGFloat(i / columns) * side, width: width, height: side)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let face, let context = NSGraphicsContext.current?.cgContext, !face.characters.isEmpty else { return }
        let columns = columns(bounds.width)
        let first = max(0, Int(dirtyRect.minY / side)) * columns
        let last = min(face.characters.count, (Int(dirtyRect.maxY / side) + 1) * columns)
        guard first < last else { return }
        let font = CTFontCreateCopyWithAttributes(face.font, side * 0.5, nil, nil)
        let middle = (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2
        let ink = NSColor.honey(Honey.fg), accent = NSColor.honey(Honey.accent)
        for i in first..<last {
            let cell = cell(i)
            if i == index {
                accent.withAlphaComponent(0.28).setFill()
                NSBezierPath(roundedRect: cell.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
            }
            var units = Array(String(face.characters[i]).utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count), let glyph = glyphs.first else { continue }
            var advance = CGSize.zero, drawn = glyph
            CTFontGetAdvancesForGlyphs(font, .horizontal, &drawn, &advance, 1)
            context.saveGState()
            context.clip(to: cell.insetBy(dx: 1, dy: 1))
            context.textMatrix = .identity
            context.translateBy(x: cell.midX - advance.width / 2, y: cell.midY + middle)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(ink.cgColor)
            var place = CGPoint.zero
            CTFontDrawGlyphs(font, &drawn, &place, 1, context)
            context.restoreGState()
        }
    }

    func select(_ new: Int?) {
        guard let face else { return }
        let new = new.map { min(max(0, $0), face.characters.count - 1) }
        guard new != index, new.map({ $0 >= 0 }) ?? true else { return }
        for i in [index, new].compactMap(\.self) { setNeedsDisplay(cell(i)) }
        index = new
        if let new { scrollToVisible(cell(new).insetBy(dx: 0, dy: -8)) }
        NSAccessibility.post(element: self, notification: .valueChanged)
        onSelect?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil), columns = columns(bounds.width)
        guard let face, bounds.contains(point) else { return }
        let i = Int(point.y / side) * columns + min(columns - 1, Int(point.x / (bounds.width / CGFloat(columns))))
        select(i < face.characters.count ? i : nil)
    }

    override func keyDown(with event: NSEvent) {
        let columns = columns(bounds.width)
        let step: Int? = switch event.specialKey {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -columns
        case .downArrow: columns
        default: nil
        }
        // (Without a selection, up and down scroll the page.)
        guard let step, event.modifierFlags.isDisjoint(with: [.command, .control, .option]), let index else {
            return interpretKeyEvents([event])
        }
        if let face, face.characters.indices.contains(index + step) { select(index + step) }
    }

    override func moveUp(_ sender: Any?) { enclosingScrollView?.scrollLineUp(sender) }
    override func moveDown(_ sender: Any?) { enclosingScrollView?.scrollLineDown(sender) }
    override func moveRight(_ sender: Any?) { select(0) }
    override func scrollPageUp(_ sender: Any?) { enclosingScrollView?.scrollPageUp(sender) }
    override func scrollPageDown(_ sender: Any?) { enclosingScrollView?.scrollPageDown(sender) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { enclosingScrollView?.documentView?.scroll(.zero) }
    override func scrollToEndOfDocument(_ sender: Any?) { scrollToVisible(NSRect(x: 0, y: bounds.maxY - 1, width: 1, height: 1)) }
    override func cancelOperation(_ sender: Any?) { select(nil) }

    @objc func copy(_ sender: Any?) {
        guard let selected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(selected), forType: .string)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Characters of the font" }
    override func accessibilityValue() -> Any? { selected.map(FontText.name) }
}

extension FontGrid: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(copy(_:)) || selected != nil }
}
