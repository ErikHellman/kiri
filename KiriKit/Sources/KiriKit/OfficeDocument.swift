import Foundation

/// A document of Word, Excel, PowerPoint, Pages, Numbers or Keynote
/// (`MediaKind.document`), which macOS Quick Look draws for Kiri.
public struct DocumentFormat: Equatable, Hashable, Sendable {
    /// What kind of document it is, whichever app made it.
    public enum Family: String, Sendable { case word, spreadsheet, slides }

    /// How the file is built, from its first bytes.
    public enum Container: String, Sendable {
        /// A zip of XML (Office since 2007) or of iWork's own files.
        case zip
        /// An OLE compound file: Office 97–2003, or a newer Office file with
        /// a password.
        case ole
    }

    public let family: Family
    /// The app's name, for the status bar and telemetry: "Word", "Excel",
    /// "PowerPoint", "Pages", "Numbers" or "Keynote".
    public let name: String
    public let container: Container

    public init(family: Family, name: String, container: Container) {
        self.family = family
        self.name = name
        self.container = container
    }

    /// Made by Pages, Numbers or Keynote.
    public var isIWork: Bool { name == "Pages" || name == "Numbers" || name == "Keynote" }

    static let oleMagic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private static let word = (Family.word, "Word"), excel = (Family.spreadsheet, "Excel"), powerPoint = (Family.slides, "PowerPoint")

    /// Formats that are a zip. With a password, those of Office are an OLE
    /// file instead.
    private static let zipOffice: [String: (Family, String)] = [
        "docx": word, "docm": word, "dotx": word, "dotm": word,
        "xlsx": excel, "xlsm": excel, "xltx": excel, "xltm": excel,
        "pptx": powerPoint, "pptm": powerPoint, "ppsx": powerPoint, "ppsm": powerPoint, "potx": powerPoint, "potm": powerPoint,
    ]
    private static let iWork: [String: (Family, String)] = [
        "pages": (.word, "Pages"), "numbers": (.spreadsheet, "Numbers"), "key": (.slides, "Keynote"),
    ]
    private static let oleOffice: [String: (Family, String)] = [
        "doc": word, "dot": word, "xls": excel, "xlt": excel, "ppt": powerPoint, "pps": powerPoint, "pot": powerPoint,
    ]

    /// The document a file of this kind of container is by its extension
    /// (lowercase), or nil: the bytes say only that it is a zip or an OLE
    /// file, which many other files are.
    static func of(ext: String, container: Container) -> DocumentFormat? {
        let found = switch container {
        case .zip: zipOffice[ext] ?? iWork[ext]
        case .ole: oleOffice[ext] ?? zipOffice[ext]
        }
        return found.map { DocumentFormat(family: $0.0, name: $0.1, container: container) }
    }

    /// From the name alone, for the sidebar's icons. `.key` is as often a
    /// private key and `.dot` a Graphviz graph, both text: they keep the
    /// icon of text.
    static func guess(ext: String) -> DocumentFormat? {
        guard ext != "key", ext != "dot" else { return nil }
        return of(ext: ext, container: .zip) ?? of(ext: ext, container: .ole)
    }
}

/// Why Quick Look can't show a document.
public enum DocumentProblem: Equatable, Sendable {
    /// The file is cut short, or isn't what its name says.
    case damaged
    /// From before Office 97: the version, as people know it ("Word 6").
    case tooOld(String)
}

/// Quick Look says nothing when it can't draw a document: it shows the
/// file's icon. So Kiri looks first, for what is known to fail: a file
/// without a readable list of its parts, and the formats from before
/// Office 97. A file it is not sure of has no problem (Quick Look tries).
public struct DocumentCheck: Equatable, Sendable {
    public var problem: DocumentProblem?
    /// An iWork file from before 2013 with the PDF that its app drew of it:
    /// Quick Look shows that PDF, instead of the document.
    public var showsOwnPDF = false

    public init(problem: DocumentProblem? = nil, showsOwnPDF: Bool = false) {
        self.problem = problem
        self.showsOwnPDF = showsOwnPDF
    }

    public init(of url: URL, format: DocumentFormat) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        func read(_ offset: Int64, _ count: Int) throws -> Data {
            guard let offset = UInt64(exactly: offset), count >= 0 else { return Data() }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        switch format.container {
        case .zip: self = Self.zip(size: size, format: format, read: read)
        case .ole: problem = try Self.oleProblem(size: size, format: format, read: read)
        }
    }

    private static func zip(size: Int64, format: DocumentFormat, read: (Int64, Int) throws -> Data) -> DocumentCheck {
        do {
            let paths = try ZipDirectory.entries(size: size, read: read).map { $0.path.lowercased() }
            // Every Office file has this part (OPC); every iWork file an
            // index, whose name and place have changed with the versions.
            let known = format.isIWork ? paths.contains { $0.contains("index") } : paths.contains("[content_types].xml")
            return DocumentCheck(problem: known ? nil : .damaged,
                                 showsOwnPDF: format.isIWork && paths.contains { $0.hasSuffix("quicklook/preview.pdf") })
        } catch ArchiveError.unsupported {
            return DocumentCheck()
        } catch {
            return DocumentCheck(problem: .damaged)
        }
    }

