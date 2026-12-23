import Foundation

/// Reads Mach-O, the format of programs and libraries for macOS and iOS.
enum MachO {
    // MARK: Universal files

    /// The programs in a universal file, or nil for a file for one processor.
    static func parts(of file: BinarySlice) throws -> [(architecture: String, slice: BinarySlice)]? {
        let head = file.head(8)
        guard ProgramHead.isUniversal(head) else { return nil }
        let is64 = head[3] == 0xBF
        let count = Int(head[7]), size = is64 ? 32 : 20
        let table = Fields(try file.bytes(8, count * size), bigEndian: true)
        return try (0..<count).map { i in
            let at = i * size
            let offset = is64 ? table.size(at + 8) : table.u32(at + 8)
            let length = is64 ? table.size(at + 16) : table.u32(at + 12)
            guard let slice = file.part(offset, length) else { throw ProgramError.damaged }
            return (architecture(table.u32(at), table.u32(at + 4)), slice)
        }
    }

    static func architecture(_ type: Int, _ subtype: Int) -> String {
        let subtype = subtype & 0xFF_FFFF
        return switch type {
        case 0x0100_000C: subtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000C: "arm64_32"
        case 0x0100_0007: subtype == 8 ? "x86_64h" : "x86_64"
        case 7: "i386"
        case 12: [6: "armv6", 9: "armv7", 11: "armv7s", 12: "armv7k"][subtype] ?? "arm"
        case 18: "ppc"
        case 0x0100_0012: "ppc64"
        default: "processor \(type)"
        }
    }

    // MARK: One program

    /// The load commands, as far as symbols need them.
    private struct Commands {
        var sections: [ProgramSection] = []
        /// Of each section, in the order symbols count them: whether it
        /// holds the calls to imported functions, and which.
        var stubs: [(first: Int, count: Int)] = []
        var base: UInt64 = 0
        var libraries: [String] = []
        var details: [String] = []
        var symbols: (offset: Int, count: Int, names: Int, namesSize: Int)?
        var indirect: (offset: Int, count: Int)?
        var exports: (offset: Int, size: Int)?
    }

    static func read(_ slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        let magic = slice.head(4)
        let big = magic.first == 0xFE
        let is64 = magic.contains(0xCF)
        let header = Fields(try slice.bytes(0, is64 ? 32 : 28), bigEndian: big)
        let fileType = header.u32(12)
        var image = ProgramImage(architecture: architecture(header.u32(4), header.u32(8)), type: type(fileType))
        let commands = try commands(of: slice, header: header, is64: is64)
        image.libraries = commands.libraries
        image.details = commands.details

        let functions = stubNames(slice, commands, big: big)
        var hasInternal = false
        var known: Set<String> = []
        if let table = commands.symbols {
            let names = slice.names(table.names, table.namesSize)
            let size = is64 ? 16 : 12
            let (list, count, isCut) = slice.records(table.offset, count: table.count, size: size, bigEndian: big)
            image.isCut = isCut
            image.symbols.reserveCapacity(count)
            for i in 0..<count {
                if i & 0xFFFF == 0, isCancelled() { throw CancellationError() }
                let at = i * size, flags = list.u8(at + 4)
                // (What a debugger needs isn't a symbol of the program.)
                guard flags & 0xE0 == 0 else { continue }
                let name = names.name(list.u32(at))
                guard !name.isEmpty else { continue }
                let value = is64 ? list.u64(at + 8) : UInt64(list.u32(at + 8))
                let isExternal = flags & 0x01 != 0
                if flags & 0x0E == 0 {
                    // Not defined here: a library has it (or, with a value,
                    // the linker makes room for it).
                    guard isExternal else { continue }
                    let ordinal = list.u16(at + 6) >> 8
                    let library = commands.libraries.indices.contains(ordinal - 1) && fileType != 1 ? commands.libraries[ordinal - 1] : nil
                    image.symbols.append(ProgramSymbol(name: name, kind: functions.contains(i) ? .function : .unknown,
                                                       scope: value == 0 ? .imported : .exported, library: library))
                    continue
                }
                // (Private to the libraries that were linked into it.)
                let isExported = isExternal && flags & 0x10 == 0
                if !isExported, name != "radr://5614542" { hasInternal = true }
                let number = list.u8(at + 5)
                let section = flags & 0x0E == 0x0E && commands.sections.indices.contains(number - 1) ? commands.sections[number - 1] : nil
                image.symbols.append(ProgramSymbol(name: name, kind: section?.isCode == true ? .function : .data,
                                                   scope: isExported ? .exported : .internal, address: value,
                                                   fileOffset: section?.offset(of: value).map { $0 + slice.range.lowerBound }))
                if isExported { known.insert(name) }
            }
        }
        // What it offers is also listed by itself, and may be only there.
        if let exports = commands.exports, exports.size > 0 {
            let sections = ProgramSections(commands.sections)
            for (name, address) in try exportedNames(slice.names(exports.offset, exports.size), isCancelled: isCancelled) where !known.contains(name) {
                guard image.symbols.count < ProgramFile.symbolLimit else { image.isCut = true; break }
                let place = address.map { $0 &+ commands.base }
                let section = place.flatMap(sections.section(at:))
                image.symbols.append(ProgramSymbol(name: name, kind: place == nil ? .unknown : section?.isCode == true ? .function : .data,
                                                   scope: .exported, address: place,
                                                   fileOffset: place.flatMap { section?.offset(of: $0) }.map { $0 + slice.range.lowerBound }))
            }
        }
        if !hasInternal, !image.isCut, [2, 6, 8, 11].contains(fileType) { image.missing = .stripped }
        return image
    }

