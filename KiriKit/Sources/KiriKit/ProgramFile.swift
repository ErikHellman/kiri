import Foundation

// What a program or library is made of, for the symbol viewer: which
// processors it is for, the libraries it needs, and the functions and data
// it has, offers and uses (its symbols). Mach-O (macOS, iOS), ELF (Linux,
// Android), PE and COFF (Windows), and static libraries of any of them.
//
// The file is only read, never loaded or run. Every offset in it is
// checked against its size: a damaged file gives an error, or fewer symbols.

/// A function or a piece of data in a program.
public struct ProgramSymbol: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case function, data
        /// The file doesn't say (most of what a program uses from its libraries).
        case unknown
    }

    public enum Scope: Hashable, Sendable {
        /// Other programs can use it.
        case exported
        /// It is in another library.
        case imported
        /// Only the program itself uses it.
        case `internal`
    }

    /// Its name as the file has it ("_$s4Kiri3TabV", "?draw@@YAXXZ").
    public var name: String
    public var kind: Kind
    public var scope: Scope
    /// Where it is in memory once loaded. Nil for what is imported.
    public var address: UInt64?
    /// Where it is in the file. Nil for what is imported, and for data
    /// that is all zeros, which the file doesn't hold.
    public var fileOffset: Int?
    /// The library an imported one comes from, or the file of a static
    /// library that has it.
    public var library: String?

    public init(name: String, kind: Kind, scope: Scope, address: UInt64? = nil, fileOffset: Int? = nil, library: String? = nil) {
        self.name = name
        self.kind = kind
        self.scope = scope
        self.address = address
        self.fileOffset = fileOffset
        self.library = library
    }
}

/// A program for one kind of processor.
public struct ProgramImage: Equatable, Sendable {
    /// "arm64", "x86_64".
    public var architecture: String
    /// "Program", "Library", "Object file".
    public var type: String
    /// What more the file says of itself ("macOS 26.0 or later", ".NET").
    public var details: [String] = []
    /// The libraries it needs, as it names them.
    public var libraries: [String] = []
    public var symbols: [ProgramSymbol] = []
    /// Why its internal symbols aren't here, where they aren't.
    public var missing: Missing?
    /// It has more symbols than `ProgramFile.symbolLimit`.
    public var isCut = false

    public enum Missing: Equatable, Sendable {
        /// They were taken out of the file.
        case stripped
        /// They are in a file of their own (Windows programs).
        case inPDB
    }

    public init(architecture: String, type: String) {
        self.architecture = architecture
        self.type = type
    }
}

public enum ProgramError: Error, Equatable, CustomStringConvertible {
    case notAProgram
    case damaged

    public var description: String {
        switch self {
        case .notAProgram: "It isn’t a program or library Kiri can read."
        case .damaged: "It looks damaged, or it isn’t all there."
        }
    }
}

public final class ProgramFile: Sendable {
    /// More symbols than this aren't read.
    public static let symbolLimit = 1_000_000

    public let format: MediaKind.ProgramFormat
    /// The processors it is for: one, or several in a universal file.
    public let architectures: [String]
    private let parts: [BinarySlice]

    public init(url: URL) throws {
        let file = try HexFile(url: url)
        let whole = BinarySlice(file: file, range: 0..<file.size)
        let fat = try MachO.parts(of: whole)
        parts = fat?.map(\.slice) ?? [whole]
        guard let first = parts.first, let format = Self.format(of: first) else { throw ProgramError.notAProgram }
        self.format = fat != nil ? .machO : format
        architectures = fat?.map(\.architecture) ?? [""]
    }

    /// Reads the program for `architectures[index]`.
    public func image(_ index: Int = 0, isCancelled: () -> Bool = { false }) throws -> ProgramImage {
        guard parts.indices.contains(index) else { throw ProgramError.notAProgram }
        return try Self.image(of: parts[index], isCancelled: isCancelled)
    }

    static func format(of slice: BinarySlice) -> MediaKind.ProgramFormat? {
        let head = slice.head(MediaKind.headLength)
        if let format = MediaKind.programFormat(head) { return format }
        // The header of a Windows program is further in.
        if head.starts(with: [0x4D, 0x5A]) { return .pe }
        return MediaKind.isObjectFile(head) ? .coff : nil
    }

    static func image(of slice: BinarySlice, isCancelled: () -> Bool) throws -> ProgramImage {
        switch format(of: slice) {
        case .machO: try MachO.read(slice, isCancelled: isCancelled)
        case .elf: try ELF.read(slice, isCancelled: isCancelled)
        case .pe: try PE.read(slice, isCancelled: isCancelled)
        case .coff: try PE.readObject(slice, isCancelled: isCancelled)
        case .library: try StaticLibrary.read(slice, isCancelled: isCancelled)
        case nil: throw ProgramError.notAProgram
        }
    }
}

