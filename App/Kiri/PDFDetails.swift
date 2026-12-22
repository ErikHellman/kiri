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
    /// What it is drawn with has other proportions than the annotation, so it
    /// is stretched to fit (ISO 32000-1, 12.5.5). PDFKit writes the look of
    /// one that is moved again, and leaves that out.
    var isStretched = false
    /// PDFKit draws it again right in another color. Not one that can be
    /// seen through, with a cloudy border or with words on a line: it leaves
    /// those out. (A highlight lets the text through in any case.)
    var takesColor = true
    /// How a drawing looks, when drawing it again would lose nothing: only
    /// then can its color and width be changed.
    var ink: InkLook?
    /// It is an answer to another note, and shows in that one's card.
    var isReply = false
    var replies: [Reply] = []

    /// An answer to a note, as Acrobat and others write them.
    struct Reply: Sendable, Equatable {
        let author: String
        let text: String
    }

    /// For one the file's own objects don't agree with PDFKit about.
    static let unknown = PDFDetails(editable: false, takesColor: false)
}

nonisolated extension PDFContents {
    static func needsDetails(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Text" || annotation.type == "FreeText" || PDFFile.isMark(annotation) && annotation.contents?.isEmpty == false
            || annotation.type == "Ink" || annotation.type != "Highlight" && PDFViewer.recolored.contains(annotation.type ?? "")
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
            found[ObjectIdentifier(annotation)] = details(raw[i], rotation: rotation, page: page)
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

    private static func details(_ entry: CGPDFDictionaryRef, rotation: Int, page: CGPDFPage?) -> PDFDetails {
        var details = PDFDetails()
        details.rich = string(entry, "RC")
        let plain = details.rich.map(AnnotationRichText.isPlain) ?? true
        // (LockedContents, ISO 32000-1, 12.5.3.)
        let locked = (number(entry, "F").map { Int($0) } ?? 0) & 512 != 0
        details.editable = plain && !locked
        details.isStretched = isStretched(entry)
        // (Kiri would write a text box without the stretch.)
        if details.isStretched, name(entry, "Subtype") == "FreeText" { details.editable = false }
        var hasWords: CGPDFBoolean = 0
        _ = CGPDFDictionaryGetBoolean(entry, "Cap", &hasWords)
        if name(entry, "Subtype") != "Highlight", (number(entry, "CA") ?? 1) < 1 || dictionary(entry, "BE") != nil || hasWords != 0 { details.takesColor = false }
        if name(entry, "Subtype") == "Ink", let page { details.ink = InkReader.look(of: entry, on: page) }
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

    private static func isStretched(_ entry: CGPDFDictionaryRef) -> Bool {
        var stream: CGPDFStreamRef?
        guard let looks = dictionary(entry, "AP"), CGPDFDictionaryGetStream(looks, "N", &stream), let stream, let info = CGPDFStreamGetDictionary(stream),
              let box = array(info, "BBox").map(numbers), box.count == 4, let rect = array(entry, "Rect").map(numbers), rect.count == 4 else { return false }
        var shown = CGRect(x: min(box[0], box[2]), y: min(box[1], box[3]), width: abs(box[2] - box[0]), height: abs(box[3] - box[1]))
        if let turn = array(info, "Matrix").map(numbers), turn.count == 6 {
            shown = shown.applying(CGAffineTransform(a: turn[0], b: turn[1], c: turn[2], d: turn[3], tx: turn[4], ty: turn[5]))
        }
        let width = abs(rect[2] - rect[0]), height = abs(rect[3] - rect[1])
        guard shown.width > 0, shown.height > 0, width > 0, height > 0 else { return false }
        // (A little is only how the numbers were rounded.)
        return abs(width / shown.width * shown.height / height - 1) > 0.03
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
            if object["hasShadow"] as? Bool == true || (object["strokeWidth"] as? Double ?? 0) > 0 { return true }
            if object["NSAttributeInfo"] != nil, !runsAreAlike(plist) { return true }
        }
        let looks: Set<String> = ["NSUnderline", "NSStrikethrough", "NSShadow", "NSStrokeWidth", "NSBackgroundColor", "NSSuperScript"]
        return objects.contains { ($0 as? String).map(looks.contains) == true }
    }

    /// The runs of an archived text differ only by the fonts macOS itself
    /// takes for characters the text's font has none for, such as emoji.
    private static func runsAreAlike(_ archive: [String: Any]) -> Bool {
        // (Written as XML, an archive's references are numbers to follow. Under
        // their own name they would be read as references again.)
        guard let xml = (try? PropertyListSerialization.data(fromPropertyList: archive, format: .xml, options: 0)).flatMap({ String(data: $0, encoding: .utf8) }),
              let plist = try? PropertyListSerialization.propertyList(from: Data(xml.replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>to</key>").utf8),
                                                                      format: nil) as? [String: Any],
              let objects = plist["$objects"] as? [Any] else { return false }
        func follow(_ value: Any?) -> Any? {
            guard let number = (value as? [String: Any])?["to"] as? Int, objects.indices.contains(number) else { return value }
            return objects[number]
        }
        for case let text as [String: Any] in objects where text["NSAttributeInfo"] != nil {
            let words = follow(text["NSString"]), string = words as? String ?? (words as? [String: Any])?["NS.string"] as? String
            guard let string, let runs = (follow(text["NSAttributes"]) as? [String: Any])?["NS.objects"] as? [Any] else { return false }
            var fonts: [(name: String, size: Double)] = [], others = Set<String>()
            for case let run as [String: Any] in runs.map(follow) {
                guard let keys = run["NS.keys"] as? [Any], let values = run["NS.objects"] as? [Any], keys.count == values.count else { return false }
                var rest: [String] = []
                for (key, value) in zip(keys, values) {
                    guard let key = follow(key) as? String, let value = follow(value) as? [String: Any] else { return false }
                    switch key {
                    case "NSFont":
                        guard let name = follow(value["NSName"]) as? String, let size = value["NSSize"] as? Double else { return false }
                        fonts.append((name, size))
                    case "NSOriginalFont": break
                    case "NSParagraphStyle": rest.append("alignment \(value["NSAlignment"] ?? 0)")
                    default: rest.append("\(key) \(value.filter { $0.key != "$class" }.map { "\($0) \($1)" }.sorted())")
                    }
                }
                others.insert(rest.sorted().joined(separator: ", "))
            }
            guard others.count == 1, let first = fonts.first, fonts.allSatisfy({ $0.size == first.size }) else { return false }
            // Alike when each font is one that macOS picks for this text in
            // one of them.
            let names = Set(fonts.map(\.name))
            guard names.contains(where: { names.isSubset(of: fontsPicked(for: string, in: $0, size: first.size)) }) else { return false }
        }
        return true
    }

    private static func fontsPicked(for text: String, in name: String, size: Double) -> Set<String> {
        guard let font = NSFont(name: name, size: size) else { return [] }
        let fixed = NSMutableAttributedString(string: text, attributes: [.font: font]), all = NSRange(location: 0, length: fixed.length)
        fixed.fixFontAttribute(in: all)
        var names: Set<String> = [name]
        fixed.enumerateAttribute(.font, in: all) { value, _, _ in if let font = value as? NSFont { names.insert(font.fontName) } }
        return names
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

    static func name(_ from: CGPDFDictionaryRef, _ key: String) -> String? {
        var found: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(from, key, &found) ? found.map { String(cString: $0) } : nil
    }

    static func number(_ from: CGPDFDictionaryRef, _ key: String) -> Double? {
        var found: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(from, key, &found) ? Double(found) : nil
    }
}
