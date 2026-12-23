import Foundation

/// Bytes in the form that certificates are written in (DER): a value with a
/// tag and a length, which can hold more of them.
struct DERValue {
    let tag: UInt8
    let bytes: ArraySlice<UInt8>

    /// The values that `bytes` holds, one after the other.
    static func all(in bytes: ArraySlice<UInt8>, limit: Int = 100_000) -> [DERValue] {
        var values: [DERValue] = [], at = bytes.startIndex
        while values.count < limit, let (value, next) = read(bytes, at) {
            // (Two zeros end a value that didn't say how long it is.)
            if value.tag == 0, value.bytes.isEmpty { break }
            values.append(value)
            at = next
        }
        return values
    }

    private static func read(_ bytes: ArraySlice<UInt8>, _ start: Int, depth: Int = 0) -> (DERValue, Int)? {
        guard depth < 50, start < bytes.endIndex - 1 else { return nil }
        let tag = bytes[start], first = bytes[start + 1]
        // (Tags of more than a byte aren't used in what this reads.)
        guard tag & 0x1F != 0x1F else { return nil }
        var at = start + 2
        if first == 0x80 {
            // Until two zeros.
            let content = at
            while let (value, next) = read(bytes, at, depth: depth + 1) {
                if value.tag == 0, value.bytes.isEmpty { return (DERValue(tag: tag, bytes: bytes[content..<at]), next) }
                at = next
            }
            return nil
        }
        var length = Int(first)
        if first > 0x80 {
            let count = Int(first & 0x7F)
            guard count <= 4, count <= bytes.endIndex - at else { return nil }
            length = bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
            at += count
        }
        guard length <= bytes.endIndex - at else { return nil }
        return (DERValue(tag: tag, bytes: bytes[at..<at + length]), at + length)
    }

    var children: [DERValue] { tag & 0x20 != 0 ? Self.all(in: bytes) : [] }

    /// "1.2.840.113549"
    var identifier: String? {
        guard tag == 0x06, let first = bytes.first else { return nil }
        var numbers = [min(Int(first) / 40, 2)], value = 0
        numbers.append(Int(first) - numbers[0] * 40)
        for byte in bytes.dropFirst() {
            guard value < 1 << 50 else { return nil }
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                numbers.append(value)
                value = 0
            }
        }
        return numbers.map(String.init).joined(separator: ".")
    }

    var text: String? {
        switch tag {
        case 0x0C, 0x12, 0x13, 0x16, 0x1A: String(decoding: bytes, as: UTF8.self)
        case 0x14: String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1)
        case 0x1E: String(bytes: bytes, encoding: .utf16BigEndian)
        default: nil
        }
    }

    /// `261224090000Z`, `20261224090000Z`
    var date: Date? {
        guard tag == 0x17 || tag == 0x18 else { return nil }
        let digits = bytes.prefix { $0 != 0x5A && $0 != 0x2E }.compactMap { (0x30...0x39).contains($0) ? Int($0) - 0x30 : nil }
        let size = tag == 0x17 ? 2 : 4
        guard digits.count >= size + 8 else { return nil }
        let two = { (i: Int) in i + 1 < digits.count ? digits[i] * 10 + digits[i + 1] : 0 }
        var year = digits[..<size].reduce(0) { $0 * 10 + $1 }
        if size == 2 { year += year < 50 ? 2000 : 1900 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar.date(from: DateComponents(year: year, month: two(size), day: two(size + 2), hour: two(size + 4), minute: two(size + 6),
                                                  second: two(size + 8)))
    }
}

/// What a certificate says (X.509). Nothing is checked: whether it is
/// trusted is for the Keychain to say.
public struct Certificate: Equatable, Sendable {
    /// A field of the name, as "Organization" and "Honey AB".
    public struct Field: Equatable, Sendable {
        public var name: String
        public var value: String
    }

    public var subject: [Field]
    public var issuer: [Field]
    public var starts: Date?
    public var expires: Date?
    /// As two digits a byte.
    public var serial: String
    /// "RSA, 2048 bits".
    public var key: String
    /// "SHA-256 with RSA".
    public var signature: String
    /// The sites and addresses it is for.
    public var names: [String]
    /// It can sign other certificates.
    public var isAuthority = false
    /// All of it, for its fingerprint.
    public var bytes: Data

