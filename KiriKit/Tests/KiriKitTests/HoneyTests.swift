import Foundation
import Testing
@testable import KiriKit

/// The contrast promises in docs/DESIGN.md §3, in every mode and
/// every color theme.
struct HoneyContrastTests {
    static let modes: [(dark: Bool, hc: Bool)] = [(false, false), (true, false), (false, true), (true, true)]

    func ratio(_ a: Honey.Token, on b: Honey.Token, _ m: (dark: Bool, hc: Bool), _ t: Honey.Theme) -> Double {
        Honey.contrast(t[a].value(dark: m.dark, highContrast: m.hc), t[b].value(dark: m.dark, highContrast: m.hc))
    }

    @Test(arguments: Honey.Theme.all) func textOnSurfaces(_ t: Honey.Theme) {
        for m in Self.modes {
            let text = m.hc ? 7.0 : 4.5
            for bg in [Honey.surface, Honey.surface2, Honey.canvas, Honey.currentLine, Honey.selection] {
                #expect(ratio(Honey.fg, on: bg, m, t) >= text, "\(t.id) fg on \(bg.name) in \(m)")
            }
            #expect(ratio(Honey.fgMuted, on: Honey.surface, m, t) >= 4.5, "\(t.id) fg-muted in \(m)")
            #expect(ratio(Honey.accentInk, on: Honey.surface, m, t) >= 4.5, "\(t.id) accent-ink in \(m)")
            #expect(ratio(Honey.accentFg, on: Honey.accent, m, t) >= 7, "\(t.id) accent-fg in \(m)")
            #expect(ratio(Honey.ok, on: Honey.surface, m, t) >= 4.5, "\(t.id) ok in \(m)")
            #expect(ratio(Honey.danger, on: Honey.surface, m, t) >= 4.5, "\(t.id) danger in \(m)")
        }
    }

    @Test(arguments: Honey.Theme.all) func editorMarks(_ t: Honey.Theme) {
        for m in Self.modes {
            // Line numbers are small text people read: ≥ 4.5:1 on the paper
            // and on the current line, in every mode.
            for paper in [Honey.surface, Honey.currentLine] {
                let numbers = ratio(Honey.gutter, on: paper, m, t)
                #expect(numbers >= 4.5, "\(t.id) gutter on \(paper.name) in \(m): \(numbers)")
                // The current line's number is drawn in `fg`, and stays
                // clearly the stronger of the two.
                let current = ratio(Honey.fg, on: paper, m, t)
                #expect(current >= numbers * 1.3, "\(t.id) fg \(current) against gutter \(numbers) on \(paper.name) in \(m)")
            }
            // The caret and focus ring are UI graphics: ≥ 3:1.
            #expect(ratio(Honey.caret, on: Honey.surface, m, t) >= 3, "\(t.id) caret in \(m)")
            #expect(ratio(Honey.focus, on: Honey.surface2, m, t) >= 3, "\(t.id) focus in \(m)")
        }
    }

    @Test(arguments: Honey.Theme.all) func tabFolderOnTheSelectionPill(_ t: Honey.Theme) {
        // "index.ts · api": the folder is muted text on the selected tab's pill.
        for m in Self.modes {
            #expect(ratio(Honey.fgMuted, on: Honey.accentSoft, m, t) >= 4.5, "\(t.id) fg-muted on accent-soft in \(m): \(ratio(Honey.fgMuted, on: Honey.accentSoft, m, t))")
        }
    }

    @Test func tokenNamesAreUnique() {
        let names = Honey.allTokens.map(\.name)
        #expect(Set(names).count == names.count)
        // Each token's own name matches its DESIGN.md name.
        for (name, token) in Honey.allTokens { #expect(token.name == name) }
    }
}

struct HoneyThemeTests {
    @Test func everyThemeHasEveryToken() {
        for t in Honey.Theme.all {
            for (name, _) in Honey.allTokens { #expect(t.tokens[name] != nil, "\(t.id) lacks \(name)") }
        }
    }

    @Test func idsAreUniqueAndHoneyIsFirst() {
        let ids = Honey.Theme.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.first == "honey")
        #expect(Honey.Theme.named("tide").id == "tide")
        #expect(Honey.Theme.named("nope") == .honey)
    }

