import Foundation

/// Bytes as the hex view writes them, and as a person types or pastes them.
public enum HexText {
    static let digits = Array("0123456789ABCDEF".utf8)

    /// "48 65 6C 6C 6F".
    public static func string(_ bytes: some Collection<UInt8>) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 3)
        for b in bytes {
            if !out.isEmpty { out.append(0x20) }
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The value of a hex digit, or nil.
    public static func digit(_ character: Character) -> UInt8? {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }

    /// The bytes that `text` writes in hex: "48656C", "48 65 6c",
    /// "0x48, 0x65", "\x48\x65" or "48:65". Nil when it is something else
    /// or a digit is missing its other half.
    public static func bytes(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        let separators: Set<Character> = [" ", "\t", "\n", "\r", "\r\n", ",", ":", ";", "-", "{", "}"]
        for part in text.split(whereSeparator: separators.contains) {
            var rest = String(part).replacingOccurrences(of: "\\x", with: " ")
            if rest.lowercased().hasPrefix("0x") { rest = String(rest.dropFirst(2)) }
            for word in rest.split(separator: " ") {
                let values = word.compactMap(digit)
                guard values.count == word.count else { return nil }
                // One digit alone is a byte ("0x0, 0xA"); in a run they pair.
                if values.count == 1 { out.append(values[0]); continue }
                guard values.count.isMultiple(of: 2) else { return nil }
                for i in stride(from: 0, to: values.count, by: 2) { out.append(values[i] << 4 | values[i + 1]) }
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The offset that `text` names: "496" is decimal; "0x1F0", "1F0h",
    /// "$1F0" and anything with a letter A to F in it are hex. Nil for
    /// anything else and for one past the end of a file of `size` bytes.
    public static func offset(_ text: String, size: Int) -> Int? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased().filter { $0 != "," && $0 != "_" && $0 != " " }
        var hex = false
        if s.hasPrefix("0x") { hex = true; s.removeFirst(2) } else if s.hasPrefix("$") { hex = true; s.removeFirst() }
        if s.hasSuffix("h") { hex = true; s.removeLast() }
        guard !s.isEmpty, s.allSatisfy({ digit($0) != nil }) else { return nil }
        if s.contains(where: \.isLetter) { hex = true }
        guard let value = Int(s, radix: hex ? 16 : 10), value < max(size, 1) else { return nil }
        return value
    }

    /// "0x1F0".
    public static func offset(_ value: Int) -> String { "0x" + String(value, radix: 16, uppercase: true) }

    /// `value` for the column of offsets: at least `width` digits.
    public static func column(_ value: Int, width: Int) -> String {
        let s = String(value, radix: 16, uppercase: true)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }

    /// How many digits the column of offsets has in a file of `size` bytes:
    /// eight, or more for one over 4 GB.
    public static func columnWidth(size: Int) -> Int { max(8, String(max(0, size - 1), radix: 16).count) }

    /// How a byte shows in the text column: itself if it is a letter, digit
    /// or sign of ASCII, else a dot.
    public static func character(_ byte: UInt8) -> Character {
        (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : "·"
    }
}

/// Where things are in a row of the hex view, in widths of a character: the
/// bytes in hex, eight and eight, and then the same bytes as text.
public struct HexRow: Equatable, Sendable {
    /// Bytes in a row: 16, or 8 or 4 where there is no room for them.
    public let bytes: Int

    public init(bytes: Int) { self.bytes = bytes }

    /// The most bytes of 16, 8 and 4 whose row fits in `width` characters.
    public init(fitting width: Double) {
        bytes = [16, 8].first { Double(HexRow(bytes: $0).width) <= width } ?? 4
    }

    /// Between the bytes in hex and the text.
    static let gap = 3

    /// The column of byte `i`'s first digit.
    public func hexColumn(_ i: Int) -> Int { i * 3 + (i >= 8 ? 1 : 0) }
    /// The column of byte `i` as text.
    public func textColumn(_ i: Int) -> Int { hexColumn(bytes - 1) + 2 + Self.gap + i }
    /// How wide a row is.
    public var width: Int { textColumn(bytes) }

    /// What is at a point of a row: a byte, in hex or as text.
    public struct Hit: Equatable, Sendable {
        public let byte: Int
        public let inText: Bool
        /// On the byte's right half: a selection dragged to there takes it.
        public let after: Bool
    }

    /// The byte nearest to `column` (in characters from the row's start).
    public func hit(_ column: Double) -> Hit {
        let textStart = Double(textColumn(0))
        if column >= textStart - Double(Self.gap) / 2 {
            let i = min(max(0, Int(column - textStart)), bytes - 1)
            return Hit(byte: i, inText: true, after: column - textStart - Double(i) >= 0.5)
        }
        let i = (0..<bytes).last { Double(hexColumn($0)) - 0.5 <= column } ?? 0
        return Hit(byte: i, inText: false, after: column - Double(hexColumn(i)) >= 1)
    }
}

extension HexText {
    /// A file that starts with `head` is a Mach-O program or library, for
    /// one processor or for several.
    public static func isMacProgram(_ head: [UInt8]) -> Bool {
        guard head.count >= 8 else { return false }
        switch Array(head[..<4]) {
        case [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE]: return true
        // (A Java class starts the same; its version, 45 and up, is where
        // the number of processors is.)
        case [0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF]: return head[4] == 0 && head[5] == 0 && head[6] == 0 && head[7] < 40
        default: return false
        }
    }
}
