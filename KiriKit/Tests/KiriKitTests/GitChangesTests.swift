import Foundation
import Testing
@testable import KiriKit

@Suite struct GitChangesTests {
    /// The text after putting `change` back, as the editor would.
    private func reverted(_ text: String, _ changes: GitChanges, _ change: GitChange) -> String {
        let (range, replacement) = changes.revert(change, in: LineIndex(text))
        let ns = text as NSString
        return ns.replacingCharacters(in: NSRange(location: range.lowerBound, length: range.count), with: replacement)
    }

    @Test func sameTextHasNoChanges() {
        #expect(GitChanges(original: "a\nb\n", text: "a\nb\n").isEmpty)
        #expect(GitChanges(original: "", text: "").isEmpty)
    }

    @Test func kinds() {
        let original = "one\ntwo\nthree\nfour\nfive\n"
        let text = "one\nTWO\nthree\nnew\nfour\n"
        let changes = GitChanges(original: original, text: text)
        #expect(changes.changes == [
            GitChange(lines: 1..<2, original: 1..<2),
            GitChange(lines: 3..<4, original: 3..<3),
            GitChange(lines: 5..<5, original: 4..<5),
        ])
        #expect(changes.changes.map(\.kind) == [.modified, .added, .deleted])
        #expect(changes.originalText(of: changes.changes[0]) == ["two"])
        #expect(changes.originalText(of: changes.changes[2]) == ["five"])
    }

    @Test func gutterLines() {
        let changes = GitChanges(original: "a\nb\nc\nd\n", text: "a\nd\n")
        let deleted = changes.changes[0]
        #expect(deleted.kind == .deleted && deleted.lines == 1..<1 && deleted.original == 1..<3)
        // Shown on the line above the gap.
        #expect(deleted.anchorLine == 0 && changes.change(onLine: 0) == deleted && changes.change(onLine: 1) == nil)
        // At the top: on the first line.
        let top = GitChanges(original: "x\na\n", text: "a\n")
        #expect(top.changes[0].anchorLine == 0 && top.change(onLine: 0)?.kind == .deleted)
        // A line's own change wins over a deletion shown on it.
        let both = GitChanges(original: "a\nb\nc\n", text: "A\nc\n")
        #expect(both.change(onLine: 0)?.kind == .modified)
    }

    @Test func nextAndPrevious() {
        let changes = GitChanges(original: "1\n2\n3\n4\n5\n6\n", text: "1\nX\n3\n4\nY\n6\n")
        #expect(changes.change(after: 0)?.lines == 1..<2)
        #expect(changes.change(after: 1)?.lines == 4..<5)
        #expect(changes.change(after: 4)?.lines == 1..<2, "past the last, the first")
        #expect(changes.change(before: 5)?.lines == 4..<5)
        #expect(changes.change(before: 1)?.lines == 4..<5, "before the first, the last")
        #expect(GitChanges(original: "a", text: "a").change(after: 0) == nil)
    }

    @Test func crlfAndEncodingDoNotCount() throws {
        // The committed copy as git has it, read as a file is.
        let committed = try TextFile(data: Data("a\r\nb\r\n".utf8)).text
        #expect(GitChanges(original: committed, text: "a\nb\n").isEmpty)
    }

    @Test func revertPutsEachKindBack() {
        let original = "one\ntwo\nthree\nfour\nfive\n"
        let text = "one\nTWO\nthree\nnew\nfour\n"
        let changes = GitChanges(original: original, text: text)
        #expect(reverted(text, changes, changes.changes[0]) == "one\ntwo\nthree\nnew\nfour\n")
        #expect(reverted(text, changes, changes.changes[1]) == "one\nTWO\nthree\nfour\n")
        #expect(reverted(text, changes, changes.changes[2]) == "one\nTWO\nthree\nnew\nfour\nfive\n")
    }

    @Test func revertAtTheEnd() {
        func check(_ original: String, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
            let changes = GitChanges(original: original, text: text)
            #expect(!changes.isEmpty, sourceLocation: sourceLocation)
            var now = text
            // Last first: the offsets of the ones above stay good.
            for change in changes.changes.reversed() {
                let current = GitChanges(original: original, text: now)
                guard let same = current.changes.first(where: { $0.original == change.original }) else { continue }
                now = reverted(now, current, same)
            }
            #expect(now == original, sourceLocation: sourceLocation)
        }
        check("a\nb", "a\nb\n")          // a final newline added
        check("a\nb\n", "a\nb")          // and taken away
        check("a\nb", "a")               // the last line deleted, no final newline
        check("a\nb\n", "a\n")           // with one
        check("a", "a\nb\nc")            // lines added at the end
        check("a\nb\nc", "x\ny")         // all of it changed
        check("", "a\nb\n")              // all of it new
        check("a\nb\n", "")              // all of it gone
        check("a\n", "b\na\n")           // a line added at the top
        check("x\na\n", "a\n")           // and deleted there
    }

    @Test func bigRewriteIsOneChange() {
        let original = (0..<6_000).map { "old \($0)" }.joined(separator: "\n")
        let text = "same\n" + (0..<6_000).map { "new \($0)" }.joined(separator: "\n")
        let changes = GitChanges(original: "same\n" + original, text: text)
        #expect(changes.changes == [GitChange(lines: 1..<6_001, original: 1..<6_001)])
    }

    @Test func linesAsLineIndexCountsThem() {
        for text in ["", "a", "a\n", "a\r\nb", "\n\n", "é\n🙂\nx"] {
            #expect(GitChanges.lines(of: text).count == LineIndex(text).lineCount, "\(text.debugDescription)")
        }
    }

    @Test func aLargeFileIsComparedQuickly() {
        // About 300 KB, one line changed in the middle: what typing in a
        // big file asks for after each key.
        let original = (0..<10_000).map { "    let value\($0) = compute(\($0), with: options) // a comment" }
        var edited = original
        edited[5_000] += "!"
        let text = edited.joined(separator: "\n")
        let clock = ContinuousClock()
        let start = clock.now
        let changes = GitChanges(originalLines: original, lines: GitChanges.lines(of: text))
        let elapsed = clock.now - start
        #expect(changes.changes == [GitChange(lines: 5_000..<5_001, original: 5_000..<5_001)])
        #expect(elapsed < .milliseconds(250), "took \(elapsed)")
    }

    @Test func unicodeLines() {
        let changes = GitChanges(original: "héllo\n🙂\nend\n", text: "héllo\n🙃\nend\n")
        #expect(changes.changes == [GitChange(lines: 1..<2, original: 1..<2)])
        let text = "héllo\n🙃\nend\n"
        #expect(reverted(text, changes, changes.changes[0]) == "héllo\n🙂\nend\n")
    }
}
