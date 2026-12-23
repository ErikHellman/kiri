import Foundation
import Testing
@testable import KiriKit

@Suite final class HexFileTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-hex-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ bytes: [UInt8]) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).bin")
        try Data(bytes).write(to: url)
        return url
    }

    /// Bytes that differ from page to page.
    func sample(_ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) } }

    @Test func readsAnyPart() throws {
        let bytes = sample(10_000)
        let file = try HexFile(url: write(bytes))
        #expect(file.size == 10_000)
        #expect(file.bytes(0..<10_000) == bytes)
        #expect(file.bytes(4_090..<4_110) == Array(bytes[4_090..<4_110]))
        #expect(file.bytes(9_990..<12_000) == Array(bytes[9_990...]))
        #expect(file.bytes(20_000..<20_010) == [])
        #expect(try HexFile(url: write([])).bytes(0..<16) == [])
        #expect(throws: (any Error).self) { try HexFile(url: self.folder) }
    }

    @Test func overwritesAcrossPagesAndBack() throws {
        let bytes = sample(10_000)
        let file = try HexFile(url: write(bytes))
        let new = [UInt8](repeating: 0xEE, count: 5_000)
        let old = try #require(file.overwrite(at: 3_000, with: new))
        #expect(old == Array(bytes[3_000..<8_000]))
        #expect(file.hasChanges)
        var changed = bytes
        changed.replaceSubrange(3_000..<8_000, with: new)
        #expect(file.bytes(0..<10_000) == changed)
        #expect(file.bytes(2_999..<3_001) == [bytes[2_999], 0xEE])
        let changes = file.changes(in: 2_990..<3_010)
        #expect(changes.min() == (3_000..<3_010).first { bytes[$0] != 0xEE })
        // (The file on disk is as it was.)
        #expect(try Data(contentsOf: file.url) == Data(bytes))
        #expect(file.overwrite(at: 3_000, with: old) == new)
        #expect(!file.hasChanges)
        #expect(file.changes(in: 0..<10_000).isEmpty)
    }

    @Test func refusesWhatDoesNotFit() throws {
        let file = try HexFile(url: write([1, 2, 3]))
        #expect(file.overwrite(at: 2, with: [9, 9]) == nil)
        #expect(file.overwrite(at: -1, with: [9]) == nil)
        #expect(file.overwrite(at: 3, with: [9]) == nil)
        #expect(file.overwrite(at: 0, with: []) == nil)
        #expect(file.bytes(0..<3) == [1, 2, 3])
        #expect(!file.hasChanges)
    }

    @Test func writesOnlyTheChangesIntoACopy() throws {
        let bytes = sample(9_000)
        let url = try write(bytes)
        let file = try HexFile(url: url)
        _ = file.overwrite(at: 8_999, with: [bytes[8_999] ^ 0xFF])
        _ = file.overwrite(at: 4_095, with: [1, 2])
        let copy = folder.appendingPathComponent("copy.bin")
        try FileManager.default.copyItem(at: url, to: copy)
        try file.writeChanges(to: copy)
        #expect([UInt8](try Data(contentsOf: copy)) == file.bytes(0..<9_000))
        #expect([UInt8](try Data(contentsOf: url)) == bytes)
        // A copy of another length isn't one of this file.
        try Data(bytes + [0]).write(to: copy)
        #expect(throws: HexFile.Failure.sizeChanged) { try file.writeChanges(to: copy) }
    }

    @Test func writesAWholeCopyOverWhatIsThere() throws {
        let bytes = sample(50_000)
        let url = try write(bytes)
        // (A file that can't be written still gives a copy that can.)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let file = try HexFile(url: url)
        _ = file.overwrite(at: 40_000, with: [7, 7, 7])
        let copy = try write([1, 2, 3])
        try file.write(to: copy)
        #expect([UInt8](try Data(contentsOf: copy)) == file.bytes(0..<50_000))
        #expect([UInt8](try Data(contentsOf: url)) == bytes)
        // Also of a file that something has deleted since.
        try FileManager.default.removeItem(at: url)
        try file.write(to: copy)
        #expect([UInt8](try Data(contentsOf: copy)) == file.bytes(0..<50_000))
        #expect(throws: (any Error).self) { try file.write(to: self.folder.appendingPathComponent("none/x")) }
    }

    @Test func writesOnlyTheBytesThatDiffer() {
        #expect(HexFile.runs([1, 2, 3, 4], [1, 9, 9, 4]) == [1..<3])
        #expect(HexFile.runs([1, 2, 3], [0, 2, 0]) == [0..<1, 2..<3])
        #expect(HexFile.runs([1], [1]) == [])
    }

    @Test func keepsTheFileItOpened() throws {
        let url = try write([1, 2, 3])
        let file = try HexFile(url: url)
        try FileManager.default.removeItem(at: url)
        try Data([9, 9, 9, 9]).write(to: url)
        #expect(file.bytes(0..<3) == [1, 2, 3])
    }

    @Test func findsTextAndBytesWithTheChanges() throws {
        // A match across the seam between two blocks of the search.
        var bytes = [UInt8](repeating: 0, count: LargeFile.blockSize + 100)
        let word = Array("Kiri".utf8)
        for at in [0, LargeFile.blockSize - 2, bytes.count - 4] { bytes.replaceSubrange(at..<(at + 4), with: word) }
        let file = try HexFile(url: write(bytes))
        func find(_ search: LargeFileSearch) -> [Int] { search.run(in: file).ranges.map(\.lowerBound) }
        #expect(find(LargeFileSearch(bytes: word)) == [0, LargeFile.blockSize - 2, bytes.count - 4])
        #expect(find(LargeFileSearch(bytes: Array("kIRI".utf8))) == [])
        #expect(find(LargeFileSearch(bytes: Array("kIRI".utf8), matchCase: false)).count == 3)
        #expect(find(LargeFileSearch(bytes: [])) == [])
        _ = file.overwrite(at: 1, with: [0xFF, 0xFE])
        #expect(find(LargeFileSearch(bytes: word)).count == 2)
        // Bytes that are no text.
        #expect(find(LargeFileSearch(bytes: [0x4B, 0xFF, 0xFE])) == [0])
    }
}

