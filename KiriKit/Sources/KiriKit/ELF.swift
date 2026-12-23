import Foundation

/// Reads ELF, the format of programs and libraries for Linux and Android.
enum ELF {
    private struct Section {
        var name: Int
        var type: Int
        var flags: Int
        var address: UInt64
        var offset: Int
        var size: Int
        var link: Int
    }

    /// The header, whose fields are elsewhere in a 32-bit file.
    private struct Header {
        let is64: Bool
        let big: Bool
        let type: Int
        let machine: Int
        /// Where the lists of segments and of sections are.
        let segments: (offset: Int, size: Int, count: Int)
        let sections: (offset: Int, size: Int, count: Int)

        init(_ slice: BinarySlice) throws {
            let head = try slice.bytes(0, 52)
            is64 = head[4] == 2
            big = head[5] == 2
            let f = Fields(is64 ? try slice.bytes(0, 64) : head, bigEndian: big)
            type = f.u16(16)
            machine = f.u16(18)
            segments = is64 ? (f.size(32), f.u16(54), f.u16(56)) : (f.u32(28), f.u16(42), f.u16(44))
            sections = is64 ? (f.size(40), f.u16(58), f.u16(60)) : (f.u32(32), f.u16(46), f.u16(48))
        }
    }

    static func read(_ slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        let header = try Header(slice)
        let sections = sections(of: slice, header)
        let segments = segments(of: slice, header)
        let isObject = header.type == 1
        var image = ProgramImage(architecture: architecture(header.machine, is64: header.is64, big: header.big), type: type(of: slice, header, segments))
        dynamic(slice, header, segments, &image)
        if let system = system(of: slice, segments) { image.details.append(system) }

        // The symbols other programs see have a list of their own, which stays
        // when the list of all of them is taken out.
        var known: Set<ProgramSymbol> = [], all: [ProgramSymbol] = []
        for wanted in [11, 2] {
            guard let table = sections.first(where: { $0.type == wanted }) else { continue }
            let names = sections.indices.contains(table.link) ? slice.names(sections[table.link].offset, sections[table.link].size) : Fields([])
            let size = header.is64 ? 24 : 16
            let (list, count, isCut) = slice.records(table.offset, count: table.size / size, size: size, bigEndian: header.big)
            if isCut { image.isCut = true }
            all.reserveCapacity(all.count + count)
            for i in 0..<count {
                if i & 0xFFFF == 0, isCancelled() { throw CancellationError() }
                let at = i * size
                let info = list.u8(at + (header.is64 ? 4 : 12)), other = list.u8(at + (header.is64 ? 5 : 13))
                let index = list.u16(at + (header.is64 ? 6 : 14))
                let type = info & 0x0F, binding = info >> 4
                // (Not the names of sections and source files.)
                guard type != 3, type != 4 else { continue }
                var name = names.name(list.u32(at))
                guard !name.isEmpty, !isMarker(name, header.machine) else { continue }
                var value = header.is64 ? list.u64(at + 8) : UInt64(list.u32(at + 4))
                var symbol = ProgramSymbol(name: name, kind: .unknown, scope: .imported)
                if index == 0 {
                    symbol.kind = type == 2 || type == 10 ? .function : type == 1 || type == 6 ? .data : .unknown
                    // ("memcpy@GLIBC_2.17" in the full list, "memcpy" in the other.)
                    if wanted == 2, let version = name.firstIndex(of: "@") { name = String(name[..<version]); symbol.name = name }
                } else {
                    let section = sections.indices.contains(index) ? sections[index] : nil
                    let isCode = section.map { $0.flags & 0x4 != 0 } ?? false
                    symbol.kind = type == 2 || type == 10 || type == 0 && isCode ? .function : .data
                    // (On 32-bit ARM the lowest bit tells the kind of code.)
                    if header.machine == 40, symbol.kind == .function { value &= ~1 }
                    let isVisible = binding != 0 && other & 3 != 1 && other & 3 != 2
                    symbol.scope = isVisible && (wanted == 11 || isObject) ? .exported : .internal
                    symbol.address = value
                    if let section, section.type != 8, type != 6 || isObject {
                        // (In an object file a place is from the start of its section.)
                        let place = ProgramSection(address: isObject ? 0 : section.address, size: UInt64(section.size), offset: section.offset, isCode: isCode)
                        symbol.fileOffset = place.offset(of: value).map { $0 + slice.range.lowerBound }
                    }
                }
                if wanted == 11 {
                    known.insert(symbol)
                } else {
                    var visible = symbol
                    visible.scope = symbol.scope == .imported ? .imported : .exported
                    if known.contains(visible) { continue }
                }
                guard all.count < ProgramFile.symbolLimit else { image.isCut = true; break }
                all.append(symbol)
            }
        }
        image.symbols = all
        if !isObject, !sections.contains(where: { $0.type == 2 }) { image.missing = .stripped }
        return image
    }

