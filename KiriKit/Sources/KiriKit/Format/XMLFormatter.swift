import Foundation

/// Formats XML (`TextFormatter`): each element of a list of elements on a
/// line of its own, indented by its depth.
///
/// In XML the blanks can be content. So the formatter changes them only
/// between elements with no text among them: an element with text keeps
/// all that is in it, letter for letter. So does one with
/// `xml:space="preserve"`, and the text of an SVG picture.
public struct XMLFormatter: TextFormatter {
    public init() {}

    public var selectionScope: FormatScope { .content }

    public func format(_ source: FormatSource, options: FormatOptions) async throws -> String {
        try await onLargeStack { try formatted(source, options: options) }
    }

    func formatted(_ source: FormatSource, options: FormatOptions) throws -> String {
        let parser = XMLParts(source.text)
        let nodes = try parser.parse(isFragment: source.isFragment)
        var printer = XMLPrinter(source: parser.source, options: options)
        printer.print(nodes, level: 0)
        return options.ending(printer.writer.text, like: source)
    }
}

// MARK: - The parts of a text

struct XMLNode {
    enum Kind { case element, text, comment, other }
    var kind: Kind
    /// All of it, an element with its tags.
    var range: Range<Int>
    /// Line breaks between it and what is before it.
    var newlinesBefore = 0
    /// Something, if only a space, stands between it and what is before it.
    var gapBefore = false

    // An element's:
    var name = 0..<0
    var attributes: [XMLAttribute] = []
    /// `/>`, or `>` with an end tag.
    var closesItself = false
    /// What stands before that `>` or `/>`.
    var end = XMLAttribute.Gap.none
    /// Between the tags.
    var content = 0..<0
    var endTag = 0..<0
    var children: [XMLNode] = []
    /// The blanks in it are content.
    var keepsContent = false
}

struct XMLAttribute {
    enum Gap { case none, space, newline }
    var gap: Gap
    var name: Range<Int>
    /// With its quotes.
    var value: Range<Int>
}

// MARK: - Reading

/// Reads XML into `XMLNode`s, or says in words what is wrong with it.
final class XMLParts {
    let source: [UInt8]
    private var at = 0
    private var depth = 0

    static let deepest = 200

