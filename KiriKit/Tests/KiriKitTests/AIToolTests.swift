import Foundation
@testable import KiriKit
import Testing

private struct Folder: AIFiles {
    var name = "garden"
    var document = "notes.md"
    var texts = ["notes.md": "The hive\nis warm.\n", "Sources/Bee.swift": "struct Bee {\n    var honey = 1\n}\n", "Sources/Hive.swift": "let bee = Bee()\nlet two = Bee()\n"]
    var paths: [String] { texts.keys.sorted() }
    func text(of path: String) -> String? { texts[path] }
}

private func call(_ tool: AITool, _ arguments: [String: Any]) -> AIToolCall {
    AIToolCall(id: "1", name: tool.rawValue, arguments: String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self))
}

private func answer(_ text: String, _ calls: [AIToolCall] = []) -> ChatStream {
    var stream = ChatStream()
    let list = calls.enumerated().map { ["index": $0.offset, "id": "c\($0.offset)", "function": ["name": $0.element.name, "arguments": $0.element.arguments]] as [String: Any] }
    let json: [String: Any] = ["choices": [["delta": ["content": text, "tool_calls": list] as [String: Any], "finish_reason": "stop"] as [String: Any]]]
    stream.read((try? JSONSerialization.data(withJSONObject: json)) ?? Data())
    return stream
}

struct AIToolTests {
    private let request = AIRequest(instruction: "rename honey to nectar", text: "The hive", isWholeDocument: false)

    private func run(_ answers: [ChatStream], _ folder: Folder = Folder()) async throws -> (AIOutcome, [[ChatMessage]], [AIWork.Step]) {
        var work = AIWork(request, files: folder), sent: [[ChatMessage]] = [], steps: [AIWork.Step] = []
        let outcome = try await work.run { messages in
            sent.append(messages)
            return answers[min(sent.count, answers.count) - 1]
        } step: { steps.append($0) }
        return (outcome, sent, steps)
    }

    @Test func anAnswerWithoutToolsIsText() async throws {
        let (outcome, sent, _) = try await run([answer("The warm hive")])
        #expect(outcome == .text("The warm hive"))
        #expect(sent.count == 1)
    }

