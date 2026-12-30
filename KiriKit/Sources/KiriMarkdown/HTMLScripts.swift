import Foundation

/// What scripts an HTML file has, read from its text.
///
/// WebKit can't say it: with scripts off, its parser leaves `<script>`
/// elements and `onclick` and the like out of the page. This is for the
/// notice only. What may run is up to the web view and the policy
/// (`HTMLPage`), whatever is found here.
public struct HTMLScripts: Equatable, Sendable {
    /// The file has something that would run.
    public var any = false
    /// One of its scripts comes from the internet.
    public var remote = false

    public init(any: Bool = false, remote: Bool = false) {
        self.any = any
        self.remote = remote
    }

    /// Reads `html` (UTF-8) once, tag by tag, as a browser does: a comment,
    /// a style or a title has no tags in it.
    public init(in html: Data) {
        html.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes.bindMemory(to: UInt8.self))
            while !(any && remote), let tag = reader.nextTag() { add(tag) }
        }
    }

    private mutating func add(_ tag: Reader.Tag) {
        for (name, value) in tag.attributes {
            if name.count > 2, name.hasPrefix("on") { any = true }
            if ["href", "action", "formaction", "src"].contains(name), value.lowercased().hasPrefix("javascript:") { any = true }
            if name == "srcdoc" {
                let inner = HTMLScripts(in: Data(value.utf8))
                any = any || inner.any
                remote = remote || inner.remote
            }
        }
        guard tag.name == "script", Self.runs(type: tag["type"] ?? "") else { return }
        any = true
        // (An SVG's script has an `href`.)
        let source = (tag["src"] ?? tag["href"] ?? tag["xlink:href"] ?? "").lowercased()
        if ["http:", "https:", "//"].contains(where: source.hasPrefix) { remote = true }
    }

    /// A script's type: none, JavaScript's, or a module. Others are data.
    private static func runs(type: String) -> Bool {
        let type = type.lowercased()
        return type.isEmpty || type == "module" || type.contains("javascript") || type.contains("ecmascript")
    }
}

/// The start tags of an HTML text, one after another.
private struct Reader {
    struct Tag {
        var name: String
        var attributes: [(name: String, value: String)] = []
        /// (The first of two with the same name counts.)
        subscript(name: String) -> String? { attributes.first { $0.name == name }?.value }
    }

    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0
    /// The elements whose end tag was looked for in vain: once each.
    private var endless: Set<String> = []

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    /// What these have in them is text up to their end tag.
    private static let textOnly: Set<String> = ["script", "style", "title", "textarea", "xmp", "noembed", "noframes", "iframe"]

    /// The next start tag, or nil at the end.
    mutating func nextTag() -> Tag? {
        while at < bytes.count {
            guard starts(with: "<") else { at += 1; continue }
            at += 1
            if starts(with: "!--") {
                skipComment()
            } else if at < bytes.count, Self.isLetter(bytes[at]) {
                return tag()
            }
        }
        return nil
    }

    private mutating func skipComment() {
        at += 3
        // (`<!-->` and `<!--->` are whole comments.)
        if starts(with: ">") || starts(with: "->") { return }
        while at < bytes.count, !starts(with: "-->"), !starts(with: "--!>") { at += 1 }
    }

    private mutating func tag() -> Tag {
        var tag = Tag(name: word(until: " />").lowercased())
        while at < bytes.count, !starts(with: ">") {
            if Self.isSpace(bytes[at]) || starts(with: "/") { at += 1 } else { tag.attributes.append(attribute()) }
        }
        if Self.textOnly.contains(tag.name) { skipText(of: tag.name) }
        return tag
    }

    private mutating func attribute() -> (name: String, value: String) {
        // (A `=` that comes first is a part of the name.)
        let start = starts(with: "=") ? "=" : ""
        at += start.utf8.count
        let name = start + word(until: " />=").lowercased()
        skipSpace()
        guard starts(with: "=") else { return (name, "") }
        at += 1
        skipSpace()
        let value: String
        if starts(with: "\"") || starts(with: "'") {
            let quote = starts(with: "'") ? "'" : "\""
            at += 1
            value = word(until: quote)
            at += 1
        } else {
            value = word(until: " >")
        }
        return (name, value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// To the end tag of `name`. Without one (`<title/>` in XHTML) it stays.
    private mutating func skipText(of name: String) {
        guard !endless.contains(name) else { return }
        let start = at
        while at < bytes.count {
            if starts(with: "</" + name) { return }
            at += 1
        }
        at = start
        endless.insert(name)
    }

    /// The text up to one of `ends` (a space there is any space) or the end.
    private mutating func word(until ends: String) -> String {
        let start = at
        while at < bytes.count, !ends.utf8.contains(Self.isSpace(bytes[at]) ? UInt8(ascii: " ") : bytes[at]) { at += 1 }
        return String(decoding: bytes[start..<at], as: UTF8.self)
    }

    private mutating func skipSpace() {
        while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
    }

    /// Whether `text` (in lower case) is next, in any case.
    private func starts(with text: String) -> Bool {
        let text = text.utf8
        guard at + text.count <= bytes.count else { return false }
        return zip(text, bytes[at...]).allSatisfy { $0 == (0x41...0x5A ~= $1 ? $1 | 0x20 : $1) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || 0x09...0x0D ~= byte }
    private static func isLetter(_ byte: UInt8) -> Bool { 0x61...0x7A ~= byte | 0x20 }
}
