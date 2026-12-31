import Foundation
import Testing
@testable import KiriKit

@Suite struct AINoticeTests {
    @Test func theFirstUseAsksOnce() {
        #expect(AINotice.due(mode: nil, apple: .available) == .turnOnApple)
        for state in [AppleModelState.notEligible, .turnedOff, .notReady, .unavailable] {
            #expect(AINotice.due(mode: nil, apple: state) == .openSettings(state))
        }
        for mode in AIMode.allCases { #expect(AINotice.due(mode: mode, apple: .available) == nil) }
    }

    @Test func itSaysWhatIsMissing() {
        #expect(AINotice.turnOnApple.text.contains("stays on this Mac"))
        #expect(AINotice.openSettings(.turnedOff).text.contains("turned off"))
        #expect(AINotice.openSettings(.notReady).text.contains("downloading"))
        #expect(AINotice.openSettings(.notEligible).text.contains("server of your own"))
    }
}

@Suite struct AIRequestTests {
    @Test func thePromptIsTheInstructionAndTheText() {
        let request = AIRequest(instruction: "  make it a table\n", text: "a: b", isWholeDocument: false)
        #expect(request.prompt == "make it a table\n\nText:\na: b")
        #expect(request.rules.contains("only the new text"))
        #expect(AIRequest(instruction: "write a haiku", text: "", isWholeDocument: true).prompt == "write a haiku")
    }

    @Test func aTextMustFitTwice() {
        let words = Array(repeating: "sensor", count: 1_500).joined(separator: " ")
        #expect(!AIRequest(instruction: "correct it", text: words, isWholeDocument: false).fits(context: 4096))
        #expect(AIRequest(instruction: "correct it", text: words, isWholeDocument: false).fits(context: 8192))
        let short = String(words.prefix(7_000))
        #expect(AIRequest(instruction: "correct it", text: short, isWholeDocument: false).fits(context: 4096))
        #expect(AIRequest(instruction: "x", text: words, isWholeDocument: true).answerRoom(context: 100) == 0)
    }

    @Test func theAnswerKeepsTheSpaceAround() {
        #expect(AIAnswer.text("timeout: 30", for: "  timeout: 10\n") == "  timeout: 30\n")
        #expect(AIAnswer.text("    timeout: 30\n\n", for: "  timeout: 10") == "    timeout: 30")
        #expect(AIAnswer.text("\n\nHello.\n", for: "Helo.\n\n") == "Hello.\n\n")
        #expect(AIAnswer.text("New", for: "") == "New")
        #expect(AIAnswer.text("New\n", for: "\n") == "New")
        #expect(AIAnswer.text(" \n ", for: "a") == nil)
        #expect(AIAnswer.text("a\r\nb", for: "c") == "a\nb")
    }

    @Test func aFenceAndThoughtsGo() {
        #expect(AIAnswer.text("```yaml\na: 1\n```", for: "a: 2") == "a: 1")
        #expect(AIAnswer.text("```\na\n```\nand\n```\nb\n```", for: "x") == "```\na\n```\nand\n```\nb\n```")
        #expect(AIAnswer.text("```swift\nlet a = 1\n```", for: "```swift\nlet a = 2\n```") == "```swift\nlet a = 1\n```")
        #expect(AIAnswer.text("<think>\nhm\n</think>\n\nYes", for: "No") == "Yes")
        #expect(AIAnswer.text("<think>\nhm", for: "No") == nil)
        #expect(AIAnswer.text("Write <think> here", for: "No") == "Write <think> here")
    }
}

@Suite struct AIPlacementTests {
    private let document = "# Notes\n\nThe server keeps readings for a year.\nIt runs on one Mac.\n"

    @Test func theAnswerSaysWhereItGoes() {
        func guess(_ answer: String, _ instruction: String = "do it") -> AIPlacement {
            .guess(answer: answer, document: document, instruction: instruction)
        }
        #expect(guess(document.replacingOccurrences(of: "one", with: "a")) == .document)
        #expect(guess("Notes on a server.") == .caret)
        #expect(guess("Notes on a server.", "Add a line at the end") == .end)
        #expect(guess("Notes on a server.", "a summary at the top") == .top)
        #expect(guess("# Notes\n\nIt runs on one Mac.") == .document)
        // As long as this short document, and still not all of it.
        #expect(guess("The server collects readings for a year and runs on a single Mac.", "a summary for the top") == .top)
        #expect(guess("The server collects readings for a year and runs on a single Mac.", "Summarize it") == .caret)
        #expect(guess("Summary: one Mac.\n\n" + document, "a summary at the top") == .document)
        #expect(guess("# Anteckningar\n\nServern sparar mätningar i ett år.\nDen kör på en Mac.", "in Swedish") == .document)
        #expect(AIPlacement.guess(answer: "Hello", document: "\n", instruction: "") == .document)
    }

    private func put(_ answer: String, _ place: AIPlacement, caret: Int = 0, in text: String, prose: Bool = true) -> String {
        TextEdits([place.edit(answer, in: text, caret: caret, isProse: prose)]).applied(to: text as NSString)
    }

