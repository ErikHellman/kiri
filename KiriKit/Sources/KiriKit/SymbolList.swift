import Foundation

/// The symbols of a program as the viewer lists them: with names a person
/// can read, filtered and sorted. Fast enough for a million of them.
public struct SymbolList: Sendable {
    public enum Column: Int, CaseIterable, Sendable { case name, kind, scope, address }

    /// Which ones show.
    public struct Filter: Equatable, Sendable {
        public var text = ""
        /// Nil shows all.
        public var scope: ProgramSymbol.Scope?

        public init(text: String = "", scope: ProgramSymbol.Scope? = nil) {
            self.text = text
            self.scope = scope
        }
    }

    public struct Sort: Equatable, Sendable {
        public var column: Column
        public var ascending: Bool

        public init(column: Column = .name, ascending: Bool = true) {
            self.column = column
            self.ascending = ascending
        }
    }

    public let symbols: [ProgramSymbol]
    /// The name shown of each.
    public let names: [String]
    /// How many there are of each scope.
    public let exported, imported, `internal`: Int
    /// All of them, by name.
    private let byName: [Int32]
    private let byAddress: [Int32]

    /// - Parameter names: the names to show, one for each symbol.
    public init(symbols: [ProgramSymbol], names: [String]) {
        precondition(symbols.count == names.count)
        self.symbols = symbols
        self.names = names
        exported = symbols.count { $0.scope == .exported }
        imported = symbols.count { $0.scope == .imported }
        self.internal = symbols.count - exported - imported
        let all = symbols.indices.map(Int32.init)
        let keys = names.map { $0.lowercased() }
        let byName = all.sorted {
            let a = keys[Int($0)], b = keys[Int($1)]
            return a == b ? $0 < $1 : a < b
        }
        self.byName = byName
        // (Of the same address, and of none, in the order of their names.)
        var rank = [Int32](repeating: 0, count: all.count)
        for (place, i) in byName.enumerated() { rank[Int(i)] = Int32(place) }
        byAddress = all.sorted {
            let a = symbols[Int($0)].address ?? .max, b = symbols[Int($1)].address ?? .max
            return a == b ? rank[Int($0)] < rank[Int($1)] : a < b
        }
    }

    /// The symbols that pass `filter`, by their numbers, in order.
    public func rows(_ filter: Filter, _ sort: Sort) -> [Int32] {
        let text = Array(filter.text.trimmingCharacters(in: .whitespaces).lowercased().utf8)
        func passes(_ i: Int32) -> Bool {
            let symbol = symbols[Int(i)]
            if let scope = filter.scope, symbol.scope != scope { return false }
            guard !text.isEmpty else { return true }
            return Self.contains(names[Int(i)], text) || Self.contains(symbol.name, text)
        }
        var rows = (sort.column == .address ? byAddress : byName).filter(passes)
        switch sort.column {
        case .name, .address: break
        case .kind: rows = grouped(rows) { [.function: 0, .data: 1, .unknown: 2][$0.kind] ?? 2 }
        case .scope: rows = grouped(rows) { [.exported: 0, .imported: 1, .internal: 2][$0.scope] ?? 2 }
        }
        return sort.ascending ? rows : rows.reversed()
    }

    /// `rows` with those of a lower group first, in their order in each.
    private func grouped(_ rows: [Int32], _ group: (ProgramSymbol) -> Int) -> [Int32] {
        var groups: [[Int32]] = [[], [], []]
        for row in rows { groups[group(symbols[Int(row)])].append(row) }
        return groups.flatMap { $0 }
    }

    /// `text`, in lower case, is in `name`, whatever the case of its ASCII letters.
    static func contains(_ name: String, _ text: [UInt8]) -> Bool {
        var name = name
        return name.withUTF8 { bytes in
            guard let first = text.first, bytes.count >= text.count else { return false }
            func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
            for start in 0...(bytes.count - text.count) where lower(bytes[start]) == first {
                var k = 1
                while k < text.count, lower(bytes[start + k]) == text[k] { k += 1 }
                if k == text.count { return true }
            }
            return false
        }
    }
}

/// What can be told of a symbol's name without the tools of its language.
public enum SymbolName {
    /// The name as it is in the source, where C puts a `_` before it.
    public static func plain(_ name: String, format: MediaKind.ProgramFormat, architecture: String) -> String {
        let hasUnderscore = format == .machO || (format == .pe || format == .coff) && architecture == "x86"
        return hasUnderscore && name.utf8.first == 0x5F ? String(name.dropFirst()) : name
    }

    /// A name of Rust, once C++'s rules have been undone: without the
    /// number at its end, and with its signs.
    public static func rust(_ name: String) -> String {
        guard let hash = name.range(of: "::h", options: .backwards), name.distance(from: hash.upperBound, to: name.endIndex) == 16,
              name[hash.upperBound...].allSatisfy(\.isHexDigit) else { return name }
        var result = String(name[..<hash.lowerBound])
        guard result.contains("$") || result.contains("..") else { return result }
        for (code, sign) in [("_$", "$"), ("$LT$", "<"), ("$GT$", ">"), ("$RF$", "&"), ("$BP$", "*"), ("$C$", ","), ("$LP$", "("), ("$RP$", ")"),
                             ("$u20$", " "), ("$u27$", "'"), ("$u5b$", "["), ("$u5d$", "]"), ("$u7b$", "{"), ("$u7d$", "}"), ("$u7e$", "~"), ("..", "::")] {
            result = result.replacingOccurrences(of: code, with: sign)
        }
        return result
    }
}
