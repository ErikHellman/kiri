import Foundation

/// Reads PE and COFF, the formats of programs, libraries and object files
/// for Windows.
enum PE {
    static func architecture(_ machine: Int) -> String? {
        // (Code of .NET made for another system has that system's number in it.)
        for system in [0, 0x7B79, 0x4644, 0xADC4, 0x1993] { if let name = name(machine ^ system) { return name } }
        return nil
    }

    private static func name(_ machine: Int) -> String? {
        switch machine {
        case 0x8664: "x86_64"
        case 0x14C: "x86"
        case 0xAA64: "arm64"
        case 0xA641: "arm64ec"
        case 0x1C0, 0x1C2, 0x1C4: "arm"
        case 0x5064: "riscv64"
        case 0x200: "ia64"
        default: nil
        }
    }

    /// Everything a table is found with.
    private struct Layout {
        let slice: BinarySlice
        let sections: [ProgramSection]
        let is64: Bool
        let base: UInt64

        /// A place in memory, from the start of the program, in the file.
        func offset(_ address: Int) -> Int? {
            guard address > 0 else { return nil }
            for section in sections { if let found = section.offset(of: UInt64(address)) { return found } }
            return nil
        }

        /// The bytes at a place in memory: as many of `count` as there are.
        func fields(_ address: Int, _ count: Int) -> Fields {
            guard let at = offset(address) else { return Fields([]) }
            return slice.names(at, count)
        }

        func name(_ address: Int) -> String { fields(address, 4096).name(0) }

        func isCode(_ address: Int) -> Bool {
            sections.contains { $0.isCode && UInt64(address) >= $0.address && UInt64(address) - $0.address < $0.size }
        }
    }

    static func read(_ slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        let start = Fields(try slice.bytes(0, 64)).u32(60)
        let coff = Fields(try slice.bytes(start, 24))
        guard coff.name(0, limit: 4) == "PE", let architecture = architecture(coff.u16(4)) else { throw ProgramError.notAProgram }
        let optional = Fields(try slice.bytes(start + 24, coff.u16(20)))
        let is64 = optional.u16(0) == 0x20B
        let isLibrary = coff.u16(22) & 0x2000 != 0
        var image = ProgramImage(architecture: architecture, type: isLibrary ? "Library" : "Program")
        let sections = sections(of: slice, at: start + 24 + coff.u16(20), count: coff.u16(6), isObject: false)
        let layout = Layout(slice: slice, sections: sections, is64: is64, base: is64 ? optional.u64(24) : UInt64(optional.u32(28)))
        let directories = is64 ? 112 : 96, count = optional.u32(directories - 4)
        func directory(_ i: Int) -> (address: Int, size: Int) {
            i < count ? (optional.u32(directories + i * 8), optional.u32(directories + i * 8 + 4)) : (0, 0)
        }

        switch optional.u16(68) {
        case 1: image.details.append("driver")
        case 3: image.details.append("runs in a console")
        case 10, 11, 12, 13: image.details.append("EFI")
        default: break
        }
        if directory(14).address != 0 {
            image.details.append(".NET")
            // (Its code is for any processor, unless it says otherwise.)
            if coff.u16(4) == 0x14C, layout.fields(directory(14).address, 20).u32(16) & 3 == 1 { image.architecture = "any processor" }
        }

        exports(layout, directory(0), &image)
        if isCancelled() { throw CancellationError() }
        imports(layout, directory(1), isDelayed: false, &image)
        imports(layout, directory(13), isDelayed: true, &image)
        // (Tools other than Microsoft's put the symbols in the program itself.)
        let exported = Set(image.symbols.filter { $0.scope == .exported }.compactMap(\.address))
        let own = try symbols(of: slice, coff: coff, at: 4, sections: sections, isObject: false, base: layout.base, isCancelled: isCancelled)
        image.isCut = image.isCut || own.isCut
        image.symbols += own.symbols.filter { $0.address.map { !exported.contains($0) } ?? false }
        if own.symbols.isEmpty { image.missing = .inPDB }
        return image
    }

    private static func sections(of slice: BinarySlice, at offset: Int, count: Int, isObject: Bool) -> [ProgramSection] {
        let (f, there, _) = slice.records(offset, count: count, size: 40)
        return (0..<there).map { i in
            let at = i * 40
            let raw = f.u32(at + 16), start = f.u32(at + 20), flags = f.u32(at + 36)
            return ProgramSection(address: isObject ? 0 : UInt64(f.u32(at + 12)), size: UInt64(isObject ? raw : max(raw, f.u32(at + 8))),
                                  offset: raw == 0 || start == 0 || flags & 0x80 != 0 ? nil : start, isCode: flags & 0x2000_0020 != 0)
        }
    }

    /// What the program offers: by name, by number, or passed on from
    /// another library.
    private static func exports(_ layout: Layout, _ directory: (address: Int, size: Int), _ image: inout ProgramImage) {
        let table = layout.fields(directory.address, 40)
        guard !table.bytes.isEmpty else { return }
        let first = table.u32(16), count = min(table.u32(20), 65536), named = min(table.u32(24), 65536)
        let addresses = layout.fields(table.u32(28), count * 4)
        let names = layout.fields(table.u32(32), named * 4), numbers = layout.fields(table.u32(36), named * 2)
        var byNumber: [Int: String] = [:]
        for i in 0..<min(named, names.bytes.count / 4) {
            byNumber[numbers.u16(i * 2)] = layout.name(names.u32(i * 4))
        }
        for i in 0..<min(count, addresses.bytes.count / 4) {
            let address = addresses.u32(i * 4)
            guard address != 0 else { continue }
            var symbol = ProgramSymbol(name: byNumber[i].flatMap { $0.isEmpty ? nil : $0 } ?? "#\(first + i)", kind: .unknown, scope: .exported)
            if address >= directory.address, address < directory.address + directory.size {
                symbol.library = layout.name(address)
            } else {
                symbol.kind = layout.isCode(address) ? .function : .data
                symbol.address = layout.base &+ UInt64(address)
                symbol.fileOffset = layout.offset(address).flatMap { $0 < layout.slice.count ? $0 + layout.slice.range.lowerBound : nil }
            }
            image.symbols.append(symbol)
        }
    }

