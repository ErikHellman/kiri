import Foundation

/// What a MIDI file says of the music in it: how long it is, how fast, and
/// the names of its tracks. (The notes are played by the Mac: `MIDIViewer`.)
public struct MIDIFile: Equatable, Sendable {
    /// A part of the music that has notes.
    public struct Track: Equatable, Sendable {
        /// Its own name, or that of its instrument. Nil when it has neither.
        public var name: String?
        public var notes: Int
    }

    public var title: String?
    public var tracks: [Track] = []
    /// In seconds.
    public var duration = 0.0
    /// Beats a minute, at the slowest and at the fastest.
    public var tempo: ClosedRange<Double> = 120...120
    /// "4/4", where the file says.
    public var timeSignature: String?

    /// A file larger than this isn't read. (An hour of music is some 100 KB.)
    static let largest = 64 << 20

    public init?(url: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= Self.largest,
              let data = try? Data(contentsOf: url) else { return nil }
        self.init([UInt8](data))
    }

    init?(_ bytes: [UInt8]) {
        let file = Fields(bytes, bigEndian: true)
        guard bytes.starts(with: "MThd".utf8), bytes.count >= 14 else { return nil }
        let division = file.u16(12)
        var reader = Reader(bytes: bytes)
        // (Later versions may have a longer header.)
        var at = 8 + file.u32(4)
        var number = 0
        while at + 8 <= bytes.count {
            let length = file.u32(at + 4), end = min(bytes.count, at + 8 + length)
            if Array(bytes[at..<at + 4]) == Array("MTrk".utf8) {
                reader.track(at + 8..<end, isFirst: number == 0)
                number += 1
            }
            at = at + 8 + length
        }
        guard number > 0 else { return nil }
        tracks = reader.tracks
        // The first track of most files has only the title.
        title = reader.title.flatMap { title in tracks.count == 1 && tracks[0].name == nil || !tracks.contains { $0.name == title } ? title : nil }
        timeSignature = reader.timeSignature
        measure(reader, division: division)
    }

    private mutating func measure(_ reader: Reader, division: Int) {
        // Ticks of a clock, whatever the tempo.
        if division & 0x8000 != 0 {
            let frames = 256 - division >> 8, ticks = Double(frames * (division & 0xFF))
            if ticks > 0 { duration = Double(reader.last) / ticks }
            return
        }
        guard division > 0 else { return }
        var seconds = 0.0, tick = 0, beat = 500_000.0
        var used: [Double] = []
        for change in reader.tempos.sorted(by: { $0.tick < $1.tick }) {
            if change.tick > tick { used.append(beat) }
            seconds += Double(change.tick - tick) / Double(division) * beat / 1_000_000
            tick = change.tick
            beat = Double(max(1, change.beat))
        }
        used.append(beat)
        duration = seconds + Double(max(0, reader.last - tick)) / Double(division) * beat / 1_000_000
        let speeds = used.map { 60_000_000 / $0 }
        if let slowest = speeds.min(), let fastest = speeds.max() { tempo = slowest...fastest }
    }

    /// "120 BPM", "92–140 BPM".
    public var tempoText: String {
        let low = Int(tempo.lowerBound.rounded()), high = Int(tempo.upperBound.rounded())
        return low == high ? "\(low) BPM" : "\(low)–\(high) BPM"
    }

    /// Goes through the events of the tracks.
    private struct Reader {
        let bytes: [UInt8]
        var tracks: [Track] = []
        var tempos: [(tick: Int, beat: Int)] = []
        /// The tick of the last event of any track.
        var last = 0
        var title: String?
        var timeSignature: String?

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func track(_ range: Range<Int>, isFirst: Bool) {
            var at = range.lowerBound, tick = 0, status = 0, notes = 0
            var name: String?, instrument: String?

            func number() -> Int {
                var value = 0
                for _ in 0..<4 where at < range.upperBound {
                    let byte = bytes[at]
                    at += 1
                    value = value << 7 | Int(byte & 0x7F)
                    if byte & 0x80 == 0 { break }
                }
                return value
            }

            while at < range.upperBound {
                tick += number()
                guard at < range.upperBound else { break }
                if bytes[at] & 0x80 != 0 {
                    status = Int(bytes[at])
                    at += 1
                }
                switch status {
                case 0xFF:
                    guard at < range.upperBound else { break }
                    let type = bytes[at]
                    at += 1
                    let length = number(), end = min(range.upperBound, at + length)
                    let content = bytes[at..<end]
                    at = end
                    switch type {
                    case 0x03: if name == nil { name = Self.text(content) }
                    case 0x04: if instrument == nil { instrument = Self.text(content) }
                    case 0x51: if content.count == 3 { tempos.append((tick, content.reduce(0) { $0 << 8 | Int($1) })) }
                    case 0x58:
                        if timeSignature == nil, content.count >= 2, let beats = content.first, content[content.startIndex + 1] < 8 {
                            timeSignature = "\(beats)/\(1 << Int(content[content.startIndex + 1]))"
                        }
                    case 0x2F: at = range.upperBound
                    default: break
                    }
                case 0xF0, 0xF7:
                    let length = number()
                    at = min(range.upperBound, at + length)
                case 0x80...0xEF:
                    // (A note at no volume is the end of one.)
                    if status & 0xF0 == 0x90, at + 1 < range.upperBound, bytes[at + 1] > 0 { notes += 1 }
                    at += status & 0xE0 == 0xC0 ? 1 : 2
                default: at += 1
                }
            }
            last = max(last, tick)
            if isFirst { title = name }
            if notes > 0 { tracks.append(Track(name: name ?? instrument, notes: notes)) }
        }

        private static func text(_ bytes: ArraySlice<UInt8>) -> String? {
            let text = (String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return text.isEmpty ? nil : String(text.prefix(200))
        }
    }
}