    /// The name that says most.
    public var name: String { Self.name(subject) }
    public var issuerName: String { Self.name(issuer) }
    public var isSelfSigned: Bool { subject == issuer }

    private static func name(_ fields: [Field]) -> String {
        for wanted in ["Name", "Organization", "Unit"] {
            if let field = fields.first(where: { $0.name == wanted }) { return field.value }
        }
        return fields.first?.value ?? "Without a name"
    }

    public init?(_ data: Data) {
        guard let whole = DERValue.all(in: [UInt8](data)[...], limit: 1).first else { return nil }
        self.init(whole, bytes: data)
    }

    init?(_ whole: DERValue, bytes: Data) {
        let outer = whole.children
        guard whole.tag == 0x30, outer.count >= 2, outer[0].tag == 0x30 else { return nil }
        var parts = outer[0].children[...]
        if parts.first?.tag == 0xA0 { parts = parts.dropFirst() }
        let fields = Array(parts)
        guard fields.count >= 6, fields[0].tag == 0x02, fields[3].children.count == 2 else { return nil }
        var number = fields[0].bytes
        if number.count > 1, number.first == 0 { number = number.dropFirst() }
        serial = Self.hex(number)
        issuer = Self.fields(fields[2])
        starts = fields[3].children[0].date
        expires = fields[3].children[1].date
        subject = Self.fields(fields[4])
        key = Self.key(fields[5])
        signature = outer[1].children.first?.identifier.map { Self.signatures[$0] ?? $0 } ?? ""
        names = []
        self.bytes = bytes
        for item in fields.last(where: { $0.tag == 0xA3 })?.children.first?.children ?? [] {
            guard let id = item.children.first?.identifier, let content = item.children.last, content.tag == 0x04,
                  let value = DERValue.all(in: content.bytes, limit: 1).first else { continue }
            switch id {
            case "2.5.29.17":
                names = value.children.compactMap { name in
                    switch name.tag {
                    case 0x81, 0x82, 0x86: String(decoding: name.bytes, as: UTF8.self)
                    case 0x87: name.bytes.count == 4 ? name.bytes.map(String.init).joined(separator: ".") : nil
                    default: nil
                    }
                }
            case "2.5.29.19": isAuthority = value.children.first.map { $0.tag == 0x01 && $0.bytes.first != 0 } ?? false
            default: break
            }
        }
    }

    /// "0A:1B:2C"
    public static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: ":") }

    private static func fields(_ name: DERValue) -> [Field] {
        name.children.flatMap(\.children).compactMap { pair in
            guard let id = pair.children.first?.identifier, let value = pair.children.last?.text, !value.isEmpty else { return nil }
            return Field(name: labels[id] ?? id, value: value)
        }
    }

    private static func key(_ value: DERValue) -> String {
        guard let kind = value.children.first?.children, let id = kind.first?.identifier else { return "" }
        switch id {
        case "1.2.840.113549.1.1.1":
            // The first number in it is what its size is of.
            let numbers = value.children.last.flatMap { DERValue.all(in: $0.bytes.dropFirst(), limit: 1).first }?.children
            guard let modulus = numbers?.first?.bytes.drop(while: { $0 == 0 }), let top = modulus.first else { return "RSA" }
            return "RSA, \(modulus.count * 8 - top.leadingZeroBitCount) bits"
        case "1.2.840.10045.2.1":
            let curve = kind.dropFirst().first?.identifier
            let curves = ["1.2.840.10045.3.1.7": "P-256", "1.3.132.0.34": "P-384", "1.3.132.0.35": "P-521", "1.3.132.0.10": "secp256k1"]
            return "Elliptic curve" + (curve.map { ", \(curves[$0] ?? $0)" } ?? "")
        case "1.3.101.112": return "Ed25519"
        case "1.3.101.113": return "Ed448"
        default: return id
        }
    }

    private static let labels = [
        "2.5.4.3": "Name", "2.5.4.10": "Organization", "2.5.4.11": "Unit", "2.5.4.6": "Country", "2.5.4.7": "City", "2.5.4.8": "State",
        "2.5.4.5": "Serial number", "2.5.4.4": "Last name", "2.5.4.42": "First name", "1.2.840.113549.1.9.1": "Email",
        "0.9.2342.19200300.100.1.1": "User ID", "0.9.2342.19200300.100.1.25": "Domain", "2.5.4.97": "Organization ID",
    ]

    private static let signatures = [
        "1.2.840.113549.1.1.4": "MD5 with RSA", "1.2.840.113549.1.1.5": "SHA-1 with RSA", "1.2.840.113549.1.1.10": "RSA-PSS",
        "1.2.840.113549.1.1.11": "SHA-256 with RSA", "1.2.840.113549.1.1.12": "SHA-384 with RSA", "1.2.840.113549.1.1.13": "SHA-512 with RSA",
        "1.2.840.10045.4.1": "SHA-1 with ECDSA", "1.2.840.10045.4.3.2": "SHA-256 with ECDSA", "1.2.840.10045.4.3.3": "SHA-384 with ECDSA",
        "1.2.840.10045.4.3.4": "SHA-512 with ECDSA", "1.3.101.112": "Ed25519", "1.3.101.113": "Ed448",
    ]
}