    private static func type(_ fileType: Int) -> String {
        switch fileType {
        case 1: "Object file"
        case 2: "Program"
        case 4: "Core dump"
        case 6, 9: "Library"
        case 7: "Dynamic linker"
        case 8: "Plug-in"
        case 10: "Debug symbols"
        case 11: "Kernel extension"
        case 12: "Kernel collection"
        default: "Program"
        }
    }

    private static func commands(of slice: BinarySlice, header: Fields, is64: Bool) throws -> Commands {
        var result = Commands()
        let start = is64 ? 32 : 28
        let fields = Fields(try slice.bytes(start, header.u32(20)), bigEndian: header.bigEndian)
        var at = 0
        for _ in 0..<header.u32(16) {
            let command = fields.u32(at), size = fields.u32(at + 4)
            guard size >= 8, size <= fields.bytes.count - at else { break }
            switch command & 0x7FFF_FFFF {
            case 0x19, 0x01: segment(fields, at, size, is64: command == 0x19, &result)
            case 0x0C, 0x18, 0x1F, 0x20, 0x23: // needed, weakly, re-exported, lazily, upward
                result.libraries.append(fields.name(at + fields.u32(at + 8), limit: max(0, size - fields.u32(at + 8))))
            case 0x02: result.symbols = (fields.u32(at + 8), fields.u32(at + 12), fields.u32(at + 16), fields.u32(at + 20))
            case 0x0B: result.indirect = (fields.u32(at + 56), fields.u32(at + 60))
            case 0x22: result.exports = (fields.u32(at + 40), fields.u32(at + 44))
            case 0x33: result.exports = (fields.u32(at + 8), fields.u32(at + 12))
            case 0x32: result.details.append(system(fields.u32(at + 8), version: fields.u32(at + 12)))
            case 0x24: result.details.append(system(1, version: fields.u32(at + 8)))
            case 0x25: result.details.append(system(2, version: fields.u32(at + 8)))
            case 0x21, 0x2C: if fields.u32(at + 16) != 0 { result.details.append("encrypted") }
            default: break
            }
            at += size
        }
        return result
    }

    /// "macOS 26.0 or later".
    private static func system(_ platform: Int, version: Int) -> String {
        let name = [1: "macOS", 2: "iOS", 3: "tvOS", 4: "watchOS", 5: "bridgeOS", 6: "Mac Catalyst", 7: "iOS Simulator", 8: "tvOS Simulator",
                    9: "watchOS Simulator", 10: "DriverKit", 11: "visionOS", 12: "visionOS Simulator"][platform] ?? "platform \(platform)"
        return "\(name) \(version >> 16).\(version >> 8 & 0xFF) or later"
    }

