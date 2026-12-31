import Foundation
import KiriKit

/// An answer on its way, for the prompt's line.
nonisolated struct AIProgress: Equatable, Sendable {
    var text = ""
    var isThinking = false
    /// What the model does with the files of the folder.
    var step: AIWork.Step?
}

/// `KiriAI.framework`: Apple's model. The app embeds it but doesn't link it,
/// so FoundationModels loads at the first use of Ask AI or with Settings ▸
/// AI, and never at launch.
enum AppleModelPlugin {
    static let bundleURL: URL? = Bundle.main.privateFrameworksURL?.appendingPathComponent("KiriAI.framework")

    private static let type: NSObject.Type? = {
        guard let bundleURL, let bundle = Bundle(url: bundleURL), bundle.load() else { return nil }
        return NSClassFromString("KiriAppleModel") as? NSObject.Type
    }()

    static func make() -> (any AIModelBridge)? { type?.init() as? any AIModelBridge }

    /// (Asked each time: the person can turn Apple Intelligence on or off.)
    static var state: AppleModelState {
        #if DEBUG || KIRI_SELFTEST
        if let stateForTests { return stateForTests }
        #endif
        return make().flatMap { AppleModelState(rawValue: $0.state) } ?? .unavailable
    }

    /// The framework has been loaded (for the self-test: not at launch).
    static var isLoaded: Bool { bundleURL.flatMap { Bundle(url: $0)?.isLoaded } ?? false }

    #if DEBUG || KIRI_SELFTEST
    static var stateForTests: AppleModelState?
    #endif

    /// Asks Apple's model.
    static func ask(_ request: AIRequest, progress: @escaping (AIProgress) -> Void) async throws -> String {
        guard state == .available, let model = make() else { throw AIProblem.appleUnavailable }
        guard request.fits(context: model.contextSize) else { throw AIProblem.tooLong(selected: !request.isWholeDocument) }
        let run = AppleRun(model, request)
        let end = await withTaskCancellationHandler { await run.end(progress) } onCancel: { Task { @MainActor in run.cancel() } }
        try Task.checkCancellation()
        guard let end else { return run.answer }
        switch AIModelFailure(rawValue: end) {
        // (Not by the person: that was thrown above.)
        case .cancelled: throw AIProblem.answerTooLong
        case .refused: throw AIProblem.refused
        case .language: throw AIProblem.language
        case .busy: throw AIProblem.busy
        case .unavailable: throw AIProblem.appleUnavailable
        // The text and an answer of its length fit, so the answer is what grew.
        case .tooLong: throw AIProblem.answerTooLong
        case nil: throw AIProblem.other("Apple’s model stopped: \(end)")
        }
    }
}

/// One request to Apple's model, and what it has answered until now.
private final class AppleRun {
    private let model: any AIModelBridge
    private let request: AIRequest
    private(set) var answer = ""

    init(_ model: any AIModelBridge, _ request: AIRequest) {
        self.model = model
        self.request = request
    }

    func cancel() { model.cancel() }

    /// Runs it, and says how it ended (`AIModelBridge`).
    func end(_ progress: @escaping (AIProgress) -> Void) async -> String? {
        await withCheckedContinuation { done in
            model.start(rules: request.rules, prompt: request.prompt) { [self] text in
                answer = text
                progress(AIProgress(text: text))
                if text.utf16.count > request.longestAnswer { model.cancel() }
            } onEnd: { done.resume(returning: $0) }
        }
    }
}