    init(_ text: String) {
        source = Array(text.utf8)
        if source.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    private func byte(_ i: Int) -> UInt8? { i < source.count ? source[i] : nil }
    private func isBlank(_ c: UInt8?) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
    private func starts(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { source[at...].starts(with: $0) }
    }

    func parse(isFragment: Bool) throws -> [XMLNode] {
        let (nodes, keeps) = try nodes(inSVG: false, isTop: true)
        guard !keeps else {
            let text = nodes.first { $0.kind == .text }?.range.lowerBound
            throw FormatError(isFragment ? "Select whole elements, without text around them" : "Text doesn't belong outside the elements", at: text)
        }
        guard isFragment || nodes.isEmpty || nodes.filter({ $0.kind == .element }).count == 1 else {
            throw FormatError("The file needs one element around all others", at: nodes.filter { $0.kind == .element }.dropFirst().first?.range.lowerBound)
        }
        return nodes
    }

    /// Up to the next end tag. `keeps`: there is text among them, so that
    /// the blanks count.
    private func nodes(inSVG: Bool, isTop: Bool = false) throws -> (nodes: [XMLNode], keeps: Bool) {
        var nodes: [XMLNode] = []
        var keeps = false
        while true {
            let start = at
            var newlines = 0
            while isBlank(byte(at)) {
                if source[at] == 0x0A { newlines += 1 }
                at += 1
            }
            let isGap = at > start
            guard at < source.count else { return (nodes, keeps) }
            if starts("</") {
                guard isTop else { return (nodes, keeps) }
                throw FormatError("This end tag has no start", at: at)
            }
            var node: XMLNode
            if source[at] != 0x3C {
                let text = at
                while at < source.count, source[at] != 0x3C { at += 1 }
                node = XMLNode(kind: .text, range: text..<at)
                keeps = true
            } else if starts("<!--") {
                node = XMLNode(kind: .comment, range: try until("-->", "This comment has no end"))
            } else if starts("<![CDATA[") {
                node = XMLNode(kind: .text, range: try until("]]>", "This CDATA has no end"))
                keeps = true
            } else if starts("<?") {
                node = XMLNode(kind: .other, range: try until("?>", "This <? has no ?>"))
            } else if starts("<!") {
                node = XMLNode(kind: .other, range: try documentType())
            } else {
                node = try element(inSVG: inSVG)
                // A space alone between two elements is one between words.
                if isGap, newlines == 0, nodes.last?.kind == .element { keeps = true }
            }
            node.newlinesBefore = newlines
            node.gapBefore = isGap
            nodes.append(node)
        }
    }

    private func until(_ end: StaticString, _ error: String) throws -> Range<Int> {
        let start = at
        at += 2
        while at < source.count {
            if starts(end) {
                at += end.utf8CodeUnitCount
                return start..<at
            }
            at += 1
        }
        throw FormatError(error, at: start)
    }

    /// `<!DOCTYPE … [ … ]>`
    private func documentType() throws -> Range<Int> {
        let start = at
        var brackets = 0
        while at < source.count {
            switch source[at] {
            case 0x22, 0x27:
                guard let end = source[(at + 1)...].firstIndex(of: source[at]) else { throw FormatError("This <! has no end", at: start) }
                at = end
            case 0x3C where at > start && starts("<!--"):
                at = try until("-->", "This comment has no end").upperBound - 1
            case 0x5B: brackets += 1
            case 0x5D: brackets -= 1
            case 0x3E where brackets <= 0:
                at += 1
                return start..<at
            default: break
            }
            at += 1
        }
        throw FormatError("This <! has no end", at: start)
    }

    private func name() -> Range<Int> {
        let start = at
        while let c = byte(at), !isBlank(c), ![0x3C, 0x3E, 0x2F, 0x3D, 0x22, 0x27].contains(c) { at += 1 }
        return start..<at
    }

    private func gap() -> XMLAttribute.Gap {
        let start = at
        while isBlank(byte(at)) { at += 1 }
        return at == start ? .none : source[start..<at].contains(0x0A) ? .newline : .space
    }

    private func element(inSVG: Bool) throws -> XMLNode {
        let start = at
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { throw FormatError("The elements are nested too deeply to format", at: at) }
        at += 1
        var node = XMLNode(kind: .element, range: start..<at)
        node.name = name()
        guard !node.name.isEmpty, let first = byte(node.name.lowerBound), !(0x30...0x39).contains(first), first != 0x2D else {
            throw FormatError("A < in text is written as &lt;", at: start)
        }
        while true {
            let gap = gap()
            guard let c = byte(at) else { throw FormatError("This tag has no >", at: start) }
            if c == 0x3E || starts("/>") {
                node.end = gap
                node.closesItself = c == 0x2F
                at += c == 0x2F ? 2 : 1
                break
            }
            let attribute = name()
            guard !attribute.isEmpty else { throw FormatError("This doesn't belong in a tag", at: at) }
            guard gap != .none else { throw FormatError("A space is missing here", at: attribute.lowerBound) }
            _ = self.gap()
            guard byte(at) == 0x3D else { throw FormatError("An attribute needs a value: name=\"value\"", at: attribute.lowerBound) }
            at += 1
            _ = self.gap()
            guard let quote = byte(at), quote == 0x22 || quote == 0x27 else { throw FormatError("The value of an attribute needs quotes", at: at) }
            let value = at
            guard let end = source[(at + 1)...].firstIndex(of: quote) else { throw FormatError("This value has no closing quote", at: value) }
            guard !source[value..<end].contains(0x3C) else { throw FormatError("This value has no closing quote, or a < in it that is written as &lt;", at: value) }
            at = end + 1
            node.attributes.append(XMLAttribute(gap: gap, name: attribute, value: value..<at))
        }
        guard !node.closesItself else {
            node.range = start..<at
            return node
        }

        let contentStart = at
        let name = source[node.name]
        let isSVG = inSVG || name.elementsEqual("svg".utf8)
        let (children, hasText) = try nodes(inSVG: isSVG)
        // (`nodes` stops at an end tag or at the end.)
        guard at < source.count else { throw FormatError("<\(String(decoding: name, as: UTF8.self))> has no end tag", at: start) }
        let endTag = at
        at += 2
        let endName = self.name()
        _ = gap()
        guard source[endName] == name, byte(at) == 0x3E else {
            throw FormatError("</\(String(decoding: source[endName], as: UTF8.self))> stands where </\(String(decoding: name, as: UTF8.self))> belongs", at: endTag)
        }
        at += 1
        node.content = contentStart..<endTag
        node.endTag = endName
        node.children = children
        node.range = start..<at
        node.keepsContent = hasText || children.isEmpty || keepsSpace(node) || (isSVG && Self.svgText.contains { name.elementsEqual($0.utf8) })
        return node
    }

    /// Elements of SVG that show the text in them, or run it.
    private static let svgText = ["text", "tspan", "textPath", "title", "desc", "style", "script", "foreignObject"]

    private func keepsSpace(_ node: XMLNode) -> Bool {
        node.attributes.contains {
            source[$0.name].elementsEqual("xml:space".utf8) && source[$0.value].dropFirst().dropLast().elementsEqual("preserve".utf8)
        }
    }
}

// MARK: - Writing

struct XMLPrinter {
    let source: [UInt8]
    let options: FormatOptions
    var writer: FormatWriter

    init(source: [UInt8], options: FormatOptions) {
        self.source = source
        self.options = options
        writer = FormatWriter(options, reserving: source.count)
    }

    mutating func print(_ nodes: [XMLNode], level: Int) {
        for (i, node) in nodes.enumerated() {
            if i > 0 {
                if node.kind == .comment, node.newlinesBefore == 0, node.gapBefore {
                    // It says something of what is before it on the line.
                    writer.write(" ")
                } else {
                    if node.newlinesBefore > 1 { writer.blankLine() }
                    writer.newline(level)
                }
            }
            if node.kind == .element { print(element: node, level: level) } else { writer.write(raw: source[node.range]) }
        }
    }

    private mutating func print(element node: XMLNode, level: Int) {
        writer.write("<")
        writer.write(raw: source[node.name])
        for attribute in node.attributes {
            write(attribute.gap, level: level + 1)
            writer.write(raw: source[attribute.name])
            writer.write("=")
            writer.write(raw: source[attribute.value])
        }
        // `<br />` and `<br/>` both stay as they are.
        if node.closesItself || node.end == .newline { write(node.end, level: level) }
        guard !node.closesItself else { writer.write("/>"); return }
        writer.write(">")
        if node.keepsContent {
            writer.write(raw: source[node.content])
        } else {
            // A property list has its one value right under its first line.
            let inner = source[node.name].elementsEqual("plist".utf8) && level == 0 ? level : level + 1
            writer.newline(inner)
            print(node.children, level: inner)
            writer.newline(level)
        }
        writer.write("</")
        writer.write(raw: source[node.endTag])
        writer.write(">")
    }

    private mutating func write(_ gap: XMLAttribute.Gap, level: Int) {
        switch gap {
        case .none: break
        case .space: writer.write(" ")
        case .newline: writer.newline(level)
        }
    }
}
