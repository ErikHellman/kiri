import Foundation
import Testing
@testable import KiriKit

/// What Quick Look leaves out of a sheet or a document, found by Kiri.
@Suite struct DocumentGapsTests {
    static let excel = DocumentFormat(family: .spreadsheet, name: "Excel", container: .zip)
    static let word = DocumentFormat(family: .word, name: "Word", container: .zip)

    func scan(_ xml: String, parts: Int = 1 << 20) -> (rows: Bool, columns: Bool) {
        var scan = SheetScan()
        let data = Data(xml.utf8)
        for start in stride(from: 0, to: data.count, by: parts) { scan.consume(data.subdata(in: start..<min(data.count, start + parts))) }
        return (scan.hasMoreRows, scan.hasMoreColumns)
    }

    func gaps(_ files: [(String, String)], _ format: DocumentFormat = excel, name: String = "a.xlsx",
              limits: DocumentGaps.Limits = .init(), change: (inout Data) -> Void = { _ in }) throws -> DocumentGaps {
        var data = TestZip.stored(files)
        change(&data)
        return try gaps(data, format, name: name, limits: limits)
    }

    func gaps(_ data: Data, _ format: DocumentFormat, name: String, limits: DocumentGaps.Limits = .init()) throws -> DocumentGaps {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-gaps-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return DocumentGaps.of(url, format: format, limits: limits)
    }

    @Test func rowsAndColumnsPastTheLimit() {
        #expect(scan("<sheetData><row r=\"4096\"><c r=\"IV4096\"><v>1</v></c></row></sheetData>") == (false, false))
        #expect(scan("<row r=\"4097\"><c r=\"A4097\"><v>1</v></c></row>") == (true, false))
        #expect(scan("<row r=\"3\"><c r=\"IW3\" t=\"inlineStr\"><is><t>x</t></is></c></row>") == (false, true))
        #expect(scan("<row r=\"3\"><c s=\"1\" r='XFD3'><f>A1</f></c></row>") == (false, true))
        // Only a look, without contents: nothing of it is missed.
        #expect(scan("<row r=\"9000\" ht=\"20\"><c r=\"IW9000\" s=\"4\"/></row>") == (false, false))
        // Without places, they count.
        #expect(scan(String(repeating: "<row><c><v>1</v></c></row>", count: 4096)) == (false, false))
        #expect(scan(String(repeating: "<row><c><v>1</v></c></row>", count: 4097)) == (true, false))
        #expect(scan("<row>" + String(repeating: "<c><v>1</v></c>", count: 257) + "</row>") == (false, true))
        // A prefix, and other attributes first.
        #expect(scan("<x:row spans=\"1:2\" x:r2=\" r=\" r=\"5000\"><x:c r=\"A5000\"><x:v>1</x:v></x:c></x:row>") == (true, false))
    }

