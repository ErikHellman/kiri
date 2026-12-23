import Foundation
import Testing
@testable import KiriKit

@Suite struct MIDIFileTests {
    private func chunk(_ name: String, _ content: [UInt8]) -> [UInt8] {
        Array(name.utf8) + (0..<4).reversed().map { UInt8(truncatingIfNeeded: content.count >> ($0 * 8)) } + content
    }

    private func meta(_ type: UInt8, _ content: [UInt8]) -> [UInt8] { [0, 0xFF, type, UInt8(content.count)] + content }

    /// Two beats at 120, then two at 60.
    private var song: [UInt8] {
        chunk("MThd", [0, 1, 0, 3, 0, 96])
            + chunk("MTrk", meta(3, Array("A Song".utf8)) + meta(0x58, [3, 2, 24, 8]) + meta(0x51, [0x07, 0xA1, 0x20])
                + [0x81, 0x40, 0xFF, 0x51, 3, 0x0F, 0x42, 0x40] + meta(0x2F, []))
            // A note of four beats, whose end has the status of its start.
            + chunk("MTrk", meta(4, Array("Piano".utf8)) + [0, 0xC0, 0, 0, 0x90, 60, 64, 0x83, 0x00, 60, 0] + meta(0x2F, []))
            + chunk("MTrk", [0, 0xF0, 3, 1, 2, 0xF7, 0, 0x99, 36, 100] + meta(0x2F, []))
    }

    @Test func readsWhatTheFileSays() throws {
        let file = try #require(MIDIFile(song))
        #expect(file.title == "A Song" && file.timeSignature == "3/4")
        #expect(file.tracks == [.init(name: "Piano", notes: 1), .init(name: nil, notes: 1)])
        #expect(abs(file.duration - 3) < 0.001, "\(file.duration)")
        #expect(file.tempoText == "60–120 BPM")
    }

    @Test func readsAFileWithoutATempo() throws {
        let file = try #require(MIDIFile(chunk("MThd", [0, 0, 0, 1, 0, 96]) + chunk("MTrk", meta(3, Array("Solo".utf8)) + [0, 0x90, 60, 64, 0x60, 60, 0])))
        #expect(file.tempoText == "120 BPM" && abs(file.duration - 0.5) < 0.001 && file.tracks.first?.name == "Solo" && file.title == nil)
    }

    @Test func refusesWhatIsNone() {
        #expect(MIDIFile(Array("MThd".utf8)) == nil)
        #expect(MIDIFile(chunk("MThd", [0, 1, 0, 3, 0, 96])) == nil)
        for length in 0..<song.count { _ = MIDIFile(Array(song.prefix(length))) }
    }
}

@Suite struct LineHighlighterTests {
    private func kinds(_ text: String, _ language: Language) -> [String] {
        let units = Array(text.utf16)
        return FallbackHighlighter.spans(in: text, language: language).map { "\($0.kind.rawValue):\(String(decoding: units[$0.range], as: UTF16.self))" }
    }

    @Test func colorsPatches() {
        #expect(kinds("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same\n", .diff)
            == ["heading:--- a/x", "heading:+++ b/x", "function:@@ -1 +1 @@", "tag:-old", "string:+new"])
    }

    @Test func colorsScriptsOfWindows() {
        #expect(kinds("@echo off\nREM hello\n:start\nif exist %HOME% goto start\n", .batch)
            == ["keyword:echo", "comment:REM hello", "heading::start", "keyword:if", "keyword:exist", "property:%HOME%", "keyword:goto", "keyword:start"])
        #expect(kinds("foreach ($a in 1) { Get-Item -Path 'x' } # end", .powershell)
            == ["keyword:foreach", "property:$a", "keyword:in", "number:1", "function:Get-Item", "attribute:-Path", "string:'x'", "comment:# end"])
    }

    @Test func colorsFields() {
        #expect(kinds("BEGIN:VEVENT\r\nDTSTART;TZID=\"a:b\":2026\r\n more:text", .calendar)
            == ["keyword:BEGIN", "punctuation::", "type:VEVENT\r", "property:DTSTART", "attribute:;TZID=\"a:b\"", "punctuation::"])
        #expect(kinds("Subject: Hi: there\r\n\r\nNot: a field\r\n> quoted", .email) == ["property:Subject", "punctuation::", "comment:> quoted"])
    }

    @Test func colorsOnlyTheRangeAsked() {
        let spans = FallbackHighlighter.spans(in: "+one\n+two\n+three", language: .diff, range: 5..<9)
        #expect(spans == [SyntaxSpan(5..<9, .string)])
    }

    @Test func knowsMoreFiles() {
        for (name, language) in [("a.gltf", Language.json), ("b.ipynb", .json), ("c.uproject", .json), ("d.vcxproj", .xml), ("e.slnx", .xml), ("f.rss", .xml),
                                 ("g.patch", .diff), ("h.BAT", .batch), ("i.ps1", .powershell), ("j.ics", .calendar), ("k.eml", .email)] {
            #expect(Language.detect(fileName: name) == language)
        }
    }

    @Test func knowsMoreSounds() {
        func kind(_ bytes: [UInt8], _ name: String) -> MediaKind? { MediaKind.detect(fileName: name, head: Data(bytes)) }
        func ogg(_ codec: String) -> [UInt8] {
            var page: [UInt8] = Array("OggS".utf8)
            page += [UInt8](repeating: 0, count: 22)
            page += [1, 19]
            page += Array(codec.utf8)
            return page
        }
        #expect(kind(ogg("OpusHead"), "a.opus") == .video("Opus"))
        #expect(kind(ogg("\u{1}vorbis"), "a.ogg") == .video("Ogg Vorbis"))
        #expect(kind([0xFF, 0xF1, 0x50, 0x80, 0, 0], "a.aac") == .video("AAC"))
        #expect(kind([0xFF, 0xFD, 0x50, 0x80, 0, 0], "a.mp2") == .video("MP2"))
        #expect(kind([0x0B, 0x77, 0x50, 0x80, 0, 0], "a.ac3") == .video("AC-3"))
        #expect(kind(Array(".snd".utf8) + [0, 0, 0, 24], "a.au") == .video("AU"))
        #expect(kind(song, "a.mid") == .midi)
        // UTF-16 text starts with the same byte as a sound.
        #expect(kind([0xFF, 0xFE, 0x41, 0], "a.txt") == nil)
    }

    private var song: [UInt8] { Array("MThd".utf8) + [0, 0, 0, 6, 0, 1, 0, 1, 0, 96] }
}