    @Test func eachPlace() {
        #expect(put("S", .top, in: "a\nb\n") == "S\n\na\nb\n")
        #expect(put("S", .top, in: "a\nb\n", prose: false) == "S\na\nb\n")
        #expect(put("S", .end, in: "a\nb\n") == "a\nb\n\nS\n")
        #expect(put("S", .end, in: "a\nb") == "a\nb\n\nS")
        #expect(put("S", .end, in: "a\n\n") == "a\n\nS\n")
        #expect(put("S", .caret, in: "a\nb\n") == "S\n\na\nb\n")
        #expect(put("S", .caret, caret: 1, in: "a\nb\n") == "a\n\nS\nb\n")
        #expect(put("S", .caret, caret: 1, in: "a\nb\n", prose: false) == "a\nS\nb\n")
        #expect(put("S", .caret, caret: 2, in: "a\n\nb") == "a\nS\nb")
        #expect(put("S", .caret, caret: 4, in: "a\nbc") == "a\nbc\n\nS")
        #expect(put("S", .caret, in: "\nb") == "S\nb")
        #expect(put("S\n", .document, in: "a\nb\n") == "S\n")
        for place in AIPlacement.allCases { #expect(put("S", place, in: "") == "S") }
    }

    @Test func onlyTheLinesThatDifferAreReplaced() {
        #expect(TextEdit.replacing(0..<7, with: "a\nX\nc\n", in: "a\nbb\nc\n") == TextEdit(2..<4, "X"))
        #expect(TextEdit.replacing(2..<4, with: "bbb", in: "a\nbb\nc") == TextEdit(2..<4, "bbb"))
        let text = "å\nb\nc\nd", new = "å\nc\nd"
        #expect(TextEdits([.replacing(0..<7, with: new, in: text)]).applied(to: text as NSString) == new)
        for (old, new) in [("a\na\na", "a\na"), ("a\na", "a\na\na"), ("", "a\n"), ("a\n", ""), ("a\nb", "b\na"), ("x", "x")] {
            let edit = TextEdit.replacing(0..<old.utf16.count, with: new, in: old)
            #expect(TextEdits([edit]).applied(to: old as NSString) == new)
        }
    }
}

@Suite struct AIReviewTests {
    @Test func theChangedWordIsMarked() {
        let review = AIReview(old: "Vädret var fint på förmidagen.\n", new: "Vädret var fint på eftermiddagen.\n")
        #expect(review.rows.map(\.kind) == [.removed, .added])
        let marked = review.rows.map { row in row.marks.map { (row.text as NSString).substring(with: NSRange($0)) } }
        #expect(marked == [["förmidagen"], ["eftermiddagen"]])
        #expect(review.removed == 1 && review.added == 1)
    }

    @Test func marksGoToTheirLines() {
        let review = AIReview(old: "one two three\nfour five six\nseven", new: "one 2 three\nfour five 6\nseven")
        #expect(review.rows.map(\.marks) == [[4..<7], [10..<13], [4..<5], [10..<11], []])
        #expect(review.rows.last?.kind == .kept)
    }

    @Test func aTranslationHasNoMarks() {
        let review = AIReview(old: "Årsmötet hålls den 14 mars", new: "The annual meeting is on March 14")
        #expect(review.rows.allSatisfy { $0.marks.isEmpty })
        #expect(review.rows.count == 2)
    }

    @Test func farLinesAreAGap() {
        let lines = (1...20).map { "line \($0)" }
        var new = lines
        new[4] = "line five"
        new[15] = "line sixteen"
        let review = AIReview(old: lines.joined(separator: "\n"), new: new.joined(separator: "\n"))
        #expect(review.rows.map(\.kind) == [.kept, .removed, .added, .kept, .gap(8), .kept, .removed, .added, .kept])
        #expect(review.removed == 2)
    }

    @Test func anEditShowsWithItsNeighbours() {
        let text = "a\nb\nc\nd\ne\n"
        let review = AIReview(TextEdit(4..<5, "X"), in: text)
        #expect(review.rows.map(\.text) == ["b", "c", "X", "d"])
        let top = AIReview(TextEdit(0..<0, "S\n\n"), in: text)
        #expect(top.rows.map(\.kind) == [.added, .added, .kept])
        let first = AIReview(TextEdit(0..<0, "S"), in: "")
        #expect(first.rows == [.init(kind: .added, text: "S")])
        #expect(AIReview(TextEdit(2..<3, "b"), in: text).isEmpty)
    }

