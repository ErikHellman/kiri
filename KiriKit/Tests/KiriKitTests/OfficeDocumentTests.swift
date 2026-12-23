import Foundation
import Testing
@testable import KiriKit

/// Which files are documents of Office and iWork, and which of those Quick
/// Look is known not to show.
@Suite struct OfficeDocumentTests {
    static let zip = Data([0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 60))
    static let ole = Data(DocumentFormat.oleMagic + [UInt8](repeating: 0, count: 56))

    func kind(_ name: String, _ head: Data) -> MediaKind? { MediaKind.detect(fileName: name, head: head) }

    @Test(arguments: [
        ("docx", "Word"), ("docm", "Word"), ("dotx", "Word"), ("dotm", "Word"),
        ("xlsx", "Excel"), ("xlsm", "Excel"), ("xltx", "Excel"), ("xltm", "Excel"),
        ("pptx", "PowerPoint"), ("pptm", "PowerPoint"), ("ppsx", "PowerPoint"), ("ppsm", "PowerPoint"),
        ("potx", "PowerPoint"), ("potm", "PowerPoint"),
    ]) func newOffice(_ ext: String, _ app: String) {
        #expect(kind("A.\(ext.uppercased())", Self.zip)?.name == app)
        #expect(kind("a.\(ext)", Self.zip)?.family == "document")
        // With a password.
        #expect(kind("a.\(ext)", Self.ole)?.name == app)
        #expect(MediaKind.guess(fileName: "a.\(ext)")?.name == app)
    }

    @Test(arguments: [("doc", "Word"), ("dot", "Word"), ("xls", "Excel"), ("xlt", "Excel"), ("ppt", "PowerPoint"),
                      ("pps", "PowerPoint"), ("pot", "PowerPoint")])
    func oldOffice(_ ext: String, _ app: String) {
        #expect(kind("a.\(ext)", Self.ole)?.name == app)
        // A zip of that name is listed, as before.
        #expect(kind("a.\(ext)", Self.zip) == .archive(.zip))
    }

    @Test(arguments: [("pages", "Pages"), ("numbers", "Numbers"), ("key", "Keynote")])
    func iWork(_ ext: String, _ app: String) {
        #expect(kind("a.\(ext)", Self.zip)?.name == app)
        #expect(kind("a.\(ext)", Self.ole) == nil)
    }

    @Test func otherFilesStayWhatTheyWere() {
        #expect(kind("a.zip", Self.zip) == .archive(.zip))
        #expect(kind("lib.jar", Self.zip) == .archive(.zip))
        #expect(kind("a", Self.zip) == .archive(.zip))
        #expect(kind("setup.msi", Self.ole) == nil)
        #expect(kind("mail.msg", Self.ole) == nil)
        // Text by such a name.
        #expect(kind("server.key", Data("-----BEGIN PRIVATE KEY-----\n".utf8)) == nil)
        #expect(kind("graph.dot", Data("digraph { a -> b }\n".utf8)) == nil)
        #expect(kind("page.doc", Data("{\\rtf1 text}\n".utf8)) == nil)
        #expect(kind("empty.docx", Data()) == nil)
    }

    @Test func icons() {
        #expect(FileIcon.forFile(named: "a.docx") == .document(.word) && FileIcon.forFile(named: "a.pages") == .document(.word))
        #expect(FileIcon.forFile(named: "a.xls") == .document(.spreadsheet))
        #expect(FileIcon.forFile(named: "a.pptx") == .document(.slides))
        // Far more often text.
        #expect(FileIcon.forFile(named: "server.key") == .document && FileIcon.forFile(named: "graph.dot") == .document)
        for family in [DocumentFormat.Family.word, .spreadsheet, .slides] {
            #expect(FileIcon.document(family).tint.map(FileIcon.tints.contains) == true)
        }
    }

    // MARK: What can't be shown

    func problem(_ data: Data, _ name: String) throws -> DocumentProblem? { try check(data, name).problem }

    func check(_ data: Data, _ name: String) throws -> DocumentCheck {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-office-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .document(let format)? = MediaKind.detect(fileName: name, head: data.prefix(512)) else {
            Issue.record("\(name) is no document")
            return DocumentCheck()
        }
        return try DocumentCheck(of: url, format: format)
    }

    @Test func aZipIsCheckedByItsParts() throws {
        let office = TestZip.stored([("[Content_Types].xml", "<Types/>"), ("word/document.xml", "<w/>")])
        #expect(try problem(office, "a.docx") == nil)
        #expect(try problem(office.prefix(office.count / 2), "a.docx") == .damaged)
        #expect(try problem(Self.zip, "a.xlsx") == .damaged)
        #expect(try problem(TestZip.stored([("readme.txt", "hi")]), "a.pptx") == .damaged)
        #expect(try problem(TestZip.stored([("Index/Document.iwa", "x")]), "a.pages") == nil)
        #expect(try problem(TestZip.stored([("Presentation.key/Index.zip", "x")]), "a.key") == nil)
        #expect(try problem(TestZip.stored([("index.xml", "x")]), "a.numbers") == nil)
        #expect(try problem(TestZip.stored([("readme.txt", "hi")]), "a.numbers") == .damaged)
        // From before 2013, with the PDF its app made.
        #expect(try check(TestZip.stored([("index.xml", "x"), ("QuickLook/Preview.pdf", "x")]), "a.pages").showsOwnPDF)
        #expect(try !check(TestZip.stored([("index.xml", "x")]), "a.pages").showsOwnPDF)
    }

