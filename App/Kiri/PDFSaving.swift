import CryptoKit
import Foundation
import KiriKit
import PDFKit

/// Writing an annotated PDF. A PDF is written whole, by PDFKit, and what it
/// wrote is read again and compared before it takes the place of anything:
/// whatever goes wrong, the file that was there stays as it was, byte for
/// byte.
extension PDFFile {
    enum SaveError: LocalizedError {
        /// It can't be saved now, or at all.
        case unavailable
        case notWritten
        /// What was written isn't what shows.
        case different(page: Int?)

        var errorDescription: String? { "The PDF couldn’t be saved." }

        /// (AppKit's alert puts this after "The document … could not be saved.")
        var failureReason: String? {
            switch self {
            case .unavailable: "Kiri is still reading the file, or it can’t be annotated."
            case .notWritten: "macOS couldn’t write the file."
            case .different(let page?): "What was written didn’t match what shows on page \(page + 1)."
            case .different(nil): "What was written couldn’t be read again."
            }
        }

        var recoverySuggestion: String? { "Your file is as it was, and your annotations are still open here." }
    }

    #if DEBUG || KIRI_SELFTEST
    /// The next file written is spoilt before it is checked, for a self-test.
    static var spoilsNextForTests = false
    /// Where files were written, for the self-test.
    static var writtenForTests: [URL] = []
    #endif

    /// Writes the document to `url`: beside it first, and in its place only
    /// once the new file has been checked. `copying`: for a copy of a signed
    /// file, which is made to lose the signature.
    func write(to url: URL, copying: Bool = false) throws {
        guard let document, state == .ready, !document.isLocked, limit == nil || copying && limit == .signed else {
            throw SaveError.unavailable
        }
        // A note or a text box with nothing in it yet isn't for the file.
        let draft = typing.flatMap { $0.isNew && $0.isBlank ? $0.mark : nil }
        if let draft { draft.page.removeAnnotation(draft.annotation) }
        defer { if let draft { draft.page.addAnnotation(draft.annotation) } }
        let files = FileManager.default
        let new = url.deletingLastPathComponent().appendingPathComponent(".kiri-\(UUID().uuidString).pdf")
        defer { try? files.removeItem(at: new) }
        guard document.write(to: new) else { throw SaveError.notWritten }
        try repair(new)
        #if DEBUG || KIRI_SELFTEST
        Self.writtenForTests.append(url)
        if Self.spoilsNextForTests {
            Self.spoilsNextForTests = false
            let other = PDFDocument(url: new)
            if let page = other?.page(at: 0), let mark = page.annotations.last(where: Self.isMark) { page.removeAnnotation(mark) }
            other?.write(to: new)
        }
        #endif
        try check(new, against: document)
        let digest = SHA256.hash(data: try Data(contentsOf: new, options: .mappedIfSafe))
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: new)
        } else {
            try files.moveItem(at: new, to: url)
        }
        writtenDigest = digest
        typing?.isWritten = true
    }

    /// Puts in what macOS leaves out of the fonts for new text.
    private func repair(_ url: URL) throws {
        guard let pieces = PDFFontLengths.repaired(try Data(contentsOf: url, options: .mappedIfSafe)) else { return }
        // (Beside it: the pieces are parts of the file.)
        let whole = url.deletingPathExtension().appendingPathExtension("whole.pdf")
        defer { try? FileManager.default.removeItem(at: whole) }
        try Data().write(to: whole)
        let file = try FileHandle(forWritingTo: whole)
        defer { try? file.close() }
        for piece in pieces { try file.write(contentsOf: piece) }
        try file.close()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: whole)
    }

    /// The file at `url` opens, without a password, with the pages and each
    /// page's annotations that `document` has.
    private func check(_ url: URL, against document: PDFDocument) throws {
        guard let written = PDFDocument(url: url), !written.isLocked, written.pageCount == document.pageCount else {
            throw SaveError.different(page: nil)
        }
        // From the file's own page tree: PDFKit takes seconds to find the
        // pages of a file with thousands.
        let found = PDFContents.annotations(ofFileAt: url)
        for i in 0..<document.pageCount {
            let agrees = autoreleasepool { () -> Bool in
                guard let page = document.page(at: i) else { return false }
                let expected = page.annotations.compactMap { print(of: $0) }
                if let found, found.count == document.pageCount, AnnotationPrint.agree(expected, found[i]) { return true }
                // An annotation written in some odd way: what PDFKit makes
                // of it now is what counts.
                guard let again = written.page(at: i) else { return false }
                return AnnotationPrint.agree(expected, again.annotations.compactMap { print(of: $0, color: true) })
            }
            if !agrees { throw SaveError.different(page: i) }
        }
    }

    /// (A note's window isn't compared: PDFKit makes those itself.)
    private func print(of annotation: PDFAnnotation, color: Bool = false) -> AnnotationPrint? {
        guard let type = annotation.type, type != "Popup" else { return nil }
        var parts: [Double]?
        if color || touched.contains(ObjectIdentifier(annotation)),
           let color = annotation.value(forAnnotationKey: .color) as? NSColor, color.colorSpace.colorSpaceModel == .rgb {
            parts = [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
        }
        var ink: AnnotationPrint.Ink?
        if parts != nil, type == "Ink", let paths = annotation.paths {
            let points = paths.flatMap { InkStroke.strokes(of: $0.cgPath) }.flatMap { [$0.start] + $0.steps.map(\.end) }
            ink = .init(points: points.map { CGPoint(x: $0.x + annotation.bounds.minX, y: $0.y + annotation.bounds.minY) },
                        width: Double(annotation.border?.lineWidth ?? 1))
        }
        // (A link's or a form field's isn't the person's text.)
        return AnnotationPrint(subtype: type, rect: annotation.bounds, color: parts, text: Self.isMark(annotation) ? annotation.contents : nil, ink: ink)
    }
}