    private static func oleProblem(size: Int64, format: DocumentFormat, read: (Int64, Int) throws -> Data) throws -> DocumentProblem? {
        guard let file = try CompoundFile(size: size, read: read) else { return .damaged }
        // A newer Office file with a password: Quick Look asks for it.
        if file.stream("EncryptedPackage") != nil { return nil }
        let main = switch format.family {
        case .word: "WordDocument"
        case .spreadsheet: "Workbook"
        case .slides: "PowerPoint Document"
        }
        guard let stream = file.stream(main) else {
            // Excel 5 and 95 call it Book.
            if format.family == .spreadsheet, file.stream("Book") != nil { return .tooOld("Excel 95 or older") }
            return file.isComplete ? .damaged : nil
        }
        // Word's version is in the first bytes: 193 is Word 97.
        if format.family == .word, let offset = file.offset(of: stream) {
            let head = [UInt8](try read(offset, 4))
            if head.count == 4, head[0] == 0xEC || head[0] == 0xDC, head[1] == 0xA5 {
                let version = Int(head[2]) | Int(head[3]) << 8
                if version < 193 { return .tooOld("Word 95 or older") }
            }
        }
        return nil
    }
}

/// The list of streams in an OLE compound file, the container of Office
/// 97–2003. Only the list is read, within limits: the file can say anything.
struct CompoundFile {
    struct Stream: Equatable {
        let name: String
        let start: UInt32
        let size: Int64
    }

    /// Streams smaller than this are in pieces of 64 bytes inside a stream
    /// of their own (the root entry's).
    private static let miniStreamLimit: Int64 = 4096
    private static let miniSectorSize = 64
    /// Of that stream, only so many sectors are followed.
    private static let miniChainLimit = 1024
    /// A list longer than this (32,768 streams) is read only so far.
    private static let directoryLimit = 4 << 20

    let streams: [Stream]
    /// The whole list was read: a stream not in it isn't in the file.
    let isComplete: Bool
    private let sectorSize: Int
    /// The sectors of the small streams' stream, as far as they were followed.
    private let miniChain: [UInt32]

    /// Nil when the header or the list can't be read.
    init?(size: Int64, read: (Int64, Int) throws -> Data) throws {
        let header = [UInt8](try read(0, 512))
        guard header.count == 512, header.starts(with: DocumentFormat.oleMagic) else { return nil }
        let shift = Int(header[30]) | Int(header[31]) << 8
        guard shift == 9 || shift == 12 else { return nil }
        let sectorSize = 1 << shift
        self.sectorSize = sectorSize
        func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
            UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
        func sector(_ n: UInt32) throws -> [UInt8]? {
            // (Sector 0 comes after the header, which takes one sector.)
            let offset = (Int64(n) + 1) * Int64(sectorSize)
            guard offset < size else { return nil }
            let data = [UInt8](try read(offset, sectorSize))
            return data.isEmpty ? nil : data + [UInt8](repeating: 0, count: sectorSize - data.count)
        }
        // The sectors that hold the chains: the first 109 are named in the
        // header. A longer file names more elsewhere, which aren't read.
        let perSector = UInt32(sectorSize / 4)
        var table: [UInt32: [UInt8]] = [:]
        func next(_ n: UInt32) throws -> UInt32? {
            let index = n / perSector
            guard index < 109 else { return nil }
            if table[index] == nil { table[index] = try sector(u32(header, 76 + 4 * Int(index))) }
            return table[index].map { u32($0, 4 * Int(n % perSector)) }
        }

        let endOfChain: UInt32 = 0xFFFF_FFFE
        var streams: [Stream] = []
        var complete = false
        var miniStart: UInt32?
        var at = u32(header, 48)
        var seen: Set<UInt32> = []
        while seen.count * sectorSize < Self.directoryLimit, seen.insert(at).inserted, let block = try sector(at) {
            for entry in stride(from: 0, to: sectorSize, by: 128) {
                if block[entry + 66] == 5 { miniStart = u32(block, entry + 116) }
                guard block[entry + 66] == 2 else { continue }
                let length = Int(block[entry + 64]) | Int(block[entry + 65]) << 8
                guard (2...64).contains(length), length % 2 == 0 else { continue }
                let units = stride(from: entry, to: entry + length - 2, by: 2).map { UInt16(block[$0]) | UInt16(block[$0 + 1]) << 8 }
                streams.append(Stream(name: String(decoding: units, as: UTF16.self), start: u32(block, entry + 116),
                                      size: Int64(u32(block, entry + 120))))
            }
            guard let following = try next(at) else { break }
            if following == endOfChain { complete = true; break }
            at = following
        }
        guard !seen.isEmpty, !(streams.isEmpty && !complete) else { return nil }
        self.streams = streams
        isComplete = complete
        var chain: [UInt32] = []
        while let sector = miniStart, sector < 0xFFFF_FFFA, chain.count < Self.miniChainLimit {
            chain.append(sector)
            miniStart = try next(sector)
        }
        miniChain = chain
    }

    /// By name, in any case (as Office finds them).
    func stream(_ name: String) -> Stream? { streams.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    /// Where in the file a stream starts, or nil when that isn't known.
    func offset(of stream: Stream) -> Int64? {
        func offset(_ sector: UInt32) -> Int64 { (Int64(sector) + 1) * Int64(sectorSize) }
        if stream.size >= Self.miniStreamLimit { return offset(stream.start) }
        let position = Int64(stream.start) * Int64(Self.miniSectorSize)
        guard let index = Int(exactly: position / Int64(sectorSize)), miniChain.indices.contains(index) else { return nil }
        return offset(miniChain[index]) + position % Int64(sectorSize)
    }
}
