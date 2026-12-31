import Foundation

/// The part of the OpenAI API that Kiri uses, as many servers have it:
/// the list of models and chat completions. Only what goes over the wire;
/// the app sends it (`AIServerClient`).
public enum ChatAPI {
    /// The body of a request whose answer comes in parts. It has no limit
    /// of its own: servers disagree on its name, and Kiri stops an answer
    /// that is too long.
    public static func body(_ request: AIRequest, model: String) -> Data {
        body([.system(request.rules), .user(request.prompt)], model: model, tools: false)
    }

    /// The same for a conversation, with Kiri's tools (`AITool`) or without.
    public static func body(_ messages: [ChatMessage], model: String, tools: Bool) -> Data {
        var json: [String: Any] = ["model": model, "messages": messages.map(\.json), "stream": true]
        if tools { json["tools"] = AITool.allCases.map(\.json) }
        return (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Asks for one call of a tool, for the Test button.
    public static func toolTest(model: String) -> Data {
        let json: [String: Any] = [
            "model": model, "stream": false,
            "messages": [["role": "user", "content": "Read the file notes.txt with the tool."]],
            "tools": [["type": "function", "function": [
                "name": "readFile", "description": "Reads a file.",
                "parameters": ["type": "object", "properties": ["path": ["type": "string"]], "required": ["path"]],
            ] as [String: Any]] as [String: Any]],
        ]
        return (try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys)) ?? Data()
    }

    /// The answer calls a tool.
    public static func callsTool(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Chunk.self, from: data))?.choices?.first?.message?.tool_calls?.isEmpty == false
    }

    /// The ids of the models, as the server lists them.
    public static func models(_ data: Data) -> [String]? {
        struct List: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        return (try? JSONDecoder().decode(List.self, from: data))?.data.map(\.id)
    }

    /// What a server says went wrong: `{"error": {"message": …}}`,
    /// `{"error": "…"}` or `{"detail": "…"}`. One line, not long.
    public static func errorMessage(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let text = (json["error"] as? [String: Any])?["message"] as? String ?? json["error"] as? String
            ?? json["detail"] as? String ?? json["message"] as? String
        return text.flatMap { line($0, longest: 200) }
    }

    /// The first line of what a server or a model says, to show to the person.
    static func line(_ text: String, longest: Int) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first.map(String.init), !line.isEmpty else { return nil }
        let clean = String(line.filter { !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } })
        return clean.count > longest ? clean.prefix(longest - 1) + "…" : clean
    }

    struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Part: Decodable {
                struct Call: Decodable {
                    struct Function: Decodable {
                        let name: String?
                        let arguments: String?
                    }

                    let index: Int?
                    let id: String?
                    let function: Function?
                }

                let content: String?
                let reasoning_content: String?
                let reasoning: String?
                let tool_calls: [Call]?
            }

            let delta: Part?
            let message: Part?
            let finish_reason: String?
        }

        let choices: [Choice]?
    }
}

/// One message of a conversation with a server.
public enum ChatMessage: Equatable, Sendable {
    case system(String), user(String)
    case assistant(String, calls: [AIToolCall])
    /// What a tool gave, for the call with this id.
    case tool(String, id: String)

    /// How much of it there is to read, in UTF-16 units.
    var length: Int {
        switch self {
        case .system(let text), .user(let text), .tool(let text, _): text.utf16.count
        case .assistant(let text, let calls): calls.reduce(text.utf16.count) { $0 + $1.arguments.utf16.count }
        }
    }

    var json: [String: Any] {
        switch self {
        case .system(let text): return ["role": "system", "content": text]
        case .user(let text): return ["role": "user", "content": text]
        case .tool(let text, let id): return ["role": "tool", "content": text, "tool_call_id": id]
        case .assistant(let text, let calls):
            guard !calls.isEmpty else { return ["role": "assistant", "content": text] }
            let list = calls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any] }
            return ["role": "assistant", "content": text, "tool_calls": list]
        }
    }
}

/// A tool that the model wants to use. The arguments are JSON, as it wrote them.
public struct AIToolCall: Equatable, Sendable {
    public internal(set) var id: String
    public internal(set) var name: String
    public internal(set) var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// An answer as it comes in, line by line of the event stream.
public struct ChatStream: Equatable, Sendable {
    /// The answer until now.
    public private(set) var text = ""
    /// The tools that the model wants to use, complete when `isDone`.
    public private(set) var calls: [AIToolCall] = []
    /// All that the model wrote until now, in UTF-16 units.
    public var length: Int { ChatMessage.assistant(text, calls: calls).length }
    /// The model thinks, and has written nothing yet.
    public private(set) var isThinking = false
    /// The server said that the answer is complete.
    public private(set) var isDone = false
    /// Why it is not all of it, or nothing.
    public private(set) var problem: AIProblem?

