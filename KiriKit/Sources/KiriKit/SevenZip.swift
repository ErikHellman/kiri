import Foundation

/// The list of files of a 7z archive. It is at the end of the file, and
/// mostly compressed itself (LZMA), so this has a decoder for that. The
/// files in the archive are never unpacked.
enum SevenZip {
    static let magic: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    /// A list larger than this (some hundreds of thousands of files) isn't read.
    private static let limit = 128 << 20

    /// `read` gives the bytes at a place in the file.
    static func entries(size: Int64, read: (Int64, Int) throws -> Data) throws -> [ArchiveEntry] {
        let start = Fields([UInt8](try read(0, 32)))
        guard start.bytes.count == 32, start.bytes.starts(with: magic) else { throw ArchiveError.notAnArchive }
        let offset = start.size(12), length = start.size(20)
        // An archive of nothing has no list.
        if length == 0 { return [] }
        guard length <= limit else { throw ArchiveError.unsupported("a list of files this long") }
        guard offset <= Int(size) - 32 - length else { throw ArchiveError.damaged("its list of files is missing") }
        var bytes = [UInt8](try read(Int64(32 + offset), length))
        // Compressed, perhaps more than once.
        for _ in 0..<4 {
            var reader = Reader(bytes)
            switch try reader.byte() {
            case 0x01: return try reader.header()
            case 0x17:
                let streams = try reader.streams()
                bytes = try unpack(streams, size: size, read: read)
            default: throw ArchiveError.damaged("its list of files can’t be read")
            }
        }
        throw ArchiveError.damaged("its list of files can’t be read")
    }

    private static func unpack(_ streams: Streams, size: Int64, read: (Int64, Int) throws -> Data) throws -> [UInt8] {
        guard let folder = streams.folders.first, let packed = streams.packed.first, let unpacked = folder.size else {
            throw ArchiveError.damaged("its list of files can’t be read")
        }
        guard packed <= limit, unpacked <= limit else { throw ArchiveError.unsupported("a list of files this long") }
        guard streams.position <= Int(size) - 32 - packed else { throw ArchiveError.damaged("its list of files is missing") }
        if folder.coders.contains(where: { $0.id.starts(with: [0x06, 0xF1]) }) { throw ArchiveError.unsupported("a 7z archive with encrypted file names") }
        guard folder.coders.count == 1, let coder = folder.coders.first else { throw ArchiveError.unsupported("this way to compress a list of files") }
        let bytes = [UInt8](try read(Int64(32 + streams.position), packed))
        guard bytes.count == packed else { throw ArchiveError.damaged("its list of files is missing") }
        switch coder.id {
        case [0x00]: return bytes
        case [0x03, 0x01, 0x01]: return try LZMA.decode(bytes, properties: coder.properties, size: unpacked)
        default: throw ArchiveError.unsupported("this way to compress a list of files")
        }
    }

    private struct Coder {
        var id: [UInt8]
        var properties: [UInt8]
    }

    /// What is compressed together: one file or many.
    private struct Folder {
        var coders: [Coder]
        /// The unpacked size of each coder's output, and which is the last one's.
        var sizes: [Int] = []
        var outputs = 1
        var main = 0
        var hasDigest = false
        var size: Int? { sizes.indices.contains(main) ? sizes[main] : nil }
    }

    private struct Streams {
        var position = 0
        var packed: [Int] = []
        var folders: [Folder] = []
        /// The unpacked size of each file that isn't empty.
        var files: [Int] = []
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        private static let damaged = ArchiveError.damaged("its list of files is broken")

        mutating func byte() throws -> UInt8 {
            guard at < bytes.count else { throw Self.damaged }
            at += 1
            return bytes[at - 1]
        }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= bytes.count - at else { throw Self.damaged }
            at += count
            return bytes[at - count..<at]
        }

        /// The ones at the start of the first byte say how many follow.
        mutating func number() throws -> Int {
            let first = UInt64(try byte())
            var mask: UInt64 = 0x80, value: UInt64 = 0
            for i in 0..<8 {
                if first & mask == 0 {
                    value |= (first & (mask - 1)) << (8 * UInt64(i))
                    break
                }
                value |= UInt64(try byte()) << (8 * UInt64(i))
                mask >>= 1
            }
            guard let number = Int(exactly: value) else { throw Self.damaged }
            return number
        }

        /// A number of things, of which each takes a bit or more.
        mutating func count() throws -> Int {
            let count = try number()
            guard count <= ArchiveReader.entryLimit else { throw ArchiveError.unsupported("archives of more than \(ArchiveReader.entryLimit.formatted()) files") }
            return count
        }