    @Test func bigTextsAreQuick() {
        let old = (0..<20_000).map { "row \($0) of the table" }.joined(separator: "\n")
        let start = ContinuousClock.now
        #expect(AIReview(old: old, new: old.replacingOccurrences(of: "table", with: "list")).added == 20_000)
        #expect(ContinuousClock.now - start < timeLimit(.seconds(2)))
    }
}

@Suite struct AIServerAddressTests {
    @Test(arguments: [
        ("macmini:8080", "http://macmini:8080/v1"), ("http://macmini:8080/", "http://macmini:8080/v1"),
        ("http://macmini:8080/v1/chat/completions", "http://macmini:8080/v1"), ("https://api.openai.com/v1/", "https://api.openai.com/v1"),
        ("api.openai.com", "https://api.openai.com/v1"), ("192.168.1.4:1234", "http://192.168.1.4:1234/v1"),
        ("mini.local", "http://mini.local/v1"), (" HTTPS://a.b/openai?x=1#y ", "https://a.b/openai"), ("[::1]:8080", "http://[::1]:8080/v1"),
    ]) func eachWayToWriteIt(typed: String, base: String) {
        #expect(AIServerAddress(typed)?.base.absoluteString == base)
    }

    @Test(arguments: ["", "  ", "ftp://a", "http://", "https://user:pw@a.b", "file:///etc/passwd", "my server"])
    func whatIsNoAddress(typed: String) { #expect(AIServerAddress(typed) == nil) }

    @Test func whoItIs() throws {
        let mini = try #require(AIServerAddress("macmini:8080")), open = try #require(AIServerAddress("https://api.openai.com"))
        #expect(mini.name == "macmini:8080" && mini.origin == "http://macmini:8080")
        #expect(open.origin == "https://api.openai.com:443")
        #expect(mini.chat.absoluteString == "http://macmini:8080/v1/chat/completions")
        #expect(!mini.isEncrypted && !mini.isRefusedByMacOS && !mini.isThisMac)
        #expect(try #require(AIServerAddress("localhost:1")).isThisMac)
        #expect(try #require(AIServerAddress("http://example.com")).isRefusedByMacOS)
        #expect(!open.isRefusedByMacOS)
    }
}

@Suite struct ChatAPITests {
    private func json(_ data: Data) -> NSDictionary? { try? JSONSerialization.jsonObject(with: data) as? NSDictionary }

    @Test func theRequest() throws {
        let request = AIRequest(instruction: "correct", text: "helo \"you\"", isWholeDocument: false)
        let body = try #require(json(try ChatAPI.body(request, model: "m")))
        #expect(body["model"] as? String == "m" && body["stream"] as? Bool == true)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
        #expect(messages[1]["content"] == request.prompt)
    }

    @Test func theAnswerInParts() {
        var stream = ChatStream()
        stream.read(": comment")
        stream.read(#"data: {"choices":[{"delta":{"role":"assistant","content":null}}]}"#)
        #expect(!stream.isThinking)
        stream.read(#"data: {"choices":[{"delta":{"reasoning_content":"hm"}}]}"#)
        #expect(stream.isThinking)
        stream.read(#"data: {"choices":[{"delta":{"content":"Hel"}}]}"#)
        stream.read(#"data:{"choices":[{"delta":{"content":"lo"},"finish_reason":null}]}"#)
        #expect(stream.text == "Hello" && !stream.isThinking && !stream.isDone)
        stream.read(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
        stream.read(#"data: {"choices":[],"usage":{}}"#)
        stream.read("data: [DONE]")
        #expect(stream.isDone && stream.problem == nil)
    }

    @Test func anAnswerAtOnceAndACutOne() {
        var whole = ChatStream()
        whole.read(Data(#"{"choices":[{"message":{"content":"Hello"},"finish_reason":"stop"}]}"#.utf8))
        #expect(whole.text == "Hello" && whole.isDone)
        var cut = ChatStream()
        cut.read(#"data: {"choices":[{"delta":{"content":"He"},"finish_reason":"length"}]}"#)
        #expect(cut.problem == .answerCut)
        var broken = ChatStream()
        broken.read(#"data: {"error":{"message":"out of memory"}}"#)
        #expect(broken.problem == .server("out of memory"))
    }

    @Test func modelsToolsAndErrors() {
        #expect(ChatAPI.models(Data(#"{"object":"list","data":[{"id":"a"},{"id":"b","x":1}]}"#.utf8)) == ["a", "b"])
        #expect(ChatAPI.models(Data("<html>".utf8)) == nil)
        #expect(json(ChatAPI.toolTest(model: "m"))?["tools"] != nil)
        #expect(ChatAPI.callsTool(Data(#"{"choices":[{"message":{"tool_calls":[{"id":"1"}]}}]}"#.utf8)))
        #expect(!ChatAPI.callsTool(Data(#"{"choices":[{"message":{"content":"no"}}]}"#.utf8)))
        #expect(ChatAPI.errorMessage(Data(#"{"error":"no\nsecond line"}"#.utf8)) == "no")
        #expect(ChatAPI.errorMessage(Data(#"{"detail":"x"}"#.utf8)) == "x")
        #expect(ChatAPI.errorMessage(Data("no json".utf8)) == nil)
        #expect(ChatAPI.errorMessage(Data("{\"error\":\"\(String(repeating: "x", count: 500))\"}".utf8))?.count == 200)
    }
}