    public init() {}

    /// A line of the stream. Comments, event names and empty lines say nothing.
    public mutating func read(_ line: String) {
        guard line.hasPrefix("data:") else { return }
        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" { isDone = true } else { read(Data(data.utf8)) }
    }

    /// One part of the answer, or all of it from a server that sends it at once.
    public mutating func read(_ data: Data) {
        guard let chunk = try? JSONDecoder().decode(ChatAPI.Chunk.self, from: data), let choices = chunk.choices else {
            if let message = ChatAPI.errorMessage(data) { problem = .server(message) }
            return
        }
        guard let choice = choices.first else { return }
        let part = choice.delta ?? choice.message
        if let content = part?.content, !content.isEmpty {
            text += content
            isThinking = false
        } else if text.isEmpty, part?.reasoning_content?.isEmpty == false || part?.reasoning?.isEmpty == false {
            isThinking = true
        }
        for (place, call) in (part?.tool_calls ?? []).enumerated() { add(call, at: call.index ?? place) }
        switch choice.finish_reason {
        case nil: break
        case "length": problem = .answerCut
        case "content_filter": problem = .refused
        default: isDone = true
        }
    }

    /// A part of a call: the first has its name, the others more of its arguments.
    private mutating func add(_ part: ChatAPI.Chunk.Choice.Part.Call, at index: Int) {
        guard index >= 0, index <= calls.count, index < 100 else { return }
        if index == calls.count { calls.append(AIToolCall(id: "call-\(index)", name: "", arguments: "")) }
        if let id = part.id, !id.isEmpty { calls[index].id = id }
        if let name = part.function?.name, calls[index].name.isEmpty { calls[index].name = name }
        calls[index].arguments += part.function?.arguments ?? ""
        isThinking = false
    }
}

/// Why there is no change to look at, in words for the person.
public enum AIProblem: Error, Equatable, Sendable {
    /// Apple's model.
    case refused, language, busy, appleUnavailable
    /// The text and an answer don't fit in the model. `selected`: it was marked.
    case tooLong(selected: Bool)
    /// The server.
    case tooManySteps, tooMuchRead
    /// The model's own reason why it did nothing.
    case says(String)
    case noServer, noAnswer(String), wrongKey, notFound(String), server(String), insecure(String)
    /// Any of them.
    case tookTooLong, answerTooLong, answerCut, empty, unchanged, textChanged
    case other(String)

    public var text: String {
        switch self {
        case .refused: "The model refused this text or request. Its safety filter can also stop harmless text. Try other words or a smaller part."
        case .language: "Apple’s model doesn’t know this language."
        case .busy: "Apple’s model is busy. Try again in a moment."
        case .appleUnavailable: "Apple’s model isn’t available now. Settings ▸ AI says why."
        case .tooLong(let selected): selected ? "The selected text is too long for the model. Select a smaller part."
            : "The document is too long for the model. Select a part of it first."
        case .tooManySteps: "The model used \(AIWork.mostCalls) tools and had no answer, so Kiri stopped it. Ask for a smaller change."
        case .tooMuchRead: "The model read more than a request may have, so Kiri stopped it. Ask for a smaller change, or name the files."
        case .says(let reason): "The model says: \(reason)"
        case .noServer: "There is no AI server yet. Add its address in Settings ▸ AI."
        case .noAnswer(let name): "\(name) doesn’t answer. Is the server running?"
        case .wrongKey: "The server refused the API key. Check it in Settings ▸ AI."
        case .notFound(let name): "\(name) has no chat API at this address, or not this model. Check both in Settings ▸ AI."
        case .server(let message): "The server says: \(message)"
        case .insecure(let name): "macOS allows http only on your own network. Use an https address for \(name)."
        case .tookTooLong: "The model took too long, so Kiri stopped it. Try a smaller part."
        case .answerTooLong: "The model didn’t stop writing, so Kiri stopped it. Try again, or say how long the text may be."
        case .answerCut: "The answer was cut off before its end. Try a smaller part."
        case .empty: "The model wrote nothing. Try other words."
        case .unchanged: "The model changed nothing."
        case .textChanged: "The text was edited, so that answer no longer fits. Ask again."
        case .other(let message): message
        }
    }
}
