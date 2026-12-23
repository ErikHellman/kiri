import Foundation
#if canImport(zlib)
import zlib
#endif

/// The list of files of an installer package (`.pkg`), which is a xar
/// archive: a compressed XML text at its start.
enum InstallerPackage {
    static let magic = Array("xar!".utf8)
    /// A list larger than this isn't read.
    private static let limit = 64 << 20

    static func entries(size: Int64, read: (Int64, Int) throws -> Data) throws -> [ArchiveEntry] {
        let header = Fields([UInt8](try read(0, 28)), bigEndian: true)
        guard header.bytes.count == 28, header.bytes.starts(with: magic) else { throw ArchiveError.notAnArchive }
        let start = header.u16(4), packed = header.size(8), unpacked = header.size(16)
        guard packed <= limit, unpacked <= limit else { throw ArchiveError.unsupported("a list of files this long") }
        let bytes = [UInt8](try read(Int64(start), packed))
        guard bytes.count == packed else { throw ArchiveError.damaged("its list of files is missing") }
        #if canImport(zlib)
        var text = [UInt8](repeating: 0, count: unpacked), count = uLongf(unpacked)
        guard uncompress(&text, &count, bytes, uLong(packed)) == Z_OK else { throw ArchiveError.damaged("its list of files can’t be decompressed") }
        let list = List()
        let parser = XMLParser(data: Data(text.prefix(Int(count))))
        parser.delegate = list
        guard parser.parse() || !list.entries.isEmpty else { throw ArchiveError.damaged("its list of files can’t be read") }
        return list.entries
        #else
        throw ArchiveError.unsupported("an installer package here")
        #endif
    }

    #if canImport(zlib)
    /// `<file><name>…</name><type>…</type><data><size>…</size></data><file>…`
    private final class List: NSObject, XMLParserDelegate {
        var entries: [ArchiveEntry] = []
        private var elements: [String] = []
        /// The files that are open, one in another: their place in `entries`.
        private var open: [Int] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            elements.append(name)
            text = ""
            guard name == "file" else { return }
            if entries.count >= ArchiveReader.entryLimit || open.count > 500 { return parser.abortParsing() }
            open.append(entries.count)
            entries.append(ArchiveEntry(path: "", size: 0))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer {
                if !elements.isEmpty { elements.removeLast() }
                text = ""
            }
            if name == "file" { return _ = open.popLast() }
            guard let file = open.last else { return }
            let parent = elements.dropLast().last, value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch (parent, name) {
            case ("file", "name"):
                let folder = open.dropLast().last.map { entries[$0].path + "/" } ?? ""
                entries[file].path = folder + value
            case ("file", "type"):
                entries[file].isDirectory = value == "directory"
                entries[file].isLink = value == "symlink"
            case ("data", "size"): entries[file].size = Int64(value) ?? 0
            default: break
            }
        }
    }
    #endif
}
