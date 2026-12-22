import AppKit
import KiriKit
import PDFKit

/// How a drawing looks, when that is all lines of one width: what the pen
/// makes, and most of what other apps do.
nonisolated struct InkLook: Sendable {
    /// From the bottom left corner of the annotation's bounds, so moving it
    /// is only a change of those.
    var strokes: [InkStroke]
    var width: Double
    var cap = CGLineCap.round
    var join = CGLineJoin.round
}

/// Lines drawn on a page: one annotation for each time the pen went down.
/// Those of other apps are read as this class too (`PDFItemClasses`), and
/// keep the look they have in the file (a pen's pressure, a see-through
/// marker) until one gets another color or width. That is only offered for
/// one whose look is known to the last part (`PDFDetails.ink`), and it is
/// Kiri's to draw from then on.
nonisolated final class InkAnnotation: PDFAnnotation, @unchecked Sendable {
    /// Nil while it looks as the file has it. (Set on the main thread,
    /// where files are written.)
    private(set) var look: InkLook?
    private var drawn: CGPath?
    private var rows: [[CGPoint]]?

    /// All that a change of its color or width is.
    struct State {
        var look: InkLook
        var bounds: CGRect
        var color: NSColor
    }

    /// `strokes` in the page's space; nil for none.
    static func new(_ strokes: [InkStroke], width: Double, color: NSColor, on page: PDFPage) -> InkAnnotation? {
        let lines = InkLines.bounds(of: strokes.map { $0.flattened(tolerance: 0.1) })
        guard !lines.isNull else { return nil }
        // Half a point more, for the soft edge of the line. Nothing of it is off the page.
        let bounds = lines.insetBy(dx: -width / 2 - 0.5, dy: -width / 2 - 0.5).intersection(page.bounds(for: .cropBox))
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let ink = InkAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        // PDFKit signs what is new with the Mac's user name.
        ink.userName = nil
        ink.take(State(look: InkLook(strokes: strokes.map { $0.offset(x: -bounds.minX, y: -bounds.minY) }, width: width), bounds: bounds, color: color))
        // For an app that draws a drawing's points instead of its look: no
        // curves there, so as many points as it takes to look like one.
        for stroke in ink.look?.strokes ?? [] {
            let points = stroke.flattened(tolerance: 0.15), path = NSBezierPath()
            path.move(to: points[0])
            for point in points.dropFirst() { path.line(to: point) }
            // (A dot is a line to where it is.)
            if points.count == 1 { path.line(to: points[0]) }
            ink.add(path)
        }
        return ink
    }

    func take(_ state: State) {
        look = state.look
        drawn = nil
        rows = nil
        if bounds != state.bounds { place(at: state.bounds) }
        color = state.color
        let border = PDFBorder()
        border.lineWidth = state.look.width
        self.border = border
    }

    /// The same with another width; `page` keeps it from growing over its edge.
    static func state(_ state: State, width: Double, on page: PDFPage) -> State {
        let more = (width - state.look.width) / 2, box = page.bounds(for: .cropBox)
        var new = state, bounds = state.bounds.insetBy(dx: -more, dy: -more)
        if box.insetBy(dx: -0.5, dy: -0.5).contains(state.bounds) { bounds = bounds.intersection(box) }
        if bounds.isNull || bounds.width <= 0 || bounds.height <= 0 { bounds = state.bounds }
        new.bounds = bounds
        new.look.width = width
        new.look.strokes = state.look.strokes.map { $0.offset(x: state.bounds.minX - bounds.minX, y: state.bounds.minY - bounds.minY) }
        return new
    }

    /// Moves it. PDFKit only writes the points where they are now when it
    /// is given them again.
    func place(at new: CGRect) {
        let points = paths ?? []
        bounds = new
        points.forEach(remove)
        points.forEach(add)
    }

    /// Its lines on the page, as rows of points: the ones it has in the
    /// file, whatever is drawn along them.
    private var lines: [[CGPoint]] {
        if let rows { return rows }
        let strokes = look?.strokes ?? (paths ?? []).flatMap { InkStroke.strokes(of: $0.cgPath) }
        let found = strokes.map { $0.flattened(tolerance: 0.25) }
        rows = found
        return found
    }

    private var thickness: Double { look?.width ?? Double(border?.lineWidth ?? 1) }

    /// Whether `point` is on a line of it, or no further than `reach` from one.
    func isNear(_ point: CGPoint, reach: Double) -> Bool {
        guard bounds.insetBy(dx: -reach, dy: -reach).contains(point) else { return false }
        // (One without points: all there is to go by is its bounds.)
        guard !lines.isEmpty else { return true }
        let here = CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
        return InkLines.distance(from: here, to: lines) <= thickness / 2 + reach
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let look else { return super.draw(with: box, in: context) }
        let path = drawn ?? look.strokes.reduce(into: CGMutablePath()) { $0.add($1) }
        drawn = path
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: bounds.minX, y: bounds.minY)
        context.setStrokeColor(((value(forAnnotationKey: .color) as? NSColor) ?? .black).cgColor)
        context.setLineWidth(look.width)
        context.setLineCap(look.cap)
        context.setLineJoin(look.join)
        context.addPath(path)
        context.strokePath()
    }
}