@Suite struct HexTextTests {
    @Test func writesBytes() {
        #expect(HexText.string([0x48, 0x0A, 0xFF] as [UInt8]) == "48 0A FF")
        #expect(HexText.string([] as [UInt8]) .isEmpty)
        #expect(HexText.column(0x1F0, width: 8) == "000001F0")
        #expect(HexText.columnWidth(size: 10) == 8)
        #expect(HexText.columnWidth(size: 5 << 32) == 9)
        #expect(HexText.offset(496) == "0x1F0")
        #expect(HexText.character(0x41) == "A" && HexText.character(0) == "·" && HexText.character(0x7F) == "·" && HexText.character(0xE5) == "·")
    }

    @Test(arguments: ["48656C", "48 65 6c", "0x48, 0x65, 0x6C", "\\x48\\x65\\x6c", "48:65:6C", " 48\n65\t6C ", "{0x48,0x65,0x6C}"])
    func readsBytes(_ text: String) { #expect(HexText.bytes(text) == [0x48, 0x65, 0x6C]) }

    @Test func refusesWhatIsNotHex() {
        for text in ["", "  ", "486", "hello", "48 6G", "0x"] { #expect(HexText.bytes(text) == nil, "\(text)") }
        #expect(HexText.bytes("0x0, 0xA") == [0, 10])
    }

    @Test func readsOffsets() {
        for (text, value) in [("496", 496), ("0x1F0", 496), ("1f0", 496), ("1F0h", 496), ("$10", 16), ("10h", 16), ("1,000", 1000), (" 7 ", 7)] {
            #expect(HexText.offset(text, size: 5_000) == value, "\(text)")
        }
        for text in ["", "0x", "-1", "x", "5000", "99999999999999999999999", "12:3"] { #expect(HexText.offset(text, size: 5_000) == nil, "\(text)") }
        #expect(HexText.offset("0", size: 0) == 0)
    }

    @Test func placesBytesInARow() {
        let row = HexRow(bytes: 16)
        #expect(row.hexColumn(0) == 0 && row.hexColumn(7) == 21 && row.hexColumn(8) == 25)
        #expect(row.textColumn(0) == row.hexColumn(15) + 5)
        #expect(HexRow(fitting: Double(row.width)).bytes == 16)
        #expect(HexRow(fitting: Double(row.width) - 1).bytes == 8)
        #expect(HexRow(fitting: 5).bytes == 4)
        for i in 0..<16 {
            let hex = row.hit(Double(row.hexColumn(i)) + 0.2), text = row.hit(Double(row.textColumn(i)) + 0.7)
            #expect(hex == HexRow.Hit(byte: i, inText: false, after: false))
            #expect(text == HexRow.Hit(byte: i, inText: true, after: true))
        }
        #expect(row.hit(-5).byte == 0 && row.hit(500) == HexRow.Hit(byte: 15, inText: true, after: true))
        #expect(row.hit(Double(row.hexColumn(3)) + 1.5).after)
    }
}
