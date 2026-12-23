import Foundation

/// Reads a static library (`.a`, `.lib`, `.rlib`): object files, or the
/// entries of an import library, one after the other.
enum StaticLibrary {
    static func read(_ slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        var image = ProgramImage(architecture: "", type: "Static library")
        var architectures: [String] = [], libraries: [String] = [], used: [ProgramSymbol] = []
        var files = 0, longNames = Fields([]), at = 8
        while at + 60 <= slice.count {
            if isCancelled() { throw CancellationError() }
            let header = Fields(try slice.bytes(at, 60))
            guard header.u16(58) == 0x0A60, let size = Int(text(header, 48, 10)), size >= 0, let file = slice.part(at + 60, min(size, slice.count - at - 60))
            else { break }
            at += 60 + size + size % 2
            var name = text(header, 0, 16), part = file
            if name == "/" || name == "/SYM64/" { continue }
            if name == "//" { longNames = file.names(0, file.count); continue }
            if name.hasPrefix("#1/"), let length = Int(name.dropFirst(3)), let rest = file.part(length, file.count - length) {
                name = file.names(0, length).name(0)
                part = rest
            } else if name.hasPrefix("/"), let place = Int(name.dropFirst()) {
                // (Ends at "/\n", or at a zero.)
                name = String(longNames.name(place, limit: 4096).prefix { $0 != "\n" })
            }
            if name.hasSuffix("/") { name.removeLast() }
            if name.hasPrefix("__.SYMDEF") { continue }
            guard let member = try? object(part, isCancelled: isCancelled) else { continue }
            files += 1
            if !architectures.contains(member.architecture) { architectures.append(member.architecture) }
            for library in member.libraries where !libraries.contains(library) { libraries.append(library) }
            for symbol in member.symbols {
                guard image.symbols.count + used.count < ProgramFile.symbolLimit else { image.isCut = true; break }
                var symbol = symbol
                if symbol.scope == .imported { used.append(symbol); continue }
                if symbol.library == nil { symbol.library = name }
                image.symbols.append(symbol)
            }
        }
        guard files > 0 else { throw ProgramError.notAProgram }
        // What its files use from one another isn't imported.
        var known = Set(image.symbols.lazy.filter { $0.scope == .exported }.map(\.name))
        for symbol in used where known.insert(symbol.name).inserted { image.symbols.append(symbol) }
        image.architecture = architectures.joined(separator: ", ")
        image.libraries = libraries
        image.details = [files == 1 ? "1 object file" : "\(files) object files"]
        return image
    }

    private static func object(_ part: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        switch ProgramFile.format(of: part) {
        case .machO: try MachO.read(part, isCancelled: isCancelled)
        case .elf: try ELF.read(part, isCancelled: isCancelled)
        case .pe, .library: throw ProgramError.notAProgram
        case .coff, nil: try PE.readObject(part, isCancelled: isCancelled)
        }
    }

    private static func text(_ fields: Fields, _ at: Int, _ count: Int) -> String {
        String(decoding: fields.bytes[at..<at + count], as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