        mutating func bits(_ count: Int) throws -> [Bool] {
            let packed = Array(try take((count + 7) / 8))
            return (0..<count).map { packed[$0 / 8] & (0x80 >> UInt8($0 % 8)) != 0 }
        }

        /// Bits, unless a first byte says that all are set.
        mutating func bitsOrAll(_ count: Int) throws -> [Bool] {
            try byte() != 0 ? Array(repeating: true, count: count) : try bits(count)
        }

        /// Checksums, which aren't needed for the list.
        mutating func digests(_ count: Int) throws -> [Bool] {
            let defined = try bitsOrAll(count)
            _ = try take(4 * defined.filter(\.self).count)
            return defined
        }

        mutating func streams() throws -> Streams {
            var streams = Streams()
            var parts: [Int]?
            while true {
                switch try number() {
                case 0x00:
                    if parts == nil { streams.files = streams.folders.compactMap(\.size) }
                    return streams
                case 0x06:
                    streams.position = try number()
                    let count = try count()
                    while case let id = try number(), id != 0 {
                        if id == 0x09 { for _ in 0..<count { streams.packed.append(try number()) } } else if id == 0x0A { _ = try digests(count) } else { throw Self.damaged }
                    }
                case 0x07: streams.folders = try folders()
                case 0x08:
                    let found = try files(in: streams.folders)
                    streams.files = found
                    parts = found
                default: throw Self.damaged
                }
            }
        }

        private mutating func folders() throws -> [Folder] {
            guard try number() == 0x0B else { throw Self.damaged }
            let count = try count()
            guard try byte() == 0 else { throw Self.damaged }
            var folders: [Folder] = []
            for _ in 0..<count { folders.append(try folder()) }
            while case let id = try number(), id != 0 {
                if id == 0x0C {
                    for i in folders.indices { for _ in 0..<folders[i].outputs { folders[i].sizes.append(try number()) } }
                } else if id == 0x0A {
                    for (i, defined) in try digests(count).enumerated() { folders[i].hasDigest = defined }
                } else { throw Self.damaged }
            }
            return folders
        }

        private mutating func folder() throws -> Folder {
            let count = try number()
            guard (1...32).contains(count) else { throw Self.damaged }
            var folder = Folder(coders: [])
            var inputs = 0, outputs = 0
            for _ in 0..<count {
                let flags = try byte()
                let id = Array(try take(Int(flags & 0x0F)))
                var (ins, outs) = (1, 1)
                if flags & 0x10 != 0 { (ins, outs) = (try number(), try number()) }
                guard ins <= 32, outs <= 32 else { throw Self.damaged }
                inputs += ins
                outputs += outs
                folder.coders.append(Coder(id: id, properties: flags & 0x20 != 0 ? Array(try take(try number())) : []))
            }
            guard outputs >= 1, inputs >= outputs - 1 else { throw Self.damaged }
            // Which coder's output is another's input: the one that is none's is the last.
            var bound = Set<Int>()
            for _ in 0..<outputs - 1 {
                _ = try number()
                bound.insert(try number())
            }
            let packed = inputs - (outputs - 1)
            if packed > 1 { for _ in 0..<packed { _ = try number() } }
            folder.outputs = outputs
            folder.main = (0..<outputs).last { !bound.contains($0) } ?? 0
            return folder
        }

        private mutating func files(in folders: [Folder]) throws -> [Int] {
            var counts = Array(repeating: 1, count: folders.count), sizes: [Int]?
            func whole() -> [Int] { zip(counts, folders).flatMap { count, folder in count == 1 ? [folder.size ?? 0] : Array(repeating: 0, count: count) } }
            while true {
                switch try number() {
                case 0x00: return sizes ?? whole()
                case 0x0D:
                    var total = 0
                    for i in counts.indices {
                        counts[i] = try count()
                        total += counts[i]
                        guard total <= ArchiveReader.entryLimit else { throw Self.damaged }
                    }
                case 0x09:
                    var found: [Int] = []
                    for (count, folder) in zip(counts, folders) where count > 0 {
                        // (The last one's is what is left.)
                        var left = folder.size ?? 0
                        for _ in 0..<count - 1 {
                            let size = try number()
                            guard size <= left else { throw Self.damaged }
                            found.append(size)
                            left -= size
                        }
                        found.append(left)
                    }
                    sizes = found
                case 0x0A:
                    let unknown = zip(counts, folders).reduce(0) { $0 + ($1.0 == 1 && $1.1.hasDigest ? 0 : $1.0) }
                    _ = try digests(unknown)
                default: throw Self.damaged
                }
            }
        }

