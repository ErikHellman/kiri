import Foundation

/// The fonts that macOS (seen in 27.2) puts in a PDF for the text of new
/// annotations have no length: the stream says only `Length1`, how large the
/// font is once unpacked. The standard wants a `Length`, and a strict reader
/// reports the file as damaged. The font isn't packed, so the two are the
/// same, and the one that is missing can be put in.
///
/// Only a file as macOS writes it whole is changed: one table of objects at
/// its end. Each font is found by that table, never by its bytes alone, and
/// is left as it is when anything about it is different.
public enum PDFFontLengths {
    /// The file in pieces, to be written one after the other; nil when there
    /// is nothing to put in.
    public static func repaired(_ data: Data) -> [Data]? {
        guard let table = Table(data) else { return nil }
        let missing = table.objects.compactMap { insertion(in: data, at: $0) }.sorted { $0.place < $1.place }
        guard !missing.isEmpty else { return nil }
        var pieces: [Data] = [], from = data.startIndex
        for (place, text) in missing {
            pieces.append(data[from..<place])
            pieces.append(text)
            from = place
        }
        pieces.append(data[from..<table.entries.lowerBound])
        // Every object is further on by what was put in before it.
        func moved(_ offset: Int) -> Int { offset + missing.reduce(0) { $0 + ($1.place - data.startIndex < offset ? $1.text.count : 0) } }
        var entries = Data(capacity: table.entries.count)
        for start in stride(from: table.entries.lowerBound, to: table.entries.upperBound, by: Table.entrySize) {
            let entry = data[start..<start + Table.entrySize]
            if entry[start + 17] == UInt8(ascii: "n"), let offset = number(data, start, 10) {
                let digits = String(moved(offset))
                entries.append(Data((String(repeating: "0", count: max(0, 10 - digits.count)) + digits).utf8))
                entries.append(entry[(start + 10)...])
            } else {
                entries.append(entry)
            }
        }
        pieces.append(entries)
        pieces.append(data[table.entries.upperBound..<table.start.lowerBound])
        pieces.append(Data(String(moved(table.offset)).utf8))
        pieces.append(data[table.start.upperBound...])
        return pieces
    }

    /// What to put in the font at `offset`, if one without a length is there.
    private static func insertion(in data: Data, at offset: Int) -> (place: Data.Index, text: Data)? {
        // 23 0 obj\n<< /Length1 8496 >> \nstream\n…\nendstream
        var at = data.startIndex + offset
        guard digits(data, &at) != nil, skip(data, &at, " 0 obj\n<< ") else { return nil }
        let place = at
        guard skip(data, &at, "/Length1 "), let length = digits(data, &at), skip(data, &at, " >> \nstream\n"),
              length <= data.endIndex - at else { return nil }
        at += length
        // (One more line end each time macOS has read and written it so.)
        while at < data.endIndex, data[at] == UInt8(ascii: "\n") { at += 1 }
        guard skip(data, &at, "endstream") else { return nil }
        return (place, Data("/Length \(length) ".utf8))
    }

    /// The table of objects at the end of a file that was written whole.
    private struct Table {
        static let entrySize = 20
        /// Where it is, and where the file says that.
        let offset: Int
        let start: Range<Data.Index>
        let entries: Range<Data.Index>
        let objects: [Int]

        init?(_ data: Data) {
            let tail = max(data.startIndex, data.endIndex - 1024)..<data.endIndex
            guard let mark = data.range(of: Data("startxref\n".utf8), options: .backwards, in: tail) else { return nil }
            var at = mark.upperBound
            guard let offset = PDFFontLengths.digits(data, &at) else { return nil }
            start = mark.upperBound..<at
            self.offset = offset
            guard offset < data.count else { return nil }
            at = data.startIndex + offset
            guard PDFFontLengths.skip(data, &at, "xref\n0 "), let count = PDFFontLengths.digits(data, &at), PDFFontLengths.skip(data, &at, "\n"),
                  count > 0, count <= (mark.lowerBound - at) / Self.entrySize else { return nil }
            entries = at..<at + count * Self.entrySize
            var next = entries.upperBound
            // One table, and none before it.
            while next < mark.lowerBound, data[next] == UInt8(ascii: "\n") { next += 1 }
            guard PDFFontLengths.skip(data, &next, "trailer"), data.range(of: Data("/Prev".utf8), in: next..<mark.lowerBound) == nil else { return nil }
            var objects: [Int] = []
            for entry in stride(from: entries.lowerBound, to: entries.upperBound, by: Self.entrySize) where data[entry + 17] == UInt8(ascii: "n") {
                guard let place = PDFFontLengths.number(data, entry, 10), place < offset else { return nil }
                objects.append(place)
            }
            self.objects = objects
        }
    }

    private static func number(_ data: Data, _ at: Data.Index, _ count: Int) -> Int? {
        var end = at
        guard let number = digits(data, &end), end == at + count else { return nil }
        return number
    }

    /// The number at `at`, which goes on behind it; nil when there is none.
    private static func digits(_ data: Data, _ at: inout Data.Index) -> Int? {
        var number = 0, end = at
        while end < data.endIndex, end - at < 16, case let digit = data[end], digit >= 48, digit <= 57 {
            number = number * 10 + Int(digit - 48)
            end += 1
        }
        guard end > at else { return nil }
        at = end
        return number
    }

    /// Goes on behind `text`, if that is at `at`.
    private static func skip(_ data: Data, _ at: inout Data.Index, _ text: StaticString) -> Bool {
        let end = at + text.utf8CodeUnitCount
        guard end <= data.endIndex, data[at..<end].elementsEqual(UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)) else { return false }
        at = end
        return true
    }
}