/// The person's own server. It gets the request, its text and the API key,
/// and nothing else does: no cookies, no cache, and no redirect to another
/// server.
nonisolated struct AIServerClient: Sendable {
    let address: AIServerAddress
    let key: String?

    /// The most that is read of an answer, whatever it says.
    private static let mostBytes = 32_000_000

    /// The ids of the server's models.
    @concurrent func models() async throws -> [String] {
        let data = try await whole(request(address.models, timeout: 15))
        guard let models = ChatAPI.models(data) else { throw AIProblem.notFound(address.name) }
        return models
    }

    /// The model can call tools, as Kiri needs it to for more than one file.
    @concurrent func callsTools(model: String) async throws -> Bool {
        var call = request(address.chat, timeout: 120)
        call.httpMethod = "POST"
        call.httpBody = ChatAPI.toolTest(model: model)
        do {
            return ChatAPI.callsTool(try await whole(call))
        } catch AIProblem.server {
            // (Many servers refuse a request with tools that they can't do.)
            return false
        }
    }

    /// The answer, as it comes in.
    @concurrent func ask(_ request: AIRequest, model: String,
                         progress: @escaping @MainActor @Sendable (AIProgress) -> Void) async throws -> String {
        try check(request)
        return try await answer(ChatAPI.body(request, model: model), longest: request.longestAnswer, progress: progress).text
    }

    /// The same with the files of `folder`: the model can search and read
    /// them, and propose changes in them (`AIWork`).
    @concurrent func ask(_ request: AIRequest, in folder: AIFolder, model: String,
                         progress: @escaping @MainActor @Sendable (AIProgress) -> Void) async throws -> AIOutcome {
        try check(request)
        var work = AIWork(request, files: folder), hasAnswered = false
        do {
            return try await work.run { messages in
                let body = ChatAPI.body(messages, model: model, tools: true)
                let answer = try await answer(body, longest: max(request.longestAnswer, AIFolderRules.longestFile / 4), progress: progress)
                hasAnswered = true
                return answer
            } step: { await progress(AIProgress(step: $0)) }
        } catch AIProblem.server where !hasAnswered {
            // (Many servers refuse a request with tools that they can't do:
            // then it is about the text alone, as Settings says.)
            return .text(try await ask(request, model: model, progress: progress))
        }
    }

    private func check(_ request: AIRequest) throws {
        guard request.text.utf16.count <= AIRequest.longestForServer else { throw AIProblem.tooLong(selected: !request.isWholeDocument) }
    }

    /// One answer of the model, as it comes in.
    private func answer(_ body: Data, longest: Int, progress: @escaping @MainActor @Sendable (AIProgress) -> Void) async throws -> ChatStream {
        var call = self.request(address.chat, timeout: AIRequest.silenceLimit)
        call.httpMethod = "POST"
        call.httpBody = body
        call.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var stream = ChatStream(), line = Data(), other = Data(), total = 0, isEvents = false
        let clock = ContinuousClock()
        var shown = clock.now
        try await read(call) { byte in
            total += 1
            guard total <= Self.mostBytes else { throw AIProblem.answerTooLong }
            guard byte == 0x0A else {
                line.append(byte)
                return true
            }
            defer { line.removeAll(keepingCapacity: true) }
            guard line.starts(with: Data("data:".utf8)) else {
                // Not a stream: the answer at once, or a comment of one.
                if !isEvents { other += line + [0x0A] }
                return true
            }
            isEvents = true
            stream.read(String(decoding: line.last == 0x0D ? line.dropLast() : line, as: UTF8.self))
            if let problem = stream.problem { throw problem }
            guard stream.length <= longest else { throw AIProblem.answerTooLong }
            if clock.now - shown > .milliseconds(100) {
                shown = clock.now
                await progress(AIProgress(text: stream.text, isThinking: stream.isThinking))
            }
            return !stream.isDone
        }
        if !isEvents { stream.read(other + line) }
        if let problem = stream.problem { throw problem }
        // The connection ended before the answer did.
        guard stream.isDone else { throw stream.text.isEmpty ? AIProblem.notFound(address.name) : AIProblem.answerCut }
        return stream
    }

    // MARK: The connection

    private func request(_ url: URL, timeout: Double) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key, !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func whole(_ request: URLRequest) async throws -> Data {
        var data = Data()
        try await read(request) { byte in
            data.append(byte)
            guard data.count <= 4_000_000 else { throw AIProblem.answerTooLong }
            return true
        }
        return data
    }

    /// Sends `request` and gives each byte of a good answer to `take`, until
    /// that returns false.
    private func read(_ request: URLRequest, take: (UInt8) async throws -> Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = AIRequest.timeLimit
        let session = URLSession(configuration: configuration, delegate: SameServer(origin: address.origin), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var answered = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            answered = true
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var body = Data()
                for try await byte in bytes.prefix(64_000) { body.append(byte) }
                throw problem(status, body)
            }
            for try await byte in bytes where try await !take(byte) { break }
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw problem(error, answered: answered)
        }
        try Task.checkCancellation()
    }

    private func problem(_ status: Int, _ body: Data) -> AIProblem {
        switch status {
        case 401, 403: .wrongKey
        case 404, 405: .notFound(address.name)
        case 300..<400: .other("\(address.name) sends requests on to another server. Use the address of that one in Settings ▸ AI.")
        default: .server(ChatAPI.errorMessage(body) ?? "error \(status)")
        }
    }

    private func problem(_ error: URLError, answered: Bool) -> AIProblem {
        switch error.code {
        case .appTransportSecurityRequiresSecureConnection: .insecure(address.name)
        case .timedOut where answered: .tookTooLong
        case .networkConnectionLost where answered: .answerCut
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost:
            .noAnswer(address.name)
        default: .other("\(address.name): \(error.localizedDescription)")
        }
    }

    /// Follows a redirect only within the same server: another one is not
    /// what the person chose, and would get the text and the key.
    private final class SameServer: NSObject, URLSessionTaskDelegate {
        let origin: String

        init(origin: String) { self.origin = origin }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.flatMap(AIServerAddress.origin(of:)) == origin ? request : nil
        }
    }
}