        mutating func header() throws -> [ArchiveEntry] {
            var sizes: [Int] = []
            while true {
                switch try number() {
                case 0x00: return []
                case 0x02:
                    // Properties of the archive: none are known.
                    while try number() != 0 { _ = try take(try number()) }
                case 0x03: _ = try streams()
                case 0x04: sizes = try streams().files
                case 0x05: return try list(sizes)
                default: throw Self.damaged
                }
            }
        }

        private mutating func list(_ sizes: [Int]) throws -> [ArchiveEntry] {
            let count = try count()
            var names: [String] = [], isEmpty = Array(repeating: false, count: count), isFile: [Bool] = []
            var modes = Array(repeating: UInt32(0), count: count)
            while case let id = try number(), id != 0 {
                let length = try number()
                var part = Reader(Array(try take(length)))
                switch id {
                case 0x0E: isEmpty = try part.bits(count)
                case 0x0F: isFile = try part.bits(isEmpty.filter(\.self).count)
                case 0x11:
                    guard try part.byte() == 0 else { throw Self.damaged }
                    names = part.names(count)
                case 0x15:
                    let defined = try part.bitsOrAll(count)
                    guard try part.byte() == 0 else { throw Self.damaged }
                    for i in 0..<count where defined[i] { modes[i] = UInt32(Fields(Array(try part.take(4))).u32(0)) }
                default: break
                }
            }
            guard names.count == count else { throw Self.damaged }
            var entries: [ArchiveEntry] = [], next = 0, empty = 0
            entries.reserveCapacity(count)
            for i in 0..<count {
                // (Archives made on Unix have the file's mode in the upper half.)
                let isLink = modes[i] & 0x8000 != 0 && modes[i] >> 16 & 0xF000 == 0xA000
                if isEmpty[i] {
                    let file = isFile.indices.contains(empty) && isFile[empty]
                    empty += 1
                    entries.append(ArchiveEntry(path: names[i], size: 0, isDirectory: !file && !isLink, isLink: isLink))
                } else {
                    entries.append(ArchiveEntry(path: names[i], size: isLink ? 0 : Int64(sizes.indices.contains(next) ? sizes[next] : 0), isLink: isLink))
                    next += 1
                }
            }
            return entries
        }

        /// UTF-16, each with a zero at its end.
        private mutating func names(_ count: Int) -> [String] {
            var names: [String] = [], units: [UInt16] = []
            while names.count < count, at + 1 < bytes.count {
                let unit = UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
                at += 2
                if unit == 0 {
                    names.append(String(decoding: units, as: UTF16.self))
                    units.removeAll(keepingCapacity: true)
                } else { units.append(unit) }
            }
            return names
        }
    }
}

/// Unpacks LZMA (the first version, as 7z packs its lists of files with).
struct LZMA {
    private var input: [UInt8]
    private var at = 5
    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0
    private var out: [UInt8] = []

    static func decode(_ input: [UInt8], properties: [UInt8], size: Int) throws -> [UInt8] {
        guard properties.count >= 5, properties[0] < 9 * 5 * 5, input.count >= 5, size >= 0 else { throw damaged }
        var decoder = LZMA(input: input)
        return try decoder.run(lc: Int(properties[0]) % 9, lp: Int(properties[0]) / 9 % 5, pb: Int(properties[0]) / 45, size: size)
    }

    private static let damaged = ArchiveError.damaged("its list of files can’t be decompressed")

    private init(input: [UInt8]) {
        self.input = input
        for byte in input[1..<5] { code = code << 8 | UInt32(byte) }
    }

    /// The chances of a bit being 0, of 2048, that every bit read adjusts.
    private typealias Chances = [UInt16]
    private static func chances(_ count: Int) -> Chances { Chances(repeating: 1024, count: count) }

    private mutating func normalize() throws {
        guard range < 1 << 24 else { return }
        // (Some more than there is, as the last bits may need, are zeros.)
        guard at < input.count + 8 else { throw Self.damaged }
        range <<= 8
        code = code << 8 | UInt32(at < input.count ? input[at] : 0)
        at += 1
    }

    private mutating func bit(_ chances: inout Chances, _ i: Int) throws -> Int {
        try normalize()
        let chance = UInt32(chances[i]), bound = (range >> 11) * chance
        if code < bound {
            range = bound
            chances[i] += UInt16((2048 - chance) >> 5)
            return 0
        }
        range -= bound
        code -= bound
        chances[i] -= UInt16(chance >> 5)
        return 1
    }

    private mutating func plainBits(_ count: Int) throws -> Int {
        var value = 0
        for _ in 0..<count {
            try normalize()
            range >>= 1
            let isSet = code >= range
            if isSet { code -= range }
            value = value << 1 | (isSet ? 1 : 0)
        }
        return value
    }