    @Test func theModelSearchesReadsAndProposes() async throws {
        let (outcome, sent, steps) = try await run([
            answer("", [call(.search, ["query": "HONEY"])]),
            answer("", [call(.read, ["path": "./Sources/Bee.swift"])]),
            answer("", [call(.propose, ["path": "Sources/Bee.swift", "old_text": "honey", "new_text": "nectar"]),
                        call(.propose, ["path": "notes.md", "old_text": "hive", "new_text": "nectar hive"])]),
            answer("Done"),
        ])
        #expect(outcome == .changes([AIFileChange(path: "notes.md", old: "The hive\nis warm.\n", new: "The nectar hive\nis warm.\n"),
                                     AIFileChange(path: "Sources/Bee.swift", old: "struct Bee {\n    var honey = 1\n}\n", new: "struct Bee {\n    var nectar = 1\n}\n")]))
        #expect(steps == [.search("HONEY"), .read("./Sources/Bee.swift"), .propose("Sources/Bee.swift"), .propose("notes.md")])
        #expect(sent[1].last == .tool("Lines with this text:\nSources/Bee.swift:2:     var honey = 1", id: "c0"))
        #expect(sent[2].last == .tool("Lines 1 to 4 of 4 of Sources/Bee.swift.\n\nstruct Bee {\n    var honey = 1\n}\n", id: "c0"))
    }

    @Test func mistakesAreToldToTheModel() async {
        var work = AIWork(request, files: Folder())
        #expect(await work.result(of: call(.read, ["path": "../secret"])).hasPrefix("Error"))
        #expect(await work.result(of: call(.propose, ["path": "new.txt", "old_text": "", "new_text": "x"])).hasPrefix("Error"))
        #expect(await work.result(of: call(.propose, ["path": "Sources/Hive.swift", "old_text": "Bee()", "new_text": "x"])).contains("more than once"))
        #expect(await work.result(of: call(.propose, ["path": "Sources/Hive.swift", "old_text": "Wasp", "new_text": "x"])).contains("is not in"))
        #expect(await work.result(of: call(.propose, ["path": "notes.md"])).hasPrefix("Error"))
        #expect(await work.result(of: AIToolCall(id: "1", name: "delete_file", arguments: "{}")).hasPrefix("Error"))
        #expect(await work.result(of: AIToolCall(id: "1", name: "read_file", arguments: "not json")).hasPrefix("Error"))
    }

    @Test func changesBuildOnEachOtherAndCanGoAway() async throws {
        let there = call(.propose, ["path": "notes.md", "old_text": "warm", "new_text": "cold"])
        let back = call(.propose, ["path": "notes.md", "old_text": "cold", "new_text": "warm"])
        #expect(try await run([answer("", [there]), answer("", [back]), answer("As it was")]).0 == .text("As it was"))
    }

    @Test func doneIsNoTextForTheDocument() async {
        await #expect(throws: AIProblem.unchanged) { _ = try await run([answer("", [call(.search, ["query": "honey"])]), answer("Done.")]) }
    }

    @Test func aReasonIsNoTextForTheDocument() async {
        await #expect(throws: AIProblem.says("there is no .env file.")) { _ = try await run([answer("\nCANNOT: there is no .env file.\nMore.")]) }
        #expect(AIWork.reason("CANNOT:") != nil && AIWork.reason("We cannot swim.") == nil)
    }

    @Test func aModelThatDoesNotStopIsStopped() async {
        let loop = answer("", [call(.search, ["query": ""])])
        await #expect(throws: AIProblem.tooManySteps) { _ = try await run([loop]) }
        var big = Folder()
        big.texts["big.txt"] = String(repeating: String(repeating: "a", count: 70) + "\n", count: 400)
        await #expect(throws: AIProblem.tooMuchRead) { _ = try await run([answer("", [call(.read, ["path": "big.txt"])])], big) }
    }

    @Test func aLongFileIsReadInParts() async {
        var folder = Folder()
        folder.texts["long.txt"] = (1...1000).map(String.init).joined(separator: "\n")
        var work = AIWork(request, files: folder)
        #expect(await work.result(of: call(.read, ["path": "long.txt"])).hasPrefix("Lines 1 to 400 of 1000 of long.txt. The file goes on at line 401."))
        #expect(await work.result(of: call(.read, ["path": "long.txt", "first_line": 801])).hasPrefix("Lines 801 to 1000 of 1000 of long.txt.\n\n801"))
        #expect(await work.result(of: call(.search, ["query": "1"])).hasSuffix("There may be more. Search for a longer text."))
    }

    @Test func callsComeInParts() {
        var stream = ChatStream()
        stream.read(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"read_file","arguments":""}}]}}]}"#)
        stream.read(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"path\":"}}]}}]}"#)
        stream.read(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"a\"}"}}]}}]}"#)
        #expect(!stream.isDone)
        stream.read(#"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#)
        #expect(stream.isDone && stream.calls == [AIToolCall(id: "a", name: "read_file", arguments: #"{"path":"a"}"#)])
    }

    @Test func aConversationGoesOverTheWire() throws {
        let data = ChatAPI.body([.system("s"), .user("u"), .assistant("", calls: [AIToolCall(id: "a", name: "read_file", arguments: "{}")]), .tool("t", id: "a")],
                                model: "m", tools: true)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""tool_calls":[{"function":{"arguments":"{}","name":"read_file"},"id":"a","type":"function"}]"#))
        #expect(text.contains(#"{"content":"t","role":"tool","tool_call_id":"a"}"#))
        #expect(AITool.allCases.allSatisfy { text.contains("\"name\":\"\($0.rawValue)\"") })
    }

    @Test func aSectionToAddDoesNotReplaceTheDocument() {
        let readme = "# Hive monitor\n\nIt keeps the weight of each hive.\n", section = "## Settings\n\n| Variable | Default |\n| --- | --- |\n| PORT | 8099 |\n"
        let ask = "Add a section about the settings"
        #expect(AIPlacement.guess(answer: section, document: readme, instruction: ask) == .end)
        #expect(AIPlacement.guess(answer: section, document: readme, instruction: ask, caret: 20) == .caret)
        #expect(AIPlacement.guess(answer: readme + "\n" + section, document: readme, instruction: ask) == .document)
        #expect(AIPlacement.guess(answer: "\"one\"\n\"two\"", document: "one\ntwo", instruction: "add quotes around each line") == .document)
    }

    // MARK: The files

    @Test func hiddenAndIgnoredFilesAreNotThere() {
        let paths = ["a.txt", ".env", "keys.json", "Sources/b.swift", "Sources/.secret/c.txt", "lib/d.c", "lib/out.o", "old/e.txt", "odd/f.txt"]
        #expect(AIFolderRules.allowed(paths, repositories: [:]) == ["a.txt", "keys.json", "Sources/b.swift", "lib/d.c", "lib/out.o", "old/e.txt", "odd/f.txt"])
        // "lib" is known to the outer repository, "old" is ignored by it, and git can't say what "odd" has.
        let repositories: [String: Set<String>?] = ["": ["a.txt", ".env", "Sources/b.swift", "lib/", "odd/"], "lib": ["d.c"], "old": ["e.txt"], "odd": nil as Set<String>?]
        #expect(AIFolderRules.allowed(paths, repositories: repositories) == ["a.txt", "Sources/b.swift", "lib/d.c"])
    }
}