    @Test func honeyIsUnchanged() {
        for (_, token) in Honey.allTokens { #expect(Honey.Theme.honey[token] == token) }
    }
}

struct HoneyMotionTests {
    @Test func systemFollowsTheOS() {
        #expect(HoneyAppearance(motion: .system).reduced(systemReduceMotion: true))
        #expect(!HoneyAppearance(motion: .system).reduced(systemReduceMotion: false))
    }

    @Test func overridesWin() {
        #expect(!HoneyAppearance(motion: .full).reduced(systemReduceMotion: true))
        #expect(HoneyAppearance(motion: .reduced).reduced(systemReduceMotion: false))
        #expect(HoneyAppearance(motion: .off).reduced(systemReduceMotion: false))
    }

    @Test func editorAnimation() {
        typealias A = EditorAnimation
        #expect(A.resolve(motion: .system, systemReduceMotion: false, typingAnimations: true) == .full)
        #expect(A.resolve(motion: .system, systemReduceMotion: true, typingAnimations: true) == .fades)
        #expect(A.resolve(motion: .full, systemReduceMotion: true, typingAnimations: true) == .full)
        #expect(A.resolve(motion: .reduced, systemReduceMotion: false, typingAnimations: true) == .fades)
        #expect(A.resolve(motion: .off, systemReduceMotion: false, typingAnimations: true) == .none)
        #expect(A.resolve(motion: .full, systemReduceMotion: false, typingAnimations: false) == .none)
    }

    @Test func radii() {
        #expect(Honey.Radius.allCases.map(\.value) == [20, 16, 12, 8])
    }
}

/// Save's shape says whether there is anything to save (DESIGN.md §6).
struct HoneyTaskLookTests {
    @Test func idleShowsWhetherThereIsWork() {
        #expect(HoneyTaskState.idle.look(pending: false) == .resting)
        #expect(HoneyTaskState.idle.look(pending: true) == .pill)
    }

    @Test func busyAndDoneLookTheSameEitherWay() {
        for pending in [false, true] {
            #expect(HoneyTaskState.busy.look(pending: pending) == .busy)
            #expect(HoneyTaskState.done.look(pending: pending) == .done)
            #expect(HoneyTaskState.failed.look(pending: pending) == .failed)
        }
    }
}

/// Syntax colors (DESIGN.md §3.1): readable on the editor surface and the
/// current line in every mode.
struct SyntaxContrastTests {
    @Test(arguments: Honey.Theme.all) func syntaxOnEditor(_ theme: Honey.Theme) {
        for m in HoneyContrastTests.modes {
            let target = m.hc ? 7.0 : 4.5
            for (name, token) in Honey.syntaxTokens {
                for bg in [Honey.surface, Honey.currentLine] {
                    let r = Honey.contrast(theme[token].value(dark: m.dark, highContrast: m.hc),
                                           theme[bg].value(dark: m.dark, highContrast: m.hc))
                    #expect(r >= target, "\(theme.id) \(name) in \(m): \(r)")
                }
            }
        }
    }

    @Test func everyKindHasAToken() {
        for kind in SyntaxKind.allCases { _ = kind.token }
    }
}

struct SyntaxCaptureTests {
    @Test func captureNames() {
        #expect(SyntaxKind(capture: "keyword") == .keyword)
        #expect(SyntaxKind(capture: "keyword.control.conditional") == .keyword)
        #expect(SyntaxKind(capture: "string") == .string)
        #expect(SyntaxKind(capture: "string.escape") == .escape)
        #expect(SyntaxKind(capture: "string.special.key") == .property)
        #expect(SyntaxKind(capture: "number") == .number)
        #expect(SyntaxKind(capture: "constant.builtin") == .number)
        #expect(SyntaxKind(capture: "comment.documentation") == .comment)
        #expect(SyntaxKind(capture: "function.method") == .function)
        #expect(SyntaxKind(capture: "function.macro") == .keyword)
        #expect(SyntaxKind(capture: "type.builtin") == .type)
        #expect(SyntaxKind(capture: "constructor") == .type)
        #expect(SyntaxKind(capture: "property") == .property)
        #expect(SyntaxKind(capture: "tag") == .tag)
        #expect(SyntaxKind(capture: "tag.attribute") == .attribute)
        #expect(SyntaxKind(capture: "punctuation.bracket") == .punctuation)
        #expect(SyntaxKind(capture: "text.title") == .heading)
        #expect(SyntaxKind(capture: "markup.heading.1") == .heading)
        #expect(SyntaxKind(capture: "text.literal") == .code)
        #expect(SyntaxKind(capture: "variable") == nil)
        #expect(SyntaxKind(capture: "variable.builtin") == .keyword)
        #expect(SyntaxKind(capture: "") == nil)
    }
}

struct FallbackHighlighterTests {
    func kinds(_ text: String, _ lang: Language) -> [(String, SyntaxKind)] {
        let u = Array(text.utf16)
        return FallbackHighlighter.spans(in: text, language: lang).map {
            (String(decoding: u[$0.range], as: UTF16.self), $0.kind)
        }
    }