    private mutating func tree(_ chances: inout Chances, _ base: Int, bits: Int) throws -> Int {
        var node = 1
        for _ in 0..<bits { node = node << 1 | (try bit(&chances, base + node)) }
        return node - 1 << bits
    }

    /// The lowest bit first.
    private mutating func reversed(_ chances: inout Chances, _ base: Int, bits: Int) throws -> Int {
        var node = 1, value = 0
        for i in 0..<bits {
            let bit = try bit(&chances, base + node)
            node = node << 1 | bit
            value |= bit << i
        }
        return value
    }

    private struct Lengths {
        var choice = LZMA.chances(2)
        var low = LZMA.chances(16 << 3)
        var middle = LZMA.chances(16 << 3)
        var high = LZMA.chances(256)
    }

    private mutating func length(_ lengths: inout Lengths, _ position: Int) throws -> Int {
        if try bit(&lengths.choice, 0) == 0 { return 2 + (try tree(&lengths.low, position << 3, bits: 3)) }
        if try bit(&lengths.choice, 1) == 0 { return 10 + (try tree(&lengths.middle, position << 3, bits: 3)) }
        return 18 + (try tree(&lengths.high, 0, bits: 8))
    }

    private mutating func run(lc: Int, lp: Int, pb: Int, size: Int) throws -> [UInt8] {
        var literals = Self.chances(0x300 << (lc + lp))
        var isMatch = Self.chances(12 << 4), isRepeat = Self.chances(12), isRepeat0 = Self.chances(12)
        var isRepeat1 = Self.chances(12), isRepeat2 = Self.chances(12), isRepeat0Long = Self.chances(12 << 4)
        var slots = Self.chances(4 << 6), places = Self.chances(128), low = Self.chances(16)
        var matches = Lengths(), repeats = Lengths()
        var state = 0, rep = [0, 0, 0, 0]
        out.reserveCapacity(size)

        while out.count < size {
            let position = out.count & (1 << pb - 1)
            if try bit(&isMatch, state << 4 + position) == 0 {
                // A byte, told by the one before it and, after a match, by
                // the one that the match would go on with.
                let before = Int(out.last ?? 0)
                let base = 0x300 * ((out.count & (1 << lp - 1)) << lc + before >> (8 - lc))
                var symbol = 1
                if state >= 7 {
                    var match = Int(out[out.count - rep[0] - 1])
                    while symbol < 0x100 {
                        let matchBit = match >> 7 & 1
                        match <<= 1
                        let bit = try bit(&literals, base + (1 + matchBit) << 8 + symbol)
                        symbol = symbol << 1 | bit
                        if bit != matchBit { break }
                    }
                }
                while symbol < 0x100 { symbol = symbol << 1 | (try bit(&literals, base + symbol)) }
                out.append(UInt8(symbol & 0xFF))
                state = state < 4 ? 0 : state < 10 ? state - 3 : state - 6
                continue
            }
            var length: Int
            if try bit(&isRepeat, state) == 0 {
                rep = [0, rep[0], rep[1], rep[2]]
                length = try self.length(&matches, position)
                state = state < 7 ? 7 : 10
                let slot = try tree(&slots, min(length - 2, 3) << 6, bits: 6)
                if slot < 4 { rep[0] = slot } else {
                    let bits = slot >> 1 - 1
                    var distance = (2 | slot & 1) << bits
                    if slot < 14 {
                        distance += try reversed(&places, distance - slot, bits: bits)
                    } else {
                        distance += try plainBits(bits - 4) << 4
                        distance += try reversed(&low, 0, bits: 4)
                    }
                    rep[0] = distance
                }
                // The mark of the end.
                if rep[0] == 0xFFFF_FFFF { break }
            } else {
                if try bit(&isRepeat0, state) == 0 {
                    if try bit(&isRepeat0Long, state << 4 + position) == 0 {
                        guard rep[0] < out.count else { throw Self.damaged }
                        out.append(out[out.count - rep[0] - 1])
                        state = state < 7 ? 9 : 11
                        continue
                    }
                } else if try bit(&isRepeat1, state) == 0 {
                    rep = [rep[1], rep[0], rep[2], rep[3]]
                } else if try bit(&isRepeat2, state) == 0 {
                    rep = [rep[2], rep[0], rep[1], rep[3]]
                } else {
                    rep = [rep[3], rep[0], rep[1], rep[2]]
                }
                length = try self.length(&repeats, position)
                state = state < 7 ? 8 : 11
            }
            guard rep[0] < out.count else { throw Self.damaged }
            length = min(length, size - out.count)
            for _ in 0..<length { out.append(out[out.count - rep[0] - 1]) }
        }
        guard out.count == size else { throw Self.damaged }
        return out
    }
}
