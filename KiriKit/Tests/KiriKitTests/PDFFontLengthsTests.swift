import Foundation
import KiriKit
import Testing

struct PDFFontLengthsTests {
    /// A file as macOS writes one, with the objects' offsets in its table.
    private func file(_ objects: [String], prev: Bool = false) -> Data {
        var data = Data("%PDF-1.7\n".utf8), entries = "0000000000 65535 f \n"
        for (i, object) in objects.enumerated() {
            entries += String(format: "%010d 00000 n \n", data.count)
            data.append(Data("\(i + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let table = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n\(entries)\ntrailer\n<< /Root 1 0 R \(prev ? "/Prev 9 " : "")/Size \(objects.count + 1) >> \nstartxref\n\(table)\n%%EOF\n".utf8))
        return data
    }

    private func joined(_ pieces: [Data]?) -> String? { pieces.map { String(decoding: $0.reduce(Data(), +), as: UTF8.self) } }

    private let font = "<< /Length1 12 >> \nstream\ntrue\u{0}\u{1}zendst\nendstream"

    @Test func aMissingLengthIsPutIn() {
        let whole = "<< /Length 12 /Length1 12 >> \nstream\ntrue\u{0}\u{1}zendst\nendstream"
        // Between others, twice, and with one before and after it.
        let expected = file(["<< /Type /Catalog >>", whole, "<< /A 1 >>", whole, "<< /B 2 >>"])
        let data = file(["<< /Type /Catalog >>", font, "<< /A 1 >>", font, "<< /B 2 >>"])
        #expect(joined(PDFFontLengths.repaired(data)) == String(decoding: expected, as: UTF8.self))
        // In a part of other data, whose first index isn't 0.
        #expect(joined(PDFFontLengths.repaired((Data("before".utf8) + data).dropFirst(6))) == String(decoding: expected, as: UTF8.self))
        #expect(PDFFontLengths.repaired(expected) == nil)
        // One that macOS has read and written again.
        #expect(joined(PDFFontLengths.repaired(file([font.replacingOccurrences(of: "\nendst", with: "\n\n\nendst")])))?.contains("<< /Length 12 /Length1 12 >>") == true)
    }

    @Test func whatIsDifferentIsLeft() {
        #expect(PDFFontLengths.repaired(file(["<< /A 1 >>"])) == nil)
        // Another length than it says, a packed one, and one that only looks
        // like a font inside something else.
        #expect(PDFFontLengths.repaired(file(["<< /Length1 11 >> \nstream\ntrue\u{0}\u{1}zendst\nendstream"])) == nil)
        #expect(PDFFontLengths.repaired(file(["<< /Length1 99999 >> \nstream\ntrue\nendstream"])) == nil)
        #expect(PDFFontLengths.repaired(file(["<< /Length1 12 /Filter /FlateDecode >> \nstream\ntrue\u{0}\u{1}zendst\nendstream"])) == nil)
        #expect(PDFFontLengths.repaired(file(["<< /Length 60 >>\nstream\n9 0 obj\n\(font)\nendstream"])) == nil)
    }

    @Test func filesOfOtherKindsAreLeft() {
        #expect(PDFFontLengths.repaired(file([font], prev: true)) == nil)
        #expect(PDFFontLengths.repaired(Data()) == nil)
        #expect(PDFFontLengths.repaired(Data("%PDF-1.7\nstartxref\n".utf8)) == nil)
        #expect(PDFFontLengths.repaired(Data("%PDF-1.7\nstartxref\n99999\n%%EOF".utf8)) == nil)
        let good = file([font])
        for count in stride(from: 0, to: good.count, by: 7) { _ = PDFFontLengths.repaired(good.prefix(count)) }
        #expect(PDFFontLengths.repaired(Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "xref\n0 2\n", with: "xref\n0 9999999\n").utf8)) == nil)
    }
}