    /// Marks that a compiler leaves between code and data ("$x", "$d.12").
    private static func isMarker(_ name: String, _ machine: Int) -> Bool {
        guard [40, 183, 243].contains(machine), name.utf8.first == 0x24 else { return false }
        let second = name.utf8.dropFirst().first
        return [0x61, 0x64, 0x74, 0x78].contains(second) && (name.utf8.count == 2 || name.utf8.dropFirst(2).first == 0x2E || machine == 243)
    }

    static func architecture(_ machine: Int, is64: Bool, big: Bool) -> String {
        switch machine {
        case 3: "x86"
        case 62: is64 ? "x86_64" : "x32"
        case 40: "arm"
        case 183: "arm64"
        case 243: is64 ? "riscv64" : "riscv32"
        case 8: (is64 ? "mips64" : "mips") + (big ? "" : "el")
        case 20: "ppc"
        case 21: big ? "ppc64" : "ppc64le"
        case 22: "s390x"
        case 258: "loongarch64"
        case 247: "bpf"
        case 2, 43: "sparc"
        default: "processor \(machine)"
        }
    }

    private static func type(of slice: BinarySlice, _ header: Header, _ segments: [Segment]) -> String {
        switch header.type {
        case 1: "Object file"
        case 2: "Program"
        // (A program that can be loaded anywhere says it is a library, but
        // names what loads it.)
        case 3: segments.contains { $0.type == 3 } ? "Program" : "Library"
        case 4: "Core dump"
        default: "Program"
        }
    }

    private static func sections(of slice: BinarySlice, _ header: Header) -> [Section] {
        let (offset, size, count) = header.sections
        guard size >= (header.is64 ? 64 : 40), offset > 0 else { return [] }
        func read(_ count: Int) -> [Section] {
            let (f, there, _) = slice.records(offset, count: count, size: size, bigEndian: header.big)
            return (0..<there).map { i in
                let at = i * size
                return header.is64
                    ? Section(name: f.u32(at), type: f.u32(at + 4), flags: f.size(at + 8), address: f.u64(at + 16), offset: f.size(at + 24),
                              size: f.size(at + 32), link: f.u32(at + 40))
                    : Section(name: f.u32(at), type: f.u32(at + 4), flags: f.u32(at + 8), address: UInt64(f.u32(at + 12)), offset: f.u32(at + 16),
                              size: f.u32(at + 20), link: f.u32(at + 24))
            }
        }
        // (With too many for the header, the first one says how many.)
        return read(count > 0 ? count : min(read(1).first?.size ?? 0, 1 << 20))
    }

    private struct Segment {
        var type: Int
        var offset: Int
        var address: UInt64
        var size: Int
    }

    private static func segments(of slice: BinarySlice, _ header: Header) -> [Segment] {
        let (offset, size, count) = header.segments
        guard size >= (header.is64 ? 56 : 32) else { return [] }
        let (f, there, _) = slice.records(offset, count: count, size: size, bigEndian: header.big)
        return (0..<there).map { i in
            let at = i * size
            return header.is64
                ? Segment(type: f.u32(at), offset: f.size(at + 8), address: f.u64(at + 16), size: f.size(at + 32))
                : Segment(type: f.u32(at), offset: f.u32(at + 4), address: UInt64(f.u32(at + 8)), size: f.u32(at + 16))
        }
    }

    /// The libraries it needs, from the list the loader reads.
    private static func dynamic(_ slice: BinarySlice, _ header: Header, _ segments: [Segment], _ image: inout ProgramImage) {
        guard let list = segments.first(where: { $0.type == 2 }) else { return }
        let size = header.is64 ? 16 : 8
        let (f, count, _) = slice.records(list.offset, count: list.size / size, size: size, bigEndian: header.big)
        var needed: [Int] = [], names: UInt64?, length = 0
        for i in 0..<count {
            let at = i * size
            let tag = header.is64 ? f.size(at) : f.u32(at), value = header.is64 ? f.u64(at + 8) : UInt64(f.u32(at + 4))
            switch tag {
            case 1: needed.append(Int(clamping: value))
            case 5: names = value
            case 10: length = Int(clamping: value)
            default: break
            }
            if tag == 0 { break }
        }
        guard let names, let segment = segments.first(where: { $0.type == 1 && names >= $0.address && names - $0.address < UInt64($0.size) }) else { return }
        let table = slice.names(Int(clamping: UInt64(segment.offset) + (names - segment.address)), length)
        image.libraries = needed.map { table.name($0) }.filter { !$0.isEmpty }
    }

    /// "Android", from the note its tools leave.
    private static func system(of slice: BinarySlice, _ segments: [Segment]) -> String? {
        for note in segments where note.type == 4 {
            let bytes = slice.names(note.offset, min(note.size, 4096)).bytes
            // (The note's name, after three numbers of four bytes.)
            if bytes.count >= 20, String(decoding: bytes[12..<19], as: UTF8.self) == "Android" { return "Android" }
        }
        return nil
    }
}
