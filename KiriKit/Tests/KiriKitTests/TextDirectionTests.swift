import Foundation
import Testing
@testable import KiriKit

@Suite struct TextDirectionTests {
    // MARK: The rule for each language

    @Test func proseFollowsTheFirstLetterOfEachLine() {
        #expect(TextDirection.automatic.lines(in: .plainText) == .byFirstLetter)
        #expect(TextDirection.automatic.lines(in: .markdown) == .byFirstLetter)
    }

    @Test func everyOtherLanguageIsLeftToRight() {
        for language in Language.all where language != .plainText && language != .markdown {
            #expect(TextDirection.automatic.lines(in: language) == .leftToRight, "\(language.name)")
        }
    }

    @Test func aChosenDirectionIsForEveryLanguage() {
        for language in Language.all {
            #expect(TextDirection.leftToRight.lines(in: language) == .leftToRight)
            #expect(TextDirection.rightToLeft.lines(in: language) == .rightToLeft)
        }
    }

    // MARK: The first letter

    @Test(arguments: [
        "שלום עולם", "مرحبا بالعالم", "سلام دنیا", "اردو زبان", "ܫܠܡܐ", "ދިވެހި", "ߒߞߏ",
        // After what has no direction: digits, punctuation, white space.
        "123 שלום", "- [ ] שלום abc", "# כותרת", "  \t\"שלום\"", "١٢٣ مرحبا", "۱۲۳ سلام", "😀 שלום", "«مرحبا»",
        // A mark before the letter.
        "\u{05B0}ש", "\u{064B}م",
        // Presentation forms, a surrogate pair (Adlam).
        "\u{FB2A}", "\u{FEFB}", "\u{1E900}",
    ])
    func aRightToLeftLetterFirst(_ line: String) {
        #expect(TextDirection.isRightToLeft(line) == true)
        #expect(LineDirection.byFirstLetter.isRightToLeft(line))
    }

    @Test(arguments: [
        "Hello שלום", "let a = \"שלום\"", "1. one שלום", "Ελληνικά", "Жук", "漢字", "한국어", "हिन्दी", "ไทย",
        "é שלום", "\u{0301}a", "𝒜 שלום",
    ])
    func aLeftToRightLetterFirst(_ line: String) {
        #expect(TextDirection.isRightToLeft(line) == false)
        #expect(!LineDirection.byFirstLetter.isRightToLeft(line))
    }

    @Test(arguments: ["", "   ", "123", "١٢٣", "۱۲۳", "-----", "{ } [ ]", "😀", "،؟؛", "\u{05BE}", "\u{05B0}"])
    func aLineWithoutALetterHasNone(_ line: String) {
        #expect(TextDirection.isRightToLeft(line) == nil)
        #expect(!LineDirection.byFirstLetter.isRightToLeft(line))
    }

    /// What people put at the start of a line to turn it.
    @Test func theInvisibleMarksCountAsLetters() {
        #expect(TextDirection.isRightToLeft("\u{200F}abc") == true)
        #expect(TextDirection.isRightToLeft("\u{061C}abc") == true)
        #expect(TextDirection.isRightToLeft("\u{200E}שלום") == false)
    }

    @Test func aChosenDirectionDoesNotReadTheLine() {
        #expect(LineDirection.rightToLeft.isRightToLeft("abc"))
        #expect(LineDirection.rightToLeft.isRightToLeft(""))
        #expect(!LineDirection.leftToRight.isRightToLeft("שלום"))
    }

    // MARK: Hebrew or Arabic letters in a text

    @Test(arguments: ["שלום", "abc\nמ", "مرحبا", "سلام دنیا پچگ", "ٹھیک ہے", "😀 א", "\u{FB2A}", "\u{FEDF}", String(repeating: "a", count: 9000) + "ש"])
    func aTextHasHebrewOrArabicLetters(_ text: String) {
        #expect(TextDirection.usesHebrewOrArabic(text))
        // (A text that AppKit made.)
        #expect(TextDirection.usesHebrewOrArabic(NSString(string: text) as String))
    }

    @Test(arguments: ["", "abc", "Ünïcode é ß", "Ελληνικά", "Жук", "漢字かな", "한국어", "हिन्दी", "😀 → ✓ “a” …", "\u{FEFF}a"])
    func aTextHasNone(_ text: String) {
        #expect(!TextDirection.usesHebrewOrArabic(text))
    }

    /// It is asked of each text that opens.
    @Test func theLettersOfALargeTextAreFoundFast() {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog.\n", count: 40_000)
        let time = ContinuousClock().measure { #expect(!TextDirection.usesHebrewOrArabic(text)) }
        #expect(time < .seconds(1), "\(time)")
    }
}