// MARK: Reading

/// A part of a file, read by offsets from its start.
struct BinarySlice: Sendable {
    let file: HexFile
    let range: Range<Int>

    var count: Int { range.count }

    /// The first bytes, fewer when there are no more.
    func head(_ length: Int) -> [UInt8] { file.bytes(range.lowerBound..<min(range.upperBound, range.lowerBound + length)) }

    /// `count` bytes from `offset` on, all of them or an error.
    func bytes(_ offset: Int, _ count: Int) throws -> [UInt8] {
        guard let part = part(offset, count) else { throw ProgramError.damaged }
        let bytes = file.bytes(part.range)
        guard bytes.count == count else { throw ProgramError.damaged }
        return bytes
    }

    func part(_ offset: Int, _ count: Int) -> BinarySlice? {
        guard offset >= 0, count >= 0, offset <= self.count, count <= self.count - offset else { return nil }
        return BinarySlice(file: file, range: range.lowerBound + offset..<range.lowerBound + offset + count)
    }

    /// `count` records of `size` bytes from `offset` on: as many of them
    /// as the file has, `ProgramFile.symbolLimit` at most.
    func records(_ offset: Int, count: Int, size: Int, bigEndian: Bool = false) -> (records: Fields, count: Int, isCut: Bool) {
        guard offset >= 0, offset <= self.count, count > 0 else { return (Fields([]), 0, false) }
        let wanted = min(count, ProgramFile.symbolLimit)
        let there = min(wanted, (self.count - offset) / size)
        return (Fields((try? bytes(offset, there * size)) ?? [], bigEndian: bigEndian), there, count > ProgramFile.symbolLimit)
    }

    /// A table of names; what is over 1 GB of it, or past the end of the
    /// file, isn't there.
    func names(_ offset: Int, _ count: Int) -> Fields {
        guard offset >= 0, offset <= self.count, count > 0 else { return Fields([]) }
        return Fields((try? bytes(offset, min(count, self.count - offset, 1 << 30))) ?? [])
    }
}

/// Numbers and names in bytes that were read. Past their end everything is zero.
struct Fields {
    let bytes: [UInt8]
    let bigEndian: Bool

    init(_ bytes: [UInt8], bigEndian: Bool = false) {
        self.bytes = bytes
        self.bigEndian = bigEndian
    }

    func u8(_ i: Int) -> Int { bytes.indices.contains(i) ? Int(bytes[i]) : 0 }

    func u16(_ i: Int) -> Int { Int(number(i, 2)) }
    func u32(_ i: Int) -> Int { Int(number(i, 4)) }
    func u64(_ i: Int) -> UInt64 { number(i, 8) }

    /// A 64-bit offset or size; one too large for any file is `Int.max`.
    func size(_ i: Int) -> Int { Int(clamping: u64(i)) }

    private func number(_ i: Int, _ width: Int) -> UInt64 {
        guard i >= 0, i <= bytes.count - width else { return 0 }
        var value: UInt64 = 0
        if bigEndian {
            for k in 0..<width { value = value << 8 | UInt64(bytes[i + k]) }
        } else {
            for k in (0..<width).reversed() { value = value << 8 | UInt64(bytes[i + k]) }
        }
        return value
    }

    /// The name that starts at `i` and ends at a zero, or after `limit` bytes.
    func name(_ i: Int, limit: Int = 1 << 16) -> String {
        guard i >= 0, i < bytes.count else { return "" }
        let end = min(bytes.count, i + min(limit, bytes.count - i))
        var j = i
        while j < end, bytes[j] != 0 { j += 1 }
        return String(decoding: bytes[i..<j], as: UTF8.self)
    }
}

/// A piece of a program: where it is in the file, and in memory.
struct ProgramSection {
    var address: UInt64
    var size: UInt64
    /// Nil when the file doesn't hold it (it starts as zeros).
    var offset: Int?
    var isCode: Bool

    /// Where `address` is in the file.
    func offset(of address: UInt64) -> Int? {
        guard let offset, address >= self.address, address - self.address < size else { return nil }
        let sum = offset.addingReportingOverflow(Int(clamping: address - self.address))
        return sum.overflow ? nil : sum.partialValue
    }
}

/// The sections of a program, looked up by address.
struct ProgramSections {
    private let sorted: [ProgramSection]

    init(_ sections: [ProgramSection]) {
        sorted = sections.filter { $0.size > 0 }.sorted { $0.address < $1.address }
    }

    func section(at address: UInt64) -> ProgramSection? {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle].address <= address { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let section = sorted[low - 1]
        return address - section.address < section.size ? section : nil
    }
}