    /// An OLE file with these streams, each of one sector with `head` first.
    static func compound(_ streams: [(name: String, head: [UInt8])], streamSize: UInt32 = 4096, rootFirst: Bool = false) -> Data {
        func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
        // Sector 0 is the table, 1 the list, 2... the streams.
        var header = DocumentFormat.oleMagic + [UInt8](repeating: 0, count: 504)
        header[30] = 9
        header.replaceSubrange(48..<52, with: le(1))
        for i in 0..<109 { header.replaceSubrange(76 + 4 * i..<80 + 4 * i, with: le(i == 0 ? 0 : .max)) }
        var table = [UInt8](repeating: 0xFF, count: 512)
        table.replaceSubrange(4..<8, with: le(0xFFFF_FFFE))
        var list: [UInt8] = [], bodies: [UInt8] = []
        for (i, stream) in streams.enumerated() {
            var entry = [UInt8](repeating: 0, count: 128)
            let name = stream.name.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
            entry.replaceSubrange(0..<name.count, with: name)
            entry[64] = UInt8(name.count + 2)
            // The root's sector holds the small streams; the next one starts 64 bytes in.
            let root = rootFirst && i == 0
            entry[66] = root ? 5 : 2
            entry.replaceSubrange(116..<120, with: le(rootFirst && !root ? 1 : UInt32(i + 2)))
            entry.replaceSubrange(120..<124, with: le(streamSize))
            list += entry
            bodies += stream.head + [UInt8](repeating: 0, count: 512 - stream.head.count)
        }
        list += [UInt8](repeating: 0, count: 512 - list.count)
        return Data([header, table, list, bodies].flatMap(\.self))
    }

    @Test func anOldFileIsCheckedByItsVersion() throws {
        let word97 = Self.compound([("WordDocument", [0xEC, 0xA5, 0xC1, 0x00])])
        #expect(try problem(word97, "a.doc") == nil)
        #expect(try problem(Self.compound([("WordDocument", [0xDC, 0xA5, 0x65, 0x00])]), "a.doc") == .tooOld("Word 95 or older"))
        // A small one, inside the stream of the small ones.
        let small = Self.compound([("Root Entry", [UInt8](repeating: 0, count: 64) + [0xDC, 0xA5, 0x65, 0x00]), ("WordDocument", [])],
                                  streamSize: 100, rootFirst: true)
        #expect(try problem(small, "a.doc") == .tooOld("Word 95 or older"))
        // A small stream without a place to be in: nothing is said.
        #expect(try problem(Self.compound([("WordDocument", [0xDC, 0xA5, 0x65, 0x00])], streamSize: 100), "a.doc") == nil)
        #expect(try problem(Self.compound([("WORKBOOK", [])]), "a.xls") == nil)
        #expect(try problem(Self.compound([("Book", [])]), "a.xls") == .tooOld("Excel 95 or older"))
        // Saved for both.
        #expect(try problem(Self.compound([("Book", []), ("Workbook", [])]), "a.xls") == nil)
        #expect(try problem(Self.compound([("PowerPoint Document", [])]), "a.ppt") == nil)
        #expect(try problem(Self.compound([("Other", [])]), "a.ppt") == .damaged)
        #expect(try problem(Self.compound([("EncryptedPackage", []), ("EncryptionInfo", [])]), "a.xlsx") == nil)
    }

    @Test func badCompoundFilesDoNotHang() throws {
        let good = Self.compound([("Other", [])])
        #expect(try problem(good.prefix(600), "a.doc") == .damaged)
        #expect(try problem(Self.ole, "a.doc") == .damaged)
        // A list that goes round in a circle is not all read, so nothing is said of it.
        var loop = good
        loop.replaceSubrange(516..<520, with: [1, 0, 0, 0])
        #expect(try problem(loop, "a.doc") == nil)
        // Every byte of the header and the table wrong in turn, and the numbers at their limit.
        for i in 8..<1024 {
            for value: UInt8 in [0x00, 0x7F, 0xFF] {
                var bad = good
                bad[i] = value
                _ = try CompoundFile(size: Int64(bad.count)) { offset, count in
                    let from = min(bad.count, max(0, Int(offset)))
                    return bad.subdata(in: from..<min(bad.count, from + count))
                }
            }
        }
    }
}

/// Zip files for the tests, not compressed.
enum TestZip {
    static func stored(_ files: [(name: String, text: String)]) -> Data {
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xFF) } }
        // (Each field is added on its own: the compiler of Linux gives up on one long sum.)
        func record(_ signature: [UInt8], _ fields: [(value: Int, bytes: Int)]) -> [UInt8] {
            signature + fields.flatMap { le($0.value, $0.bytes) }
        }
        var body: [UInt8] = [], list: [UInt8] = []
        for file in files {
            let name = Array(file.name.utf8), data = Array(file.text.utf8)
            let sizes: [(value: Int, bytes: Int)] = [(0, 4), (data.count, 4), (data.count, 4), (name.count, 2), (0, 2)]
            list += record([0x50, 0x4B, 1, 2], [(20, 2), (20, 2), (0x800, 2), (0, 6)])
            list += record([], sizes)
            list += record([], [(0, 10), (body.count, 4)])
            list += name
            body += record([0x50, 0x4B, 3, 4], [(20, 2), (0x800, 2), (0, 6)])
            body += record([], sizes)
            body += name
            body += data
        }
        let end = record([0x50, 0x4B, 5, 6], [(0, 4), (files.count, 2), (files.count, 2), (list.count, 4), (body.count, 4), (0, 2)])
        return Data(body + list + end)
    }
}
