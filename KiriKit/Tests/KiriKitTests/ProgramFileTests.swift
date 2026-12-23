import Foundation
import Testing
@testable import KiriKit

@Suite struct ProgramFileTests {
    private func open(_ bytes: [UInt8]) throws -> ProgramFile {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-program-\(UUID().uuidString)")
        try Data(bytes).write(to: url)
        // (The open file stays readable.)
        defer { try? FileManager.default.removeItem(at: url) }
        return try ProgramFile(url: url)
    }

    private func names(_ image: ProgramImage, _ scope: ProgramSymbol.Scope) -> [String] {
        image.symbols.filter { $0.scope == scope }.map(\.name).sorted()
    }

    private func symbol(_ image: ProgramImage, _ name: String) -> ProgramSymbol? { image.symbols.first { $0.name == name } }

    @Test func readsAMacLibrary() throws {
        let file = try open(ProgramFixtures.dylib), image = try file.image()
        #expect(file.format == .machO && file.architectures.count == 1)
        #expect(image.architecture == "arm64" && image.type == "Library" && image.missing == nil)
        #expect(image.details == ["macOS 26.0 or later"])
        #expect(image.libraries.contains("/usr/lib/libSystem.B.dylib"))
        #expect(names(image, .exported) == ["__ZN3app5Thing2goEi", "_offered", "_table"])
        #expect(names(image, .internal) == ["__ZL6hiddeni"])
        #expect(image.symbols.filter { $0.scope == .imported }
            == [ProgramSymbol(name: "_puts", kind: .function, scope: .imported, library: "/usr/lib/libSystem.B.dylib")])
        #expect(symbol(image, "_offered") == ProgramSymbol(name: "_offered", kind: .function, scope: .exported, address: 0x514, fileOffset: 0x514))
        #expect(symbol(image, "_table")?.kind == .data)
        // The place in the file is where its bytes are.
        let table = try #require(symbol(image, "_table")?.fileOffset)
        #expect(Array(ProgramFixtures.dylib[table..<table + 8]) == [1, 0, 0, 0, 2, 0, 0, 0])
    }

    @Test func saysWhenInternalSymbolsAreGone() throws {
        let mac = try open(ProgramFixtures.strippedDylib).image()
        #expect(mac.missing == .stripped && names(mac, .internal).isEmpty && names(mac, .exported).count == 3)
        let linux = try open(ProgramFixtures.strippedSo).image()
        #expect(linux.missing == .stripped && names(linux, .exported) == ["_ZN3app5Thing2goEi", "offered", "table"])
        #expect(try open(ProgramFixtures.dll).image().missing == .inPDB)
        #expect(try open(ProgramFixtures.machObject).image().missing == nil)
    }

    @Test func readsAUniversalFile() throws {
        // Two programs, the second further in.
        func word(_ value: Int) -> [UInt8] { (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let first = ProgramFixtures.machObject, second = ProgramFixtures.dylib
        var bytes: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE] + word(2)
        bytes += word(0x0100_0007) + word(3) + word(4096) + word(first.count) + word(12)
        bytes += word(0x0100_000C) + word(0) + word(16384) + word(second.count) + word(14)
        bytes += [UInt8](repeating: 0, count: 4096 - bytes.count) + first
        bytes += [UInt8](repeating: 0, count: 16384 - bytes.count) + second
        let file = try open(bytes)
        #expect(file.architectures == ["x86_64", "arm64"])
        #expect(try file.image(0).type == "Object file")
        #expect(symbol(try file.image(1), "_offered")?.fileOffset == 16384 + 0x514)
        #expect(MediaKind.detect(fileName: "x", head: Data(bytes)) == .program(.machO))
        // Cut short, one of them isn't there.
        #expect(throws: ProgramError.damaged) { try self.open(Array(bytes.prefix(20000))) }
    }

    @Test func readsWhatALibraryOffersFromItsOwnList() throws {
        // Two names that start the same, and one that another library has:
        // the root, with "_a" at 14 and "_o" at 27.
        var trie: [UInt8] = [0, 2] + Array("_a".utf8) + [0, 14] + Array("_o".utf8) + [0, 27]
        trie += [UInt8](repeating: 0, count: 14 - trie.count)
        trie += [2, 0, 0x10] // "_a", at 0x10
        trie += [1] + Array("bc".utf8) + [0, 22]
        trie += [3, 0, 0x80, 0x02, 0] // "_abc", at 0x100
        trie += [3, 0x08, 1, 0, 0] // "_o", from elsewhere
        let names = try MachO.exportedNames(Fields(trie), isCancelled: { false })
        #expect(names.count == 3)
        #expect(names.first { $0.name == "_a" }?.address == 0x10)
        #expect(names.first { $0.name == "_abc" }?.address == 0x100)
        #expect(names.contains { $0.name == "_o" && $0.address == nil })
        // A tree that leads back to itself ends.
        #expect(try MachO.exportedNames(Fields([0, 1, 0x61, 0, 0]), isCancelled: { false }).isEmpty)
    }

    @Test func readsAnAndroidLibrary() throws {
        let file = try open(ProgramFixtures.so), image = try file.image()
        #expect(file.format == .elf && image.architecture == "arm64" && image.type == "Library" && image.details == ["Android"])
        #expect(image.libraries == ["libm.so", "libdl.so", "libc.so"])
        #expect(names(image, .exported) == ["_ZN3app5Thing2goEi", "offered", "table"])
        #expect(names(image, .imported).contains("puts"))
        #expect(names(image, .internal).contains("_ZL6hiddeni"))
        let table = try #require(symbol(image, "table")?.fileOffset)
        #expect(Array(ProgramFixtures.so[table..<table + 8]) == [1, 0, 0, 0, 2, 0, 0, 0])
        #expect(symbol(image, "offered")?.kind == .function && symbol(image, "table")?.kind == .data)
    }

    @Test func readsWindowsPrograms() throws {
        let dll = try open(ProgramFixtures.dll), image = try dll.image()
        #expect(dll.format == .pe && image.architecture == "x86_64" && image.type == "Library")
        #expect(names(image, .exported) == ["number", "offered"])
        let number = try #require(symbol(image, "number"))
        #expect(number.kind == .data && number.address == 0x1_8000_3010)
        let place = try #require(number.fileOffset)
        #expect(ProgramFixtures.dll[place] == 5)
        let exe = try open(ProgramFixtures.exe).image()
        #expect(exe.type == "Program" && exe.libraries == ["some.dll"] && exe.details == ["runs in a console"])
        #expect(exe.symbols == ["Alpha", "Beta"].map { ProgramSymbol(name: $0, kind: .unknown, scope: .imported, library: "some.dll") })
    }

    @Test func readsStaticLibraries() throws {
        let file = try open(ProgramFixtures.library), image = try file.image()
        #expect(file.format == .library && image.architecture == "x86_64" && image.details == ["2 object files"])
        // What one of its files uses from the other isn't imported.
        #expect(names(image, .exported).contains("helper") && names(image, .imported).isEmpty)
        #expect(symbol(image, "helper")?.library == "b_x86_64.obj")
        let `import` = try open(ProgramFixtures.importLibrary).image()
        #expect(symbol(`import`, "offered")?.library == "both.dll" && `import`.libraries == ["both.dll"])
        let object = try open(ProgramFixtures.obj)
        #expect(object.format == .coff)
        #expect(names(try object.image(), .imported) == ["helper"])
    }

    @Test func isToldFromItsFirstBytes() {
        func kind(_ bytes: [UInt8], _ name: String = "file") -> MediaKind? { MediaKind.detect(fileName: name, head: Data(bytes.prefix(MediaKind.headLength))) }
        #expect(kind(ProgramFixtures.dylib) == .program(.machO))
        #expect(kind(ProgramFixtures.so) == .program(.elf))
        #expect(kind(ProgramFixtures.dll) == .program(.pe))
        #expect(kind(ProgramFixtures.library) == .program(.library))
        #expect(kind(ProgramFixtures.obj, "a.obj") == .program(.coff))
        // Not a Java class, a 3D model, a package of Debian, or text.
        #expect(kind([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 65, 0, 29]) == nil)
        #expect(kind(Array("v 1.0 2.0 3.0\n".utf8), "a.obj") == nil)
        #expect(kind(Array("!<arch>\ndebian-binary   0\n".utf8)) == nil)
        #expect(kind(Array("MZ is how this text starts, and it goes on for more than sixty-four characters.".utf8)) == nil)
    }

    /// Whatever is wrong with a file, reading it ends, and nothing outside
    /// of it is read.
    @Test func readsDamagedFiles() throws {
        var random = SystemRandomNumberGenerator()
        for bytes in [ProgramFixtures.dylib, ProgramFixtures.so, ProgramFixtures.dll, ProgramFixtures.exe, ProgramFixtures.library,
                      ProgramFixtures.importLibrary, ProgramFixtures.obj, ProgramFixtures.machObject] {
            // The bytes that say something: all but the long runs of zeros.
            let full = bytes.indices.filter { bytes[$0] != 0 }
            for round in 0..<300 {
                var damaged = bytes
                if round % 3 == 0 { damaged = Array(damaged.prefix(Int.random(in: 0..<bytes.count, using: &random))) }
                for _ in 0..<Int.random(in: 1...8, using: &random) {
                    guard let at = full.randomElement(using: &random), at < damaged.count else { continue }
                    damaged[min(damaged.count - 1, at + Int.random(in: 0...2, using: &random))] = [0, 0xFF, 0x7F, 0x80, .random(in: 0...255)].randomElement() ?? 0
                }
                guard let file = try? open(damaged) else { continue }
                for i in file.architectures.indices {
                    guard let image = try? file.image(i) else { continue }
                    #expect(image.symbols.allSatisfy { ($0.fileOffset ?? 0) >= 0 })
                }
            }
        }
    }
}
