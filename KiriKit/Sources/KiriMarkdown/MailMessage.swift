import Foundation

/// A mail as a file (`.eml`, RFC 5322 and MIME): its fields, and its parts,
/// one in another. Reads the text that the editor has.
struct MailMessage {
    struct Part {
        var fields: [(name: String, value: String)] = []
        /// "text/html", in lower case.
        var type = "text/plain"
        var parameters: [String: String] = [:]
        /// "attachment" or "inline", where it says.
        var disposition: String?
        var fileName: String?
        var encoding = ""
        /// Its content, in the bytes of the file.
        var content: Range<Int> = 0..<0
        var children: [Part] = []

        func field(_ name: String) -> String? { fields.first { $0.name == name }?.value }
        /// `Content-ID` without its brackets.
        var id: String? { field("content-id").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")) } }
    }

    let bytes: [UInt8]
    private(set) var root = Part()
    private var parts = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
        root = part(0..<bytes.count, depth: 0)
    }

    // MARK: Parts

    private mutating func part(_ range: Range<Int>, depth: Int) -> Part {
        parts += 1
        var part = Part()
        var at = range.lowerBound
        var lines: [String] = []
        while at < range.upperBound {
            let end = endOfLine(at, in: range)
            let line = trimmed(at..<end)
            at = min(end + 1, range.upperBound)
            if line.isEmpty { break }
            let text = String(decoding: bytes[line], as: UTF8.self)
            if let first = text.first, first == " " || first == "\t", !lines.isEmpty { lines[lines.count - 1] += text } else { lines.append(text) }
        }
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            part.fields.append((line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(),
                                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        part.content = at..<range.upperBound
        if let value = part.field("content-type") {
            let (type, parameters) = Self.parameters(value)
            if type.contains("/") { part.type = type }
            part.parameters = parameters
        }
        var fileName = part.parameters["name"]
        if let value = part.field("content-disposition") {
            let (disposition, parameters) = Self.parameters(value)
            part.disposition = disposition
            fileName = parameters["filename"] ?? fileName
        }
        part.fileName = fileName.map(MailText.decodeWords)
        part.encoding = part.field("content-transfer-encoding")?.lowercased() ?? ""

        if part.type.hasPrefix("multipart/"), let boundary = part.parameters["boundary"], !boundary.isEmpty, depth < 20 {
            for child in ranges(between: Array("--\(boundary)".utf8), in: part.content) where parts < 2000 {
                part.children.append(self.part(child, depth: depth + 1))
            }
        }
        return part
    }

    private func endOfLine(_ start: Int, in range: Range<Int>) -> Int {
        var i = start
        while i < range.upperBound, bytes[i] != 0x0A { i += 1 }
        return i
    }

    /// Without the CR at the end.
    private func trimmed(_ line: Range<Int>) -> Range<Int> {
        !line.isEmpty && bytes[line.upperBound - 1] == 0x0D ? line.lowerBound..<line.upperBound - 1 : line
    }

    private func ranges(between marker: [UInt8], in range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        var at = range.lowerBound
        while at < range.upperBound {
            let end = endOfLine(at, in: range)
            if bytes[at] == 0x2D, end - at >= marker.count, bytes[at..<at + marker.count].elementsEqual(marker) {
                let rest = bytes[(at + marker.count)..<end].filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }
                if rest.isEmpty || rest == [0x2D, 0x2D] {
                    // (The line break before the marker is the marker's.)
                    if let start { out.append(start..<max(start, trimmed(start..<max(start, at - 1)).upperBound)) }
                    start = rest.isEmpty ? min(end + 1, range.upperBound) : nil
                    if !rest.isEmpty { return out }
                }
            }
            at = end + 1
        }
        if let start { out.append(start..<range.upperBound) }
        return out
    }

    /// `text/html; charset="utf-8"`, also with a value in pieces or with a
    /// character set (RFC 2231: `filename*0*=utf-8''a%20b`).
    static func parameters(_ value: String) -> (String, [String: String]) {
        var parts = [""], quoted = false, escaped = false
        for c in value {
            if escaped { parts[parts.count - 1].append(c); escaped = false; continue }
            if c == "\\", quoted { escaped = true } else if c == "\"" { quoted.toggle() } else if c == ";", !quoted { parts.append("") } else {
                parts[parts.count - 1].append(c)
            }
        }
        var plain: [String: String] = [:], pieces: [String: [(Int, String, Bool)]] = [:]
        for part in parts.dropFirst() {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let name = part[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            let names = name.split(separator: "*", omittingEmptySubsequences: false)
            if names.count == 1 { plain[name] = value } else {
                pieces[String(names[0]), default: []].append((Int(names[1]) ?? 0, value, name.hasSuffix("*")))
            }
        }
        for (name, all) in pieces {
            var charset = "utf-8", bytes: [UInt8] = []
            for (index, piece) in all.sorted(by: { $0.0 < $1.0 }).enumerated() {
                var text = piece.1
                if piece.2, index == 0 {
                    let marks = text.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if marks.count == 3 { (charset, text) = (String(marks[0]), String(marks[2])) }
                }
                bytes += piece.2 ? MailText.unescaped(Array(text.utf8), mark: 0x25) : Array(text.utf8)
            }
            plain[name] = MailText.decode(bytes, charset: charset)
        }
        return (parts[0].trimmingCharacters(in: .whitespaces).lowercased(), plain)
    }

    // MARK: Content

    /// The bytes that a part stands for.
    func data(_ part: Part) -> [UInt8] {
        switch part.encoding {
        case "base64": Data(base64Encoded: Data(bytes[part.content]), options: .ignoreUnknownCharacters).map { [UInt8]($0) } ?? []
        case "quoted-printable": MailText.quotedPrintable(bytes[part.content])
        default: Array(bytes[part.content])
        }
    }

    /// How many bytes that is, without making them.
    func size(_ part: Part) -> Int {
        switch part.encoding {
        case "base64":
            let digits = bytes[part.content].reduce(0) { $1 > 0x20 && $1 != 0x3D ? $0 + 1 : $0 }
            return digits * 3 / 4
        case "quoted-printable": return MailText.quotedPrintable(bytes[part.content]).count
        default: return part.content.count
        }
    }

    func text(_ part: Part) -> String {
        // (As it is in the file, the editor has read its characters.)
        guard part.encoding == "base64" || part.encoding == "quoted-printable" else { return String(decoding: bytes[part.content], as: UTF8.self) }
        return MailText.decode(data(part), charset: part.parameters["charset"] ?? "utf-8")
    }

    /// The line of the file that `offset` is on (1-based).
    func line(at offset: Int) -> Int { bytes[..<min(offset, bytes.count)].reduce(1) { $1 == 0x0A ? $0 + 1 : $0 } }
}

/// The ways that mails write characters.
enum MailText {
    /// `=C3=A5`, with a `=` at the end of a line that goes on.
    static func quotedPrintable(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        while i < bytes.endIndex {
            guard bytes[i] == 0x3D else { out.append(bytes[i]); i += 1; continue }
            if i + 2 < bytes.endIndex, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) {
                out.append(high << 4 | low)
                i += 3
                continue
            }
            var j = i + 1
            while j < bytes.endIndex, bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0D { j += 1 }
            if j >= bytes.endIndex || bytes[j] == 0x0A { i = j + 1 } else { out.append(0x3D); i += 1 }
        }
        return out
    }

    /// Bytes written as a mark and two digits.
    static func unescaped(_ bytes: [UInt8], mark: UInt8) -> [UInt8] {
        var out: [UInt8] = [], i = 0
        while i < bytes.count {
            if bytes[i] == mark, i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) {
                out.append(high << 4 | low)
                i += 3
            } else { out.append(bytes[i]); i += 1 }
        }
        return out
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x37
        case 0x61...0x66: byte - 0x57
        default: nil
        }
    }

    /// `=?utf-8?B?…?=` and `=?iso-8859-1?Q?…?=` in a field (RFC 2047).
    static func decodeWords(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        var out = "", rest = Substring(text)
        // Words next to each other are one text, and may share a character.
        var charset = "", bytes: [UInt8] = []
        func flush() {
            if !bytes.isEmpty { out += decode(bytes, charset: charset) }
            bytes = []
        }
        while let start = rest.range(of: "=?") {
            let fields = rest[start.upperBound...].split(separator: "?", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, fields[3].hasPrefix("="), fields[1].count == 1 else {
                flush()
                out += rest[..<start.upperBound]
                rest = rest[start.upperBound...]
                continue
            }
            let before = rest[..<start.lowerBound]
            if bytes.isEmpty || !before.allSatisfy(\.isWhitespace) {
                flush()
                out += before
            }
            let name = String(fields[0].split(separator: "*").first ?? "utf-8")
            if name.lowercased() != charset.lowercased() { flush() }
            charset = name
            if fields[1].lowercased() == "b" {
                bytes += Data(base64Encoded: String(fields[2]), options: .ignoreUnknownCharacters).map { [UInt8]($0) } ?? []
            } else {
                bytes += unescaped(Array(fields[2].utf8).map { $0 == 0x5F ? 0x20 : $0 }, mark: 0x3D)
            }
            rest = fields[3].dropFirst()
        }
        flush()
        return out + rest
    }

    static func decode(_ bytes: [UInt8], charset: String) -> String {
        let name = charset.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if let encoding = encoding(name), let text = String(bytes: bytes, encoding: encoding) { return text }
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
    }

    private static func encoding(_ name: String) -> String.Encoding? {
        switch name {
        case "utf-8", "utf8", "us-ascii", "ascii", "": return .utf8
        // (What says it is Latin 1 is often Windows' larger one.)
        case "iso-8859-1", "latin1", "windows-1252", "cp1252": return .windowsCP1252
        case "iso-8859-2": return .isoLatin2
        case "windows-1250": return .windowsCP1250
        case "windows-1251": return .windowsCP1251
        case "windows-1253": return .windowsCP1253
        case "windows-1254", "iso-8859-9": return .windowsCP1254
        case "utf-16": return .utf16
        case "shift_jis", "shift-jis", "sjis": return .shiftJIS
        case "iso-2022-jp": return .iso2022JP
        case "euc-jp": return .japaneseEUC
        default:
            #if canImport(Darwin)
            let found = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            return found == kCFStringEncodingInvalidId ? nil : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(found))
            #else
            return nil
            #endif
        }
    }

    /// The people of a field: `"Ada, L." <ada@example.com>, bo@example.com`.
    static func people(_ field: String) -> [(name: String?, address: String)] {
        var entries = [""], quoted = false, depth = 0, escaped = false
        for c in field {
            if escaped { escaped = false } else if c == "\\", quoted { escaped = true } else if c == "\"" { quoted.toggle() } else if !quoted {
                if c == "<" || c == "(" { depth += 1 }
                if c == ">" || c == ")" { depth = max(0, depth - 1) }
                // (`Team: a@b, c@d;` is a group with a name.)
                if depth == 0, c == "," || c == ";" { entries.append(""); continue }
                if depth == 0, c == ":" { entries[entries.count - 1] = ""; continue }
            }
            entries[entries.count - 1].append(c)
        }
        return entries.compactMap { entry in
            let entry = entry.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { return nil }
            guard let open = entry.lastIndex(of: "<"), let close = entry.lastIndex(of: ">"), open < close else {
                return (nil, decodeWords(entry))
            }
            let name = entry[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")).replacingOccurrences(of: "\\\"", with: "\"")
            return (name.isEmpty ? nil : decodeWords(name), String(entry[entry.index(after: open)..<close]))
        }
    }

    /// `Thu, 24 Dec 2026 09:00:00 +0100 (CET)`
    static func date(_ field: String) -> Date? {
        var text = field.split(separator: "(").first.map(String.init) ?? field
        if let comma = text.firstIndex(of: ",") { text = String(text[text.index(after: comma)...]) }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm:ss zzz", "d MMM yy HH:mm:ss Z", "d MMM yyyy HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