/// What a PDF's own objects say, where PDFKit doesn't tell or takes long to.
nonisolated enum PDFContents {
    /// Deeper or larger than any real file: one that goes round in circles.
    private static let deepest = 64
    private static let most = 200_000

    /// The annotations of each page, straight from the page tree; nil when
    /// it can't be followed.
    static func annotations(ofFileAt url: URL) -> [[AnnotationPrint]]? {
        guard let document = CGPDFDocument(url as CFURL), let catalog = document.catalog,
              let root = dictionary(catalog, "Pages") else { return nil }
        var pages: [[AnnotationPrint]] = []
        var seen = 0
        func walk(_ node: CGPDFDictionaryRef, _ depth: Int) -> Bool {
            seen += 1
            guard depth < deepest, seen < most else { return false }
            guard let kids = array(node, "Kids") else {
                pages.append(array(node, "Annots").map(prints) ?? [])
                return true
            }
            for i in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(kids, i, &kid), let kid, walk(kid, depth + 1) else { return false }
            }
            return true
        }
        return walk(root, 0) ? pages : nil
    }

    private static func prints(_ annotations: CGPDFArrayRef) -> [AnnotationPrint] {
        (0..<CGPDFArrayGetCount(annotations)).compactMap { i in
            var one: CGPDFDictionaryRef?
            var name: UnsafePointer<CChar>?
            guard CGPDFArrayGetDictionary(annotations, i, &one), let one, CGPDFDictionaryGetName(one, "Subtype", &name), let name else {
                return nil
            }
            let subtype = String(cString: name)
            guard subtype != "Popup" else { return nil }
            let corners = array(one, "Rect").map(numbers) ?? []
            let rect = corners.count == 4 ? CGRect(x: corners[0], y: corners[1], width: corners[2] - corners[0], height: corners[3] - corners[1]) : .zero
            let color = array(one, "C").map(numbers) ?? []
            let text = ["Link", "Widget"].contains(subtype) ? nil : string(one, "Contents")
            return AnnotationPrint(subtype: subtype, rect: rect, color: color.count == 3 ? color : nil, text: text, ink: subtype == "Ink" ? ink(one) : nil)
        }
    }

    private static func ink(_ entry: CGPDFDictionaryRef) -> AnnotationPrint.Ink? {
        guard let lines = array(entry, "InkList"), let width = dictionary(entry, "BS").flatMap({ number($0, "W") }) else { return nil }
        var points: [CGPoint] = []
        for i in 0..<CGPDFArrayGetCount(lines) {
            var line: CGPDFArrayRef?
            guard CGPDFArrayGetArray(lines, i, &line), let line else { return nil }
            let parts = numbers(line)
            points += stride(from: 0, to: parts.count - 1, by: 2).map { CGPoint(x: parts[$0], y: parts[$0 + 1]) }
        }
        return .init(points: points, width: width)
    }

    /// Whether the file has a digital signature that is still about it: a
    /// signature field that is signed, or a right given with one.
    static func isSigned(_ data: Data) -> Bool {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog else { return false }
        if let rights = dictionary(catalog, "Perms") {
            for key in ["DocMDP", "UR3", "UR"] where dictionary(rights, key).map({ holds($0, data) }) == true { return true }
        }
        guard let form = dictionary(catalog, "AcroForm"), let fields = array(form, "Fields") else { return false }
        var seen = 0
        /// `inherited`: a field's type may be on the one above it.
        func signed(_ fields: CGPDFArrayRef, _ inherited: Bool, _ depth: Int) -> Bool {
            for i in 0..<CGPDFArrayGetCount(fields) {
                seen += 1
                // (Can't tell: rather one file too many left alone.)
                guard depth < deepest, seen < most else { return true }
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(fields, i, &field), let field else { continue }
                var name: UnsafePointer<CChar>?
                let isSignature = CGPDFDictionaryGetName(field, "FT", &name) ? name.map { String(cString: $0) } == "Sig" : inherited
                if isSignature, let value = dictionary(field, "V"), holds(value, data) { return true }
                if let kids = array(field, "Kids"), signed(kids, isSignature, depth + 1) { return true }
            }
            return false
        }
        return signed(fields, false, 0)
    }

    private static func holds(_ signature: CGPDFDictionaryRef, _ data: Data) -> Bool {
        PDFSignature.covers(array(signature, "ByteRange").map { numbers($0).compactMap { Int(exactly: $0) } } ?? [], data)
    }

    static func dictionary(_ from: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var found: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(from, key, &found) ? found : nil
    }

    static func array(_ from: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var found: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(from, key, &found) ? found : nil
    }

    static func numbers(_ array: CGPDFArrayRef) -> [Double] {
        (0..<CGPDFArrayGetCount(array)).compactMap { i in
            var number: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &number) ? Double(number) : nil
        }
    }
}
