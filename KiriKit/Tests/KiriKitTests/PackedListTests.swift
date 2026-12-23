import Foundation
import Testing
@testable import KiriKit

/// 7z archives and installer packages, made with bsdtar.
@Suite struct PackedListTests {
    /// 40 files in a folder, whose list is compressed.
    private static let sevenZip = """
    N3q8ryccAANIWIS9ogMAAAAAAAAjAAAAAAAAAFEMmmkANBlJ7o3dETGH/0KNCQ/HvIUelF8vfqRIkOf8OcDLOSa1X8n2ocAKDyneIVFQtt8gT42bgsTD/Tcdg9wUfvh6peVBDHbVGQWl
    oTCdY4AFch9877cCEAHyTsN6AOrYb/Q0I8zliSrHRVYtc3rgbXY+K2TGFiC4lZE8WubicYKq3nwOXrIbLxAdWAGRN4tOxkxg1CB/oP0VL+jQSF5RiPBphNEj96Lj3YSTIWxu1t32eeIM
    aK92aD024btSB/28bwAAAIEzB64P1TESgRck0/6zfi+Jkr6+PNqYZWen+OADA/xRv3g3vKLaaHYgFbWOtpm7Atwq02c7ftXtESBSxoeipPv0NAHNzy/hz03sHBSPJEMA+oBxIaz1sRK7
    IkN0Fg5Fi6N1kKamsBCGJC5gMhfPaKwhmJppUiCUlLs7s/5el/lTBS8JHTNNjZd/WjHI9Voboj8/Rrb27lToZoo/UnS3Vb5eBJCcmNG3InJVSQM5WNp0tgL4ZYMYjVAruPXj6O4ZAtGb
    ihh7D+3MiEkrlATYMCQpFxPhLlr1tzo/AZVOzdbVXtlWMwp327/c9bPLDH097R/AEx5tdtx6Q64SYRWZVdBh1KsyH/e2o2nAZV8ZjLoQj+C12tge74ytJgVieLA2/5NAGilXNDQcujQe
    d667KPp6kf1U0bAUgTgxInnt6E7bZGJvoOm8ZYPEufFRTuK7Y8oHXusQRZFwDrItXFu9FR9U8KFpJG9vuNRL6ck0audRJuOnSVzhPPuKIfjLDb2zymW63xAvI/p9iaz9opBnv515JQYZ
    SoR9nxexon9e8gPK3vxtCFfd/d7Dy2+rZmcaaHFNyVj59TFIibW3smyWRJk03YM2EtVyQscQcpuxMUg+VA+f8QW2rHo9GI/2JlZX7pZo2AB9pAmobCh3M4YPiS8wQyoqXmmXYRdTo2pk
    +g6lcNFONNNHc2V67L2UYNdAfT0oM4OF1XX5xoy/uMnlOwtdgy6Amcm/MGDJT5HLseHIbsjqmldB5olV8qA+hfeewCklvZyI7wVk5od17lB09J2LlXst0zkxR5u4ZkDRUM7xGcRLiXmL
    sshTljR0EnRl4tYwDm/LYYqB9K5t6TZLFx4LOXEi1wniSR8MDECK/MPjiXs0i0OVqPBH3P+wqO/UP990mcWewcUrnGYdI3p8kZd/5KoPc5iHLBxXddoZcd/0n6lXnkcfYJqH2/cbwCfc
    2I1K18mgh/CyVo4NH/17GcUXBoDAAQmC4gAHCwEAASMDAQEFXQAAgAAMjKQKAXKszP0AAA==
    """
    private static let package = """
    eGFyIQAcAAEAAAAAAAADjQAAAAAAABXtAAAAAXic7ZjfkqI4FMbv5yko7pUk5O8UzdzNE8ze7F1ITpRqAQvoXu332SfZF9uAqNhir22vc6VVlsnhJMCXX74kJj82xSp4hbrJq/IpxHMU
    BlCayubl4in849fPmQx/pN+Sja7Tb0HSVsb/BImpQbe+xazNC0gJInyGyYzEv5D6jtV3RJLoNKVvtATz3LwUQdNuV/AUNkuNw+5KkFTONdCmKImGUh9t8reu8yTqC10X0b6PvubyFQS5
    9Y89dFNqfyso1u123m7aJOrr/ZV2u4a0y0+ivtgH87KykEpOY//1j7yr95csvOYGyirFXAhB4jiJDqE+oehSEac0iYpDq5fcpgzhJOoKu0gDdbqE1arQpQ93tT6+8An+xRb7vEVdvazT
    v5YAKx/tK33cXBL4T6/FXln/NB+kFcc0/UGaPqaB7lVFO1WDZAXlol2mWCXRUNzFh7Eip8M2jBvGx3Hr+hyg2g++Xq9XuekJiTazxVu+DqMhVddmmb+CnU0DoxQhUlrAmXEaSysJVpwq
    yYkDjoyJKaaaSutf6X1H+2fZtLU27cU7aMykxIQrCSLDsc6AWwNKGRVLi51BjAkLlifReU/DLXryTFXMu/eE+bquXqHUpYExlBHoHdUdmKdEkzHR//z9eZzpA+cbcY7VA+ev4Oxp061+
    pzWa1prJKa3JnaQ2FEukNbNCxsgqDRkmlDPLEQBy1HCkuANrbpeaO+OUdZmlQoEfSq6EAxBYZcpJwzHSGDtH9EWp/bwcxJtyhXjsCqu8fD7zhGZb7OJHW+jqQVd9CrO6eoYyHC+R3dUJ
    +4hvsQ/B2MM++CTSD/v4ympIx9w3tTnD3uY1mLaqt5fWw87UH0DfBLQUD6C/th4eOGbhuP0b1FUzz/Jy1Gh6a/fOnPGY5f+GeXp3N4HzRZ7PgL5I9LVIX8v0tVCfUX0R6wPXGPFTsCfJ
    /gza92f7d8B9Hd1HvMf7vYPqhF9SnbBJ1WOE0N10NwqEF9xR/0GSGWYVtRILPyViQZRzjFhGuk3qzboLhRyYjFo/Ab3ozipHwU9IhxVkApiMtXaA6Aemctj6jdbAkXnwE/PQ746EVxkH
    ehjH/2EcDD+M417Ggekl1QWaVJ3fTXQmlHTCnwu1YJJZyfwxUXPan+KciK10fkSEjr8gumOC2NifOjUogjgnUmDqMmIAIScIKOoIYdJ90jUOJW8F3T+2SdT/f/svpYB+hBbkbWOqk+1X
    R9UCHmWsiD1SWgS5eJxjZGJ4btyq6nGLSwsAEIoDHnicY2RieG7cqupxi0sLABCKAx54nKvgAgAA/ACDeJxjZGJ4btyq6nGLSwsAEIoDHnicY2RieG7cqupxi0sLABCKAx54nGNkYnhu
    3KrqcYtLCwAQigMeeJztwTEBAAAAwqD1T20ND6AAAIB3Awu4AAF4nGNkYnhu3KrqcYtLCwAQigMeeJzLSM3JyecCAAhLAh94nO2Y35KiOBTG7+cpKO6VJOTvFA==
    """