nonisolated extension CGMutablePath {
    func add(_ stroke: InkStroke) {
        move(to: stroke.start)
        // (A line to where it is: with round ends, a dot.)
        if stroke.steps.isEmpty { addLine(to: stroke.start) }
        for step in stroke.steps { add(step) }
    }

    func add(_ step: InkStroke.Step) {
        switch step {
        case .line(let to): addLine(to: to)
        case .curve(let a, let b, let to): addCurve(to: to, control1: a, control2: b)
        }
    }
}

nonisolated extension InkStroke {
    /// The lines of a path. (A closed one goes back to its start.)
    static func strokes(of path: CGPath) -> [InkStroke] {
        var strokes: [InkStroke] = []
        path.applyWithBlock { element in
            let points = element.pointee.points
            func add(_ step: Step) { if !strokes.isEmpty { strokes[strokes.count - 1].steps.append(step) } }
            switch element.pointee.type {
            case .moveToPoint: strokes.append(InkStroke(start: points[0]))
            case .addLineToPoint: add(.line(points[0]))
            case .addQuadCurveToPoint: add(.curve(points[0], points[0], points[1]))
            case .addCurveToPoint: add(.curve(points[0], points[1], points[2]))
            case .closeSubpath: if let start = strokes.last?.start { add(.line(start)) }
            @unknown default: break
            }
        }
        return strokes
    }
}