    @Test func toml() {
        let k = kinds("[package]\nname = \"kiri\" # the app\nversion = 2\n", .toml)
        #expect(k.map(\.0) == ["[package]", "name", "\"kiri\"", "# the app", "version", "2"])
        #expect(k.map(\.1) == [.heading, .property, .string, .comment, .property, .number])
    }

    @Test func escapedQuotes() {
        let k = kinds(#"x = "a \" b" // done"#, .rust)
        #expect(k.map(\.0) == [#""a \" b""#, "// done"])
    }

    @Test func unterminatedStringStopsAtLineEnd() {
        let k = kinds("\"open\nlet x = 1", .rust)
        #expect(k.map(\.0) == ["\"open", "let", "1"])
    }

    @Test func rangeStartsAtLineBoundary() {
        let text = "// a comment\nlet y = 2\n"
        let spans = FallbackHighlighter.spans(in: text, language: .rust, range: 5..<20)
        #expect(spans.first?.range == 0..<12)
    }

    /// Any part of a text gets the colors that it has in the whole text.
    @Test(arguments: [Language.rust, .toml, .diff, .batch, .powershell, .calendar])
    func aRangeHasTheColorsOfTheText(_ language: Language) {
        let text = "[a]\nkey = \"é 🐝\" // no\n+let x = 42\r\n\n  'open\nBEGIN:B\nrem 7\n$v -Opt `b` # end"
        let length = text.utf16.count
        let whole = FallbackHighlighter.spans(in: text, language: language)
        func parts(_ spans: [SyntaxSpan], in range: Range<Int>) -> [SyntaxSpan] {
            spans.map { SyntaxSpan($0.range.clamped(to: range), $0.kind) }.filter { !$0.range.isEmpty }
        }
        for lower in 0...length {
            for upper in lower...length {
                let some = FallbackHighlighter.spans(in: text, language: language, range: lower..<upper)
                #expect(parts(some, in: lower..<upper) == parts(whole, in: lower..<upper), "\(lower)..<\(upper)")
            }
        }
    }

    @Test func aMailHasFieldsOnlyInItsHeader() {
        let text = "From: a\nTo: b\n\nNote: c\n"
        #expect(FallbackHighlighter.spans(in: text, language: .email, range: 9..<12).first == SyntaxSpan(8..<10, .property))
        #expect(FallbackHighlighter.spans(in: text, language: .email, range: 15..<20).isEmpty)
    }

    #if canImport(Darwin)
    /// The colors of the visible lines take no longer in a large text. (The
    /// text of an editor is an NSString: 250 ms at this size when all of it
    /// was read each time.)
    @Test func aRangeOfALargeTextIsQuick() {
        let line = "let name = \"value\" // a line of a large file\n"
        let text = NSMutableString(string: String(repeating: line, count: 500_000)) as String
        let middle = text.utf16.count / 2
        let took = ContinuousClock().measure {
            for _ in 0..<10 { _ = FallbackHighlighter.spans(in: text, language: .rust, range: middle..<middle + 8000) }
        }
        #expect(took < timeLimit(.milliseconds(100)), "ten times: \(took)")
    }
    #endif
}

struct HoneyTypefaceTests {
    @Test func savedName() {
        #expect(Honey.Typeface(saved: nil) == .nunito)
        #expect(Honey.Typeface(saved: "system") == .system)
        // From a later version, or changed by hand.
        #expect(Honey.Typeface(saved: "Comic Sans") == .nunito)
        for typeface in Honey.Typeface.allCases { #expect(Honey.Typeface(saved: typeface.rawValue) == typeface) }
    }

    @Test func fontsForPages() {
        #expect(Honey.Typeface.nunito.titleWeight == 800 && Honey.Typeface.nunito.css.hasPrefix("Nunito, "))
        #expect(Honey.Typeface.system.titleWeight == 700 && Honey.Typeface.system.css.hasPrefix("-apple-system, "))
    }
}
