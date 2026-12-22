import AppKit
import KiriKit
import PDFKit

/// What the file says of a note, a text box or a mark that PDFKit doesn't
/// tell: whether its text has formatting that changing it would lose, how a
/// text box looks, and the replies to a note. Read once, with the file, for
/// the pages that have any (`PDFContents.details`).
nonisolated struct PDFDetails: Sendable {
    /// Its text can be changed without losing anything it has.
    var editable = true
    /// The formatted text beside the plain one (`RC`): out of date once the
    /// text changes, so it is taken out then, and put back by Undo.
    var rich: String?
    /// A text box's font, size and color; nil when they can't be known, or
    /// not be drawn here.
    var style: TextBoxStyle?
    var alignment = NSTextAlignment.left
    /// A line goes from the box to something on the page. PDFKit would move
    /// the box and leave the line's place in the file as it was.
    var isCallout = false
    /// It is an answer to another note, and shows in that one's card.
    var isReply = false
    var replies: [Reply] = []

    /// An answer to a note, as Acrobat and others write them.
    struct Reply: Sendable, Equatable {
        let author: String
        let text: String
    }

    /// For one the file's own objects don't agree with PDFKit about.
    static let unknown = PDFDetails(editable: false)
}

nonisolated extension PDFContents {
    static func needsDetails(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Text" || annotation.type == "FreeText" || PDFFile.isMark(annotation) && annotation.contents?.isEmpty == false
    }

    /// The details of a page's annotations (`annotations` are PDFKit's, and
    /// `page` the file's own page); none for those that need none.
    static func details(of annotations: [PDFAnnotation], rotation: Int, page: CGPDFPage?) -> [ObjectIdentifier: PDFDetails] {
        let wanted = annotations.filter(needsDetails)
        guard !wanted.isEmpty else { return [:] }
        let raw = page?.dictionary.flatMap { array($0, "Annots") }.map(entries) ?? []
        var found: [ObjectIdentifier: PDFDetails] = [:]
        // PDFKit keeps the file's order; one it left out, or made up, is
        // skipped by what it is and says.
        var next = 0
        var owners: [(annotation: PDFAnnotation, entry: CGPDFDictionaryRef)] = []
        for annotation in wanted {
            guard let i = raw.indices.dropFirst(next).first(where: { i in
                name(raw[i], "Subtype") == annotation.type && same(string(raw[i], "Contents"), annotation.contents)
            }) else {
                found[ObjectIdentifier(annotation)] = .unknown
                continue
            }
            next = i + 1
            owners.append((annotation, raw[i]))
            found[ObjectIdentifier(annotation)] = details(raw[i], rotation: rotation)
        }
        for (annotation, entry) in owners where annotation.type == "Text" {
            guard let to = dictionary(entry, "IRT") else { continue }
            found[ObjectIdentifier(annotation)]?.isReply = true
            // (An answer to an answer shows with the first note.)
            var top = to
            for _ in 0..<32 { if let above = dictionary(top, "IRT") { top = above } else { break } }
            guard let owner = owners.first(where: { $0.entry == top }) else { continue }
            // "Accepted", "Marked": a state someone gave the note, not text.
            if string(entry, "State") != nil { continue }
            found[ObjectIdentifier(owner.annotation)]?.replies.append(.init(author: string(entry, "T") ?? "", text: annotation.contents ?? ""))
        }
        return found
    }

    private static func same(_ a: String?, _ b: String?) -> Bool {
        AnnotationPrint(subtype: "", rect: .zero, text: a) == AnnotationPrint(subtype: "", rect: .zero, text: b)
    }

    private static func details(_ entry: CGPDFDictionaryRef, rotation: Int) -> PDFDetails {
        var details = PDFDetails()
        details.rich = string(entry, "RC")
        let plain = details.rich.map(AnnotationRichText.isPlain) ?? true
        // (LockedContents, ISO 32000-1, 12.5.3.)
        let locked = (number(entry, "F").map { Int($0) } ?? 0) & 512 != 0
        details.editable = plain && !locked
        guard name(entry, "Subtype") == "FreeText" else { return details }
        details.isCallout = name(entry, "IT") == "FreeTextCallout"
        details.style = string(entry, "DA").flatMap(TextBoxStyle.init(appearance:)).flatMap { NSFont(name: $0.font, size: $0.size) == nil ? nil : $0 }
        switch number(entry, "Q") {
        case 1: details.alignment = .center
        case 2: details.alignment = .right
        default: break
        }
        // What Kiri's own boxes don't have, and would lose.
        let border = dictionary(entry, "BS").flatMap { number($0, "W") } ?? array(entry, "Border").map(numbers).flatMap { $0.count > 2 ? $0[2] : nil } ?? 0
        let turn = number(entry, "Rotate").map { ((Int($0) % 360) + 360) % 360 } ?? 0
        if details.isCallout || details.style == nil || border > 0 || (number(entry, "CA") ?? 1) < 1 || turn != ((rotation % 360) + 360) % 360
            || isFormatted(entry) || fonts(entry) > 1 && dictionary(entry, "AAPL:AKExtras") == nil {
            details.editable = false
        }
        return details
    }

    /// How many fonts the look of a text box has: with more than one, some
    /// of its text is bold, or another face.
    private static func fonts(_ entry: CGPDFDictionaryRef) -> Int {
        var stream: CGPDFStreamRef?
        guard let looks = dictionary(entry, "AP"), CGPDFDictionaryGetStream(looks, "N", &stream), let stream,
              let info = CGPDFStreamGetDictionary(stream), let resources = dictionary(info, "Resources"),
              let fonts = dictionary(resources, "Font") else { return 0 }
        return CGPDFDictionaryGetCount(fonts)
    }

    /// Preview, and PDFKit itself, keep a text box as AnnotationKit has it
    /// beside the standard one: an archive, whose text has more than one
    /// run when a part of it looks different.
    private static func isFormatted(_ entry: CGPDFDictionaryRef) -> Bool {
        guard let extras = dictionary(entry, "AAPL:AKExtras") else { return false }
        var text: CGPDFStringRef?
        guard CGPDFDictionaryGetString(extras, "AAPL:AKAnnotationObject", &text), let text, let bytes = CGPDFStringGetBytePtr(text),
              let archive = Data(base64Encoded: Data(bytes: bytes, count: CGPDFStringGetLength(text)), options: .ignoreUnknownCharacters),
              let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any],
              let objects = plist["$objects"] as? [Any] else { return true }
        for case let object as [String: Any] in objects {
            if object["NSAttributeInfo"] != nil || object["hasShadow"] as? Bool == true || (object["strokeWidth"] as? Double ?? 0) > 0 { return true }
        }
        let looks: Set<String> = ["NSUnderline", "NSStrikethrough", "NSShadow", "NSStrokeWidth", "NSBackgroundColor", "NSSuperScript"]
        return objects.contains { ($0 as? String).map(looks.contains) == true }
    }

    private static func entries(_ annotations: CGPDFArrayRef) -> [CGPDFDictionaryRef] {
        (0..<CGPDFArrayGetCount(annotations)).compactMap { i in
            var one: CGPDFDictionaryRef?
            return CGPDFArrayGetDictionary(annotations, i, &one) ? one : nil
        }
    }

    static func string(_ from: CGPDFDictionaryRef, _ key: String) -> String? {
        var found: CGPDFStringRef?
        if CGPDFDictionaryGetString(from, key, &found), let found { return CGPDFStringCopyTextString(found) as String? }
        // (A long one may be a stream.)
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(from, key, &stream), let stream, let data = CGPDFStreamCopyData(stream, &format) else { return nil }
        return String(data: data as Data, encoding: .utf8)
    }

    private static func name(_ from: CGPDFDictionaryRef, _ key: String) -> String? {
        var found: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(from, key, &found) ? found.map { String(cString: $0) } : nil
    }

    private static func number(_ from: CGPDFDictionaryRef, _ key: String) -> Double? {
        var found: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(from, key, &found) ? Double(found) : nil
    }
}