/// Reads how a drawing of another app's looks from what the file has to
/// draw it with (its appearance stream): lines of one width and one color,
/// the color it says it has. Anything else there (a shape that is filled,
/// as a pen's pressure is; something see-through; dashes, a picture) and
/// there is no `InkLook` of it, since drawing it again would lose that.
nonisolated final class InkReader {
    fileprivate struct Graphics {
        var place: CGAffineTransform
        var width = 1.0
        var cap: Int32 = 0
        var join: Int32 = 0
        var color: [Double] = [0, 0, 0]
    }

    private let rect: CGRect
    private let resources: CGPDFDictionaryRef?
    fileprivate var now: Graphics
    private var saved: [Graphics] = []
    private var strokes: [InkStroke] = []
    private var path: [InkStroke] = []
    /// What a clip is made of: PDFKit writes one around everything.
    private var boxes: [CGRect] = []
    fileprivate var clips = false
    /// What all of its lines have in common.
    private var style: (width: Double, cap: Int32, join: Int32, color: [Double])?
    fileprivate var isPlain = true

    private init(rect: CGRect, place: CGAffineTransform, resources: CGPDFDictionaryRef?) {
        self.rect = rect
        self.resources = resources
        now = Graphics(place: place)
    }

    static func look(of entry: CGPDFDictionaryRef, on page: CGPDFPage) -> InkLook? {
        let corners = PDFContents.array(entry, "Rect").map(PDFContents.numbers) ?? []
        guard corners.count == 4 else { return nil }
        let rect = CGRect(x: min(corners[0], corners[2]), y: min(corners[1], corners[3]), width: abs(corners[2] - corners[0]), height: abs(corners[3] - corners[1]))
        // The color it says it has.
        var color = PDFContents.array(entry, "C").map(PDFContents.numbers) ?? []
        if color.count == 1 { color = [color[0], color[0], color[0]] }
        guard color.count == 3, (PDFContents.number(entry, "CA") ?? 1) >= 1, PDFContents.dictionary(entry, "BE") == nil,
              ["Normal", nil].contains(PDFContents.name(entry, "BM")) else { return nil }
        var stream: CGPDFStreamRef?
        guard let looks = PDFContents.dictionary(entry, "AP"), CGPDFDictionaryGetStream(looks, "N", &stream), let stream else {
            return PDFContents.dictionary(entry, "AP") == nil ? plain(entry, rect) : nil
        }
        guard let info = CGPDFStreamGetDictionary(stream) else { return nil }
        // Where the look goes: its box, turned as it says, is fitted into the
        // rectangle (ISO 32000-1, 12.5.5).
        let box = PDFContents.array(info, "BBox").map(PDFContents.numbers) ?? [], turn = PDFContents.array(info, "Matrix").map(PDFContents.numbers) ?? [1, 0, 0, 1, 0, 0]
        guard box.count == 4, turn.count == 6, PDFContents.dictionary(info, "Group").map(isHarmless(group:)) ?? true else { return nil }
        let own = CGAffineTransform(a: turn[0], b: turn[1], c: turn[2], d: turn[3], tx: turn[4], ty: turn[5])
        let shown = CGRect(x: min(box[0], box[2]), y: min(box[1], box[3]), width: abs(box[2] - box[0]), height: abs(box[3] - box[1])).applying(own)
        guard shown.width > 0, shown.height > 0 else { return nil }
        let fit = CGAffineTransform(translationX: -shown.minX, y: -shown.minY).concatenating(CGAffineTransform(scaleX: rect.width / shown.width, y: rect.height / shown.height))
        let resources = PDFContents.dictionary(info, "Resources")
        let reader = InkReader(rect: CGRect(origin: .zero, size: rect.size), place: own.concatenating(fit), resources: resources)
        return reader.read(stream, info, on: page, color: color)
    }

    /// One without a look: PDFKit, and others, draw its points with round
    /// ends. (Not dashed.)
    private static func plain(_ entry: CGPDFDictionaryRef, _ rect: CGRect) -> InkLook? {
        let border = PDFContents.array(entry, "Border").map(PDFContents.numbers) ?? [], style = PDFContents.dictionary(entry, "BS")
        if let style, PDFContents.name(style, "S").map({ $0 != "S" }) == true || PDFContents.array(style, "D") != nil { return nil }
        var parts = 0
        if let raw = PDFContents.array(entry, "Border") { parts = CGPDFArrayGetCount(raw) }
        guard parts <= 3, let list = PDFContents.array(entry, "InkList") else { return nil }
        let strokes = (0..<CGPDFArrayGetCount(list)).compactMap { i -> InkStroke? in
            var one: CGPDFArrayRef?
            guard CGPDFArrayGetArray(list, i, &one), let one else { return nil }
            let numbers = PDFContents.numbers(one)
            let points = stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0] - rect.minX, y: numbers[$0 + 1] - rect.minY) }
            return points.first.map { InkStroke(start: $0, steps: points.dropFirst().map(InkStroke.Step.line)) }
        }
        let width = style.flatMap { PDFContents.number($0, "W") } ?? (border.count > 2 ? border[2] : 1)
        return strokes.isEmpty || width <= 0 ? nil : InkLook(strokes: strokes, width: width)
    }

    /// (A group alone changes nothing: what is in it is one solid color.)
    private static func isHarmless(group: CGPDFDictionaryRef) -> Bool { PDFContents.name(group, "S") == "Transparency" }

    private func read(_ stream: CGPDFStreamRef, _ info: CGPDFDictionaryRef, on page: CGPDFPage, color: [Double]) -> InkLook? {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        Self.fill(table)
        let parent = CGPDFContentStreamCreateWithPage(page)
        let content = CGPDFContentStreamCreateWithStream(stream, resources ?? info, parent)
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
        let whole = CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(content)
        CGPDFContentStreamRelease(parent)
        CGPDFOperatorTableRelease(table)
        guard whole, isPlain, !strokes.isEmpty, let style, style.width > 0,
              zip(style.color, color).allSatisfy({ abs($0 - $1) < 0.02 }) else { return nil }
        return InkLook(strokes: strokes, width: style.width, cap: CGLineCap(rawValue: style.cap) ?? .butt, join: CGLineJoin(rawValue: style.join) ?? .miter)
    }

    // MARK: What it is drawn with

    private static func fill(_ table: CGPDFOperatorTableRef) {
        func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(table, name, callback) }
        on("q") { _, info in reader(info)?.save() }
        on("Q") { _, info in reader(info)?.restore() }
        on("cm") { scanner, info in reader(info)?.turn(numbers(scanner, 6)) }
        on("w") { scanner, info in reader(info)?.width(numbers(scanner, 1)) }
        on("J") { scanner, info in reader(info)?.now.cap = Int32(numbers(scanner, 1)?.first ?? 0) }
        on("j") { scanner, info in reader(info)?.now.join = Int32(numbers(scanner, 1)?.first ?? 0) }
        on("d") { scanner, info in reader(info)?.dash(scanner) }
        on("gs") { scanner, info in reader(info)?.state(scanner) }
        on("m") { scanner, info in reader(info)?.begin(numbers(scanner, 2)) }
        on("l") { scanner, info in reader(info)?.step(numbers(scanner, 2)) { .line($0[0]) } }
        on("c") { scanner, info in reader(info)?.step(numbers(scanner, 6)) { .curve($0[0], $0[1], $0[2]) } }
        on("y") { scanner, info in reader(info)?.step(numbers(scanner, 4)) { .curve($0[0], $0[1], $0[1]) } }
        on("v") { scanner, info in reader(info)?.bend(numbers(scanner, 4)) }
        on("re") { scanner, info in reader(info)?.box(numbers(scanner, 4)) }
        on("W") { _, info in reader(info)?.clips = true }
        on("W*") { _, info in reader(info)?.clips = true }
        on("n") { _, info in reader(info)?.end() }
        on("S") { _, info in reader(info)?.stroke() }
        for name in ["RG", "G", "SC", "SCN"] { on(name) { scanner, info in reader(info)?.color(scanner) } }
        // (A new color space begins at its black.)
        on("CS") { _, info in reader(info)?.now.color = [0, 0, 0] }
        for name in ["K", "h", "s", "b", "B", "b*", "B*", "f", "F", "f*", "sh", "Do", "BT", "BI", "EI"] {
            on(name) { _, info in reader(info)?.isPlain = false }
        }
    }

    private func save() { saved.append(now) }
    private func restore() { if let last = saved.popLast() { now = last } }

    private func turn(_ parts: [Double]?) {
        guard let parts else { isPlain = false; return }
        now.place = CGAffineTransform(a: parts[0], b: parts[1], c: parts[2], d: parts[3], tx: parts[4], ty: parts[5]).concatenating(now.place)
    }

    private func width(_ parts: [Double]?) { if let parts { now.width = parts[0] } else { isPlain = false } }

    private func dash(_ scanner: CGPDFScannerRef) {
        var array: CGPDFArrayRef?
        guard numbers(scanner, 1) != nil, CGPDFScannerPopArray(scanner, &array), let array, CGPDFArrayGetCount(array) == 0 else { isPlain = false; return }
    }

    /// Settings by name: only those that change nothing of a line.
    private func state(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name, let states = resources.flatMap({ PDFContents.dictionary($0, "ExtGState") }),
              let state = PDFContents.dictionary(states, String(cString: name)) else { isPlain = false; return }
        let blend = PDFContents.name(state, "BM"), mask = PDFContents.name(state, "SMask")
        let solid = ["CA", "ca"].allSatisfy { (PDFContents.number(state, $0) ?? 1) >= 1 }
        let others = ["LW", "LC", "LJ", "D"].contains { key in
            var any: CGPDFObjectRef?
            return CGPDFDictionaryGetObject(state, key, &any)
        }
        if !solid || others || ![nil, "Normal", "Compatible"].contains(blend) || mask != "None" && PDFContents.dictionary(state, "SMask") != nil { isPlain = false }
    }

    private func color(_ scanner: CGPDFScannerRef) {
        var parts: [Double] = []
        while parts.count < 5, let part = numbers(scanner, 1) { parts.insert(part[0], at: 0) }
        switch parts.count {
        case 1: now.color = [parts[0], parts[0], parts[0]]
        case 3: now.color = parts
        default: isPlain = false
        }
    }

    private func points(_ numbers: [Double]) -> [CGPoint] {
        stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]).applying(now.place) }
    }

    private func begin(_ numbers: [Double]?) {
        guard let numbers else { isPlain = false; return }
        path.append(InkStroke(start: points(numbers)[0]))
    }

    private func step(_ numbers: [Double]?, _ make: ([CGPoint]) -> InkStroke.Step) {
        guard let numbers, !path.isEmpty else { isPlain = false; return }
        path[path.count - 1].steps.append(make(points(numbers)))
    }

    /// A curve whose first bend is where it starts.
    private func bend(_ numbers: [Double]?) {
        guard let from = path.last.map({ $0.steps.last?.end ?? $0.start }) else { isPlain = false; return }
        step(numbers) { .curve(from, $0[0], $0[1]) }
    }

    private func box(_ parts: [Double]?) {
        guard let parts else { isPlain = false; return }
        boxes.append(CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]).applying(now.place))
    }

    private func end() {
        // A clip that cuts none of it.
        if clips, !path.isEmpty || !boxes.contains(where: { $0.insetBy(dx: -0.1, dy: -0.1).contains(rect) }) { isPlain = false }
        path = []
        boxes = []
        clips = false
    }

    private func stroke() {
        let place = now.place, scale = abs(place.a * place.d - place.b * place.c).squareRoot()
        // (Wider one way than the other, it isn't a line of one width.)
        let even = abs(abs(place.a) - abs(place.d)) < 0.01 * scale && abs(abs(place.b) - abs(place.c)) < 0.01 * scale
        let new = (width: now.width * scale, cap: now.cap, join: now.join, color: now.color)
        if let style, abs(style.width - new.width) > 0.001 || style.cap != new.cap || style.join != new.join || style.color != new.color { isPlain = false }
        if !even || clips || !boxes.isEmpty { isPlain = false }
        style = new
        strokes += path
        path = []
    }
}

// (C calls these back: not a method, which would need its type along.)

nonisolated private func reader(_ info: UnsafeMutableRawPointer?) -> InkReader? {
    info.map { Unmanaged<InkReader>.fromOpaque($0).takeUnretainedValue() }
}

/// The last `count` numbers before an operator, in their order.
nonisolated private func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [Double]? {
    var found: [Double] = []
    for _ in 0..<count {
        var number: CGPDFReal = 0
        guard CGPDFScannerPopNumber(scanner, &number) else { return nil }
        found.append(Double(number))
    }
    return found.reversed()
}