    private func bytes(_ text: String) throws -> [UInt8] { [UInt8](try #require(Data(base64Encoded: text, options: .ignoreUnknownCharacters))) }

    private func list(_ bytes: [UInt8], _ format: MediaKind.ArchiveFormat) throws -> [ArchiveEntry] {
        let read = { (offset: Int64, count: Int) -> Data in
            guard offset >= 0, offset <= bytes.count else { return Data() }
            return Data(bytes[Int(offset)..<min(bytes.count, Int(offset) + count)])
        }
        return format == .sevenZip ? try SevenZip.entries(size: Int64(bytes.count), read: read) : try InstallerPackage.entries(size: Int64(bytes.count), read: read)
    }

    private func entry(_ path: String, in entries: [ArchiveEntry]) -> ArchiveEntry? {
        entries.first { $0.path.precomposedStringWithCanonicalMapping.hasSuffix(path) }
    }

    @Test func listsA7zArchive() throws {
        let bytes = try bytes(Self.sevenZip)
        #expect(MediaKind.detect(fileName: "a.bin", head: Data(bytes)) == .archive(.sevenZip))
        let entries = try list(bytes, .sevenZip)
        #expect(entries.filter { !$0.isDirectory && !$0.isLink }.count == 43)
        #expect(entry("src/zeros.bin", in: entries)?.size == 5000 && entry("src/deep/f7.txt", in: entries)?.size == 9)
        #expect(entry("src/deep/f40.txt", in: entries)?.size == 11 && entry("empty.txt", in: entries)?.size == 0)
        #expect(entry("src/deep", in: entries)?.isDirectory == true && entry("empty.txt", in: entries)?.isDirectory == false)
        #expect(entry("link", in: entries)?.isLink == true && entry("å é.txt", in: entries)?.size == 6)
    }

    @Test func refusesADamaged7zArchive() throws {
        let whole = try bytes(Self.sevenZip)
        #expect(throws: ArchiveError.self) { try list(Array(whole.prefix(whole.count - 10)), .sevenZip) }
        for i in stride(from: 6, to: whole.count, by: 1) {
            for value: UInt8 in [0, 0x7F, 0xFF] {
                var broken = whole
                broken[i] = value
                _ = try? list(broken, .sevenZip)
            }
        }
    }

    #if canImport(zlib)
    @Test func listsAnInstallerPackage() throws {
        let bytes = try bytes(Self.package)
        #expect(MediaKind.detect(fileName: "a.pkg", head: Data(bytes)) == .archive(.package))
        let entries = try list(bytes, .package)
        #expect(entry("src/zeros.bin", in: entries)?.size == 3000 && entry("src/a.txt", in: entries)?.size == 6)
        #expect(entry("src", in: entries)?.isDirectory == true && entry("link", in: entries)?.isLink == true)
        for i in 0..<min(bytes.count, 700) {
            var broken = bytes
            broken[i] ^= 0xFF
            _ = try? list(broken, .package)
        }
    }
    #endif

    @Test func recognizesFontsAndCertificates() {
        // (Added up a part at a time, or Swift 6.2 takes too long to find the types.)
        var tables: [UInt8] = [0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0]
        tables += Array("GDEF".utf8)
        tables += [UInt8](repeating: 1, count: 12)
        tables += Array("GPOS".utf8)
        tables.append(0)
        func kind(_ bytes: [UInt8], _ name: String) -> MediaKind? { MediaKind.detect(fileName: name, head: Data(bytes)) }
        var font = tables
        font[1] = 1
        #expect(kind(font, "a") == .font("TrueType"))
        var woff: [UInt8] = Array("wOF2".utf8)
        woff += [UInt8](repeating: 0, count: 40)
        #expect(kind(woff, "a.x") == .font("WOFF2"))
        // A database of Access starts as TrueType does.
        var access: [UInt8] = [0, 1, 0, 0]
        access += Array("Standard Jet DB".utf8)
        access += [UInt8](repeating: 0, count: 30)
        #expect(kind(access, "a.mdb") == nil)
        let certificate: [UInt8] = [0x30, 0x82, 5, 0, 0x30]
        #expect(kind(certificate, "a.cer") == .certificate(.certificate))
        #expect(kind(certificate, "a.bin") == nil)
    }

    @Test func opensRTFThatEndsInAZero() throws {
        let file = try TextFile(data: Data("{\\rtf1 hi}\0".utf8))
        #expect(file.text.hasPrefix("{\\rtf1"))
        #expect(try file.data() == Data("{\\rtf1 hi}\0".utf8))
        #expect(throws: TextFileError.self) { try TextFile(data: Data("{\\rtf1 \0hi}\0".utf8)) }
        #expect(throws: TextFileError.self) { try TextFile(data: Data("hi\0".utf8)) }
    }
}
