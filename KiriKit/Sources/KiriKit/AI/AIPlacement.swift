import Foundation

/// Where an answer about a whole document goes. Kiri guesses it from the
/// answer, and the person can choose another place in the review.
public enum AIPlacement: String, CaseIterable, Sendable {
    case document, top, caret, end

    public var label: String {
        switch self {
        case .document: "Replace All"
        case .top: "Top"
        case .caret: "Caret"
        case .end: "End"
        }
    }

    /// An answer with most lines of the document is the changed document.
    /// Else the instruction may name a place. With neither, an answer about
    /// as long as the document is all of it in other words (a translation),
    /// and something short is new: it goes to the caret, which is the top of
    /// a document that was just opened.
    public static func guess(answer: String, document: String, instruction: String, caret: Int = 0) -> AIPlacement {
        let old = words(document), new = words(answer)
        guard !old.isEmpty else { return .document }
        func lines(_ text: String) -> [Substring] { text.split(separator: "\n").filter { $0.contains(where: \.isLetter) } }
        let was = Set(lines(document)), now = lines(answer), same = Set(now).intersection(was).count
        // (Or the lines it has are the document's: one made shorter.)
        if same * 2 > was.count || now.count > 1 && same * 2 >= now.count { return .document }
        let asked = Set(words(instruction.lowercased()))
        if !asked.isDisjoint(with: ["end", "bottom", "append"]) { return .end }
        if !asked.isDisjoint(with: ["top", "beginning", "start"]) { return .top }
        // Something to add that says other things than the document does. With
        // the caret still at the start, nobody chose a place for it.
        let known = Set(old), isNew = new.filter(known.contains).count * 2 < new.count
        if isNew, !asked.isDisjoint(with: ["add", "insert"]) { return caret > 0 ? .caret : .end }
        let isShorter = Double(new.count) < Double(old.count) * 0.6 || !asked.isDisjoint(with: ["summary", "summarize", "summarise"])
        return isShorter ? .caret : .document
    }

    private static func words(_ text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }

    /// The edit that puts `answer` there. `caret` is a UTF-16 offset;
    /// `isProse` leaves an empty line between the answer and the text.
    public func edit(_ answer: String, in document: String, caret: Int, isProse: Bool) -> TextEdit {
        let text = document as NSString
        guard text.length > 0, self != .document else { return .replacing(0..<text.length, with: answer, in: document) }
        let new = answer.trimmingCharacters(in: .newlines)
        let gap = isProse ? "\n\n" : "\n"
        switch self {
        case .document, .top:
            return TextEdit(0..<0, new + gap)
        case .end:
            var before = gap
            if text.hasSuffix("\n\n") { before = "" } else if text.hasSuffix("\n") { before = String(gap.dropLast()) }
            return TextEdit(text.length..<text.length, before + new + (text.hasSuffix("\n") ? "\n" : ""))
        case .caret:
            let line = text.lineRange(for: NSRange(location: min(max(caret, 0), text.length), length: 0))
            if line.location == 0, caret <= 0, line.length > 1 { return AIPlacement.top.edit(answer, in: document, caret: 0, isProse: isProse) }
            let words = text.substring(with: line)
            if words.allSatisfy(\.isWhitespace) {
                // In place of an empty line.
                return TextEdit(line.location..<NSMaxRange(line), new + (words.hasSuffix("\n") ? "\n" : ""))
            }
            // Below the line with the caret.
            let end = NSMaxRange(line)
            return words.hasSuffix("\n") ? TextEdit(end..<end, String(gap.dropLast()) + new + "\n") : TextEdit(end..<end, gap + new)
        }
    }
}

extension TextEdit {
    /// `text` in place of `range`, without the lines that stay the same at
    /// the start and at the end: the caret, the folds and the scrolling of
    /// what doesn't change stay as they are.
    public static func replacing(_ range: Range<Int>, with text: String, in document: String) -> TextEdit {
        let old = GitChanges.lines(of: (document as NSString).substring(with: NSRange(range))), new = GitChanges.lines(of: text)
        let most = min(old.count, new.count) - 1
        var head = 0, tail = 0
        while head < most, old[head] == new[head] { head += 1 }
        while tail < most - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let start = range.lowerBound + old[..<head].reduce(0) { $0 + $1.utf16.count + 1 }
        let end = range.upperBound - old[(old.count - tail)...].reduce(0) { $0 + $1.utf16.count + 1 }
        return TextEdit(start..<end, new[head..<(new.count - tail)].joined(separator: "\n"))
    }
}