    private static func segment(_ fields: Fields, _ at: Int, _ size: Int, is64: Bool, _ result: inout Commands) {
        if fields.name(at + 8, limit: 16) == "__TEXT" { result.base = is64 ? fields.u64(at + 24) : UInt64(fields.u32(at + 24)) }
        let count = fields.u32(at + (is64 ? 64 : 48)), first = at + (is64 ? 72 : 56), length = is64 ? 80 : 68
        for i in 0..<min(count, (size - (first - at)) / length) {
            let s = first + i * length
            let address = is64 ? fields.u64(s + 32) : UInt64(fields.u32(s + 32))
            let bytes = is64 ? fields.u64(s + 40) : UInt64(fields.u32(s + 36))
            let offset = fields.u32(s + (is64 ? 48 : 40)), flags = fields.u32(s + (is64 ? 64 : 56))
            let kind = flags & 0xFF
            let isZeros = kind == 0x01 || kind == 0x0C || kind == 0x12 || offset == 0
            result.sections.append(ProgramSection(address: address, size: bytes, offset: isZeros ? nil : offset, isCode: flags & 0x8000_0400 != 0))
            let stub = fields.u32(s + (is64 ? 72 : 64))
            if kind == 0x08, stub > 0 { result.stubs.append((fields.u32(s + (is64 ? 68 : 60)), Int(clamping: bytes / UInt64(stub)))) }
        }
    }

    /// The numbers of the imported symbols that the program calls: they
    /// are functions.
    private static func stubNames(_ slice: BinarySlice, _ commands: Commands, big: Bool) -> Set<Int> {
        guard let indirect = commands.indirect else { return [] }
        let (table, count, _) = slice.records(indirect.offset, count: indirect.count, size: 4, bigEndian: big)
        var result: Set<Int> = []
        for stub in commands.stubs where stub.first < count {
            for i in stub.first..<stub.first + min(stub.count, count - stub.first) { result.insert(table.u32(i * 4)) }
        }
        return result
    }

    /// Reads the list of what a program offers, a tree of the beginnings
    /// of its names. The address is from the start of the program; nil for
    /// one that another library has.
    static func exportedNames(_ trie: Fields, isCancelled: () -> Bool) throws -> [(name: String, address: UInt64?)] {
        var result: [(String, UInt64?)] = []
        var waiting: [(node: Int, name: [UInt8])] = [(0, [])]
        var seen: Set<Int> = [0]
        // (A damaged tree must not grow names without end.)
        var room = 512 << 20

        func number(_ at: inout Int) -> UInt64 {
            var value: UInt64 = 0, shift: UInt64 = 0
            while at < trie.bytes.count {
                let byte = trie.bytes[at]
                at += 1
                if shift < 64 { value |= UInt64(byte & 0x7F) << shift }
                shift += 7
                if byte & 0x80 == 0 { break }
            }
            return value
        }

        while let (node, name) = waiting.popLast(), node < trie.bytes.count, result.count < ProgramFile.symbolLimit, room > 0 {
            if result.count & 0xFFFF == 0, isCancelled() { throw CancellationError() }
            var at = node
            let size = Int(clamping: number(&at))
            guard size <= trie.bytes.count - at else { continue }
            var children = at + size
            if size > 0, !name.isEmpty {
                let flags = number(&at)
                // (Of one that another library has, its number comes next.)
                result.append((String(decoding: name, as: UTF8.self), flags & 0x08 != 0 ? nil : number(&at)))
            }
            let count = trie.u8(children)
            children += 1
            for _ in 0..<count {
                var end = children
                while end < trie.bytes.count, trie.bytes[end] != 0 { end += 1 }
                guard end < trie.bytes.count else { break }
                let edge = trie.bytes[children..<end]
                children = end + 1
                let next = Int(clamping: number(&children))
                room -= name.count + edge.count
                if name.count + edge.count < 1 << 16, seen.insert(next).inserted { waiting.append((next, name + edge)) }
            }
        }
        return result
    }
}