    /// What the program uses, library by library.
    private static func imports(_ layout: Layout, _ directory: (address: Int, size: Int), isDelayed: Bool, _ image: inout ProgramImage) {
        let size = isDelayed ? 32 : 20
        // (The list ends with an entry of zeros, whatever its size says.)
        let table = layout.fields(directory.address, 4096 * size)
        var room = ProgramFile.symbolLimit
        for i in 0..<table.bytes.count / size {
            let at = i * size
            let library = layout.name(table.u32(at + (isDelayed ? 4 : 12)))
            guard !library.isEmpty else { break }
            if !image.libraries.contains(library) { image.libraries.append(library) }
            let names = isDelayed ? table.u32(at + 16) : table.u32(at) != 0 ? table.u32(at) : table.u32(at + 16)
            let width = layout.is64 ? 8 : 4
            let list = layout.fields(names, 65536 * width)
            for k in 0..<list.bytes.count / width {
                let value = layout.is64 ? list.u64(k * 8) : UInt64(list.u32(k * 4))
                guard value != 0, room > 0 else { break }
                room -= 1
                let isNumber = value >> UInt64(width * 8 - 1) == 1
                let name = isNumber ? "#\(value & 0xFFFF)" : layout.name(Int(value & 0x7FFF_FFFF) + 2)
                guard !name.isEmpty else { continue }
                image.symbols.append(ProgramSymbol(name: name, kind: .unknown, scope: .imported, library: library))
            }
        }
    }

    // MARK: COFF

    /// An object file: a COFF header, without a program around it.
    static func readObject(_ slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        let head = try slice.bytes(0, 20), coff = Fields(head)
        // An entry of an import library: a name, and the library that has it.
        if coff.u16(0) == 0, coff.u16(2) == 0xFFFF {
            guard let architecture = architecture(coff.u16(6)) else { throw ProgramError.notAProgram }
            var image = ProgramImage(architecture: architecture, type: "Import library")
            let names = slice.names(20, coff.u32(12)), name = names.name(0)
            if !name.isEmpty {
                let library = names.name(name.utf8.count + 1)
                image.libraries = library.isEmpty ? [] : [library]
                image.symbols = [ProgramSymbol(name: name, kind: coff.u16(18) & 3 == 0 ? .function : .data, scope: .exported, library: library)]
            }
            return image
        }
        guard let architecture = architecture(coff.u16(0)) else { throw ProgramError.notAProgram }
        var image = ProgramImage(architecture: architecture, type: "Object file")
        let sections = sections(of: slice, at: 20 + coff.u16(16), count: coff.u16(2), isObject: true)
        (image.symbols, image.isCut) = try symbols(of: slice, coff: coff, at: 0, sections: sections, isObject: true, base: 0, isCancelled: isCancelled)
        return image
    }

    private static func symbols(of slice: BinarySlice, coff: Fields, at header: Int, sections: [ProgramSection], isObject: Bool, base: UInt64,
                                isCancelled: () -> Bool) throws -> (symbols: [ProgramSymbol], isCut: Bool) {
        let offset = coff.u32(header + 8), total = coff.u32(header + 12)
        guard offset > 0, total > 0 else { return ([], false) }
        let (list, count, isCut) = slice.records(offset, count: total, size: 18)
        let end = offset + total * 18
        let names = slice.names(end, Fields((try? slice.bytes(end, 4)) ?? []).u32(0))
        var result: [ProgramSymbol] = []
        var i = 0
        while i < count {
            if i & 0xFFF == 0, isCancelled() { throw CancellationError() }
            let at = i * 18
            i += 1 + list.u8(at + 17)
            let value = list.u32(at + 8), number = list.u16(at + 12), type = list.u16(at + 14), storage = list.u8(at + 16)
            // (External, static, and a weak external; not files, sections
            // and what a debugger needs.)
            guard storage == 2 || storage == 3 || storage == 105, number < 0xFFFE else { continue }
            if storage == 3, value == 0, list.u8(at + 17) > 0 { continue }
            let name = list.u32(at) == 0 ? names.name(list.u32(at + 4)) : list.name(at, limit: 8)
            guard !name.isEmpty else { continue }
            guard number > 0, sections.indices.contains(number - 1) else {
                if isObject { result.append(ProgramSymbol(name: name, kind: type & 0x20 != 0 ? .function : .unknown, scope: .imported)) }
                continue
            }
            let section = sections[number - 1], place = section.address + UInt64(value)
            result.append(ProgramSymbol(name: name, kind: type & 0x20 != 0 || section.isCode ? .function : .data,
                                        scope: storage != 3 && isObject ? .exported : .internal, address: base &+ place,
                                        fileOffset: section.offset(of: place).map { $0 + slice.range.lowerBound }))
        }
        return (result, isCut)
    }
}