/// A provisioning profile: a signed property list that says which app a team
/// may run, where, and with which certificates.
public struct ProvisioningProfile: Sendable {
    public var name: String
    public var appID: String?
    public var team: String?
    public var platforms: [String]
    public var uuid: String?
    public var created: Date?
    public var expires: Date?
    /// How many devices it is for, nil when it doesn't name any.
    public var devices: Int?
    public var allDevices: Bool
    /// What the app may do, with the value in words.
    public var entitlements: [Certificate.Field]
    public var certificates: [Certificate]

    public init?(_ data: Data) {
        guard let content = Self.content(of: [UInt8](data)),
              let list = (try? PropertyListSerialization.propertyList(from: Data(content), format: nil)) as? [String: Any],
              let name = list["Name"] as? String else { return nil }
        self.name = name
        let ids = list["ApplicationIdentifierPrefix"] as? [String]
        let entitled = list["Entitlements"] as? [String: Any] ?? [:]
        appID = (entitled["com.apple.application-identifier"] ?? entitled["application-identifier"]) as? String
        team = (list["TeamName"] as? String).map { team in ((list["TeamIdentifier"] as? [String]) ?? ids)?.first.map { "\(team) (\($0))" } ?? team }
        platforms = list["Platform"] as? [String] ?? []
        uuid = list["UUID"] as? String
        created = list["CreationDate"] as? Date
        expires = list["ExpirationDate"] as? Date
        devices = (list["ProvisionedDevices"] as? [String])?.count
        allDevices = list["ProvisionsAllDevices"] as? Bool ?? false
        entitlements = entitled.keys.sorted().map { Certificate.Field(name: $0, value: Self.words(entitled[$0])) }
        certificates = (list["DeveloperCertificates"] as? [Data] ?? []).compactMap(Certificate.init)
    }

    /// The property list in the signed message (CMS).
    private static func content(of bytes: [UInt8]) -> [UInt8]? {
        guard let message = DERValue.all(in: bytes[...], limit: 1).first?.children, message.first?.identifier == "1.2.840.113549.1.7.2",
              let signed = message.dropFirst().first?.children.first?.children,
              let content = signed.first(where: { $0.children.first?.identifier == "1.2.840.113549.1.7.1" })?.children.dropFirst().first?.children.first else { return nil }
        // (It may be in pieces.)
        return content.tag == 0x04 ? Array(content.bytes) : content.children.flatMap { Array($0.bytes) }
    }

    private static func words(_ value: Any?) -> String {
        switch value {
        case let text as String: text
        case let list as [Any]: list.map { words($0) }.joined(separator: ", ")
        case let flag as Bool: flag ? "Yes" : "No"
        case let value?: "\(value)"
        case nil: ""
        }
    }
}
