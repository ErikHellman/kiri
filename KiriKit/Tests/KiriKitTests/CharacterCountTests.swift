import Foundation
import Testing
@testable import KiriKit

@Suite struct CharacterCountTests {
    private func characters(_ text: String, _ range: Range<Int>? = nil) -> Int {
        let units = NSString(string: text)
        return CharacterCount.characters(of: units, in: range ?? 0..<units.length)
    }

    @Test(arguments: [
        "", "a", "plain text", "é", "e\u{301}", "ab e\u{301} c", "räksmörgås", "👍🏽", "a👩‍👩‍👧b", "🇸🇪🇳🇴", "日本語 text",
        "\r", "\r\n", "a\r\nb", "a\rb", "\t\u{0}x", "\u{301}a",
    ])
    func countsAsAStringDoes(_ text: String) {
        #expect(characters(text) == text.count)
    }

    @Test func countsOnlyTheRange() {
        #expect(characters("ab👍cd", 1..<4) == 2)
        #expect(characters("ab👍cd", 4..<6) == 2)
        #expect(characters("abc", 2..<2) == 0)
    }

    /// The pieces that the text is read in end at 65,536 units.
    @Test(arguments: [65_535, 65_536, 65_537, 131_072])
    func countsAcrossPieces(_ length: Int) {
        let ascii = String(repeating: "x", count: length)
        #expect(characters(ascii) == length)
        #expect(characters(ascii + "e\u{301}👍") == length + 2)
        #expect(characters(ascii + "\u{301}") == length)
        #expect(characters(ascii + "\r\n") == length + 1)
    }
}