    @Test func partsOfAnySizeAreTheSame() {
        let xml = "<?xml version='1.0'?><!-- it's > \" a comment --><sheetData><row r=\"4097\"><c r=\"IW4097\" a=\"1 > 0\"><v>1</v></c></row>"
        for parts in [1, 2, 3, 7, 64] { #expect(scan(xml, parts: parts) == (true, true)) }
    }

    @Test func badXMLIsNoCrash() {
        for xml in ["<", "<>", "< >", "<row", "<row r=", "<row r=\"", "<row r=\"\"><c r=\"\"><v>", "</", "<!", "<row r=\"99999999999999999999\"><c><v>",
                    "<row r=\"-5\"><c r=\"ZZZZZZZZZ1\"><v>", "<:><row:><::c><v>", "<row r=\"5\"" + String(repeating: "x", count: 9000) + "><v>",
                    "<!DOCTYPE a [<!ENTITY b \"&c;&c;\">]><row>&b;</row>"] {
            for parts in [1, 5, 10_000] { _ = scan(xml, parts: parts) }
        }
        // An entity isn't expanded: it can't make a row.
        #expect(scan("<!DOCTYPE a [<!ENTITY b '4097'>]><row r=\"&b;\"><c><v>1</v></c></row>") == (false, false))
    }

    @Test func sheetsAndChartsOfAFile() throws {
        let small = ("xl/worksheets/sheet1.xml", "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>")
        let long = ("xl/worksheets/sheet2.xml", "<row r=\"5000\"><c r=\"A5000\"><v>1</v></c></row>")
        #expect(try gaps([small]) == DocumentGaps())
        #expect(try gaps([small, long]) == DocumentGaps(rows: true))
        #expect(try gaps([small, ("xl/charts/chart1.xml", "")]) == DocumentGaps(charts: true))
        #expect(try gaps([small, ("xl/charts/chartEx1.xml", "")]) == DocumentGaps(charts: true))
        #expect(try gaps([small, ("xl/chartsheets/sheet1.xml", "")]) == DocumentGaps(charts: true))
        // The looks of a chart alone are no chart.
        #expect(try gaps([small, ("xl/charts/style1.xml", ""), ("xl/charts/colors1.xml", "")]) == DocumentGaps())
        #expect(try gaps([("word/charts/chart1.xml", "")], Self.word, name: "a.docx") == DocumentGaps(charts: true))
        // Slides show theirs.
        let slides = DocumentFormat(family: .slides, name: "PowerPoint", container: .zip)
        #expect(try gaps([("ppt/charts/chart1.xml", "")], slides, name: "a.pptx") == DocumentGaps())
    }

    @Test func pastALimitItIsUnsure() throws {
        let sheet = ("xl/worksheets/sheet1.xml", String(repeating: "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>", count: 10_000))
        #expect(try gaps([sheet]) == DocumentGaps())
        #expect(try gaps([sheet], limits: .init(bytes: 1000)) == DocumentGaps(isUnsure: true))
        #expect(try gaps([sheet], limits: .init(time: .zero)) == DocumentGaps(isUnsure: true))
        // A kind of compression that isn't known, or a password.
        #expect(try gaps([sheet]) { $0[$0.count - 22 - 46 - sheet.0.utf8.count + 10] = 99 } == DocumentGaps(isUnsure: true))
        #expect(try gaps([sheet]) { $0[$0.count - 22 - 46 - sheet.0.utf8.count + 8] = 1 } == DocumentGaps(isUnsure: true))
    }

    @Test func oldExcelIsNeverSure() throws {
        let old = DocumentFormat(family: .spreadsheet, name: "Excel", container: .ole)
        let ole = OfficeDocumentTests.ole
        #expect(try gaps(ole, old, name: "a.xls").isOldExcel)
        #expect(try gaps(ole, old, name: "a.XLT").isOldExcel)
        // A newer file with a password.
        #expect(try gaps(ole, old, name: "a.xlsx") == DocumentGaps())
    }

    #if canImport(zlib)
    /// Made with Python's zipfile (deflated): one sheet, a value in A5000.
    static let deflated = Data(base64Encoded: """
        UEsDBBQAAAAIAAAAIVxTOTfmRwAAALkAAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1ssynOSE0tcUksSbSzKcovVyiyVTJUsrNJBjEcQa
        wyO0Mb/TI7G/1kIAaqgCszgiszwqfMGK7MGJ8yUwMDA7hKKAdTsT7CtQBQSwECFAMUAAAACAAAACFcUzk35kcAAAC5AAAAGAAAAAAAAAAAAAAA
        gAEAAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sUEsFBgAAAAABAAEARgAAAH0AAAAAAA==
        """, options: .ignoreUnknownCharacters)!

    @Test func aDeflatedSheet() throws {
        #expect(try gaps(Self.deflated, Self.excel, name: "a.xlsx") == DocumentGaps(rows: true))
        // Bytes changed, one at a time: an answer, not a crash.
        for i in Self.deflated.indices {
            for value: UInt8 in [0x00, 0x80, 0xFF] {
                var bad = Self.deflated
                bad[i] = value
                _ = try gaps(bad, Self.excel, name: "a.xlsx")
            }
        }
        for length in stride(from: 0, to: Self.deflated.count, by: 5) { _ = try gaps(Self.deflated.prefix(length), Self.excel, name: "a.xlsx") }
    }
    #endif

    @Test func notices() {
        #expect(DocumentGaps().notice == nil)
        #expect(DocumentGaps(rows: true).notice == "macOS doesn’t show all of this file: rows after 4,096 are missing.")
        #expect(DocumentGaps(rows: true, columns: true, charts: true).notice
            == "macOS doesn’t show all of this file: rows after 4,096, columns after IV and charts are missing.")
        #expect(DocumentGaps(isUnsure: true).notice
            == "This file is large, and macOS may not show all of it: rows after 4,096 and columns after IV can be missing.")
        #expect(DocumentGaps(charts: true, isUnsure: true).notice
            == "macOS doesn’t show all of this file: charts are missing. Rows after 4,096 and columns after IV may be missing too.")
        #expect(DocumentGaps(isOldExcel: true).notice?.contains("may") == true)
    }
}
