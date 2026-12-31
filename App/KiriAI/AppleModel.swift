import Foundation
import FoundationModels

/// Apple's model, the only code of Kiri that uses FoundationModels. The app
/// loads this framework at the first use of Ask AI, or when Settings ▸ AI
/// shows, and never at launch. One object does one request.
@objc(KiriAppleModel) final class AppleModel: NSObject, AIModelBridge {
    /// With the guardrails that Apple has for changing a text that the
    /// person already has: the default ones stop far more harmless text.
    private let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    private var work: Task<Void, Never>?

    var state: String {
        switch model.availability {
        case .available: "available"
        case .unavailable(.deviceNotEligible): "notEligible"
        case .unavailable(.appleIntelligenceNotEnabled): "turnedOff"
        case .unavailable(.modelNotReady): "notReady"
        case .unavailable: "unavailable"
        }
    }

    var contextSize: Int {
        #if compiler(>=6.3)
        model.contextSize
        #else
        // (The SDK of an older Xcode doesn't have it.)
        4096
        #endif
    }

    /// (No `maximumResponseTokens`: an answer that reaches it ends there
    /// without a word about it. The app has limits of its own.)
    func start(rules: String, prompt: String, onText: @escaping (String) -> Void, onEnd: @escaping (String?) -> Void) {
        let session = LanguageModelSession(model: model, instructions: rules)
        work = Task {
            do {
                for try await part in session.streamResponse(to: prompt) { onText(part.content) }
                onEnd(Task.isCancelled ? AIModelFailure.cancelled.rawValue : nil)
            } catch {
                onEnd(Task.isCancelled || error is CancellationError ? AIModelFailure.cancelled.rawValue : Self.reason(for: error))
            }
        }
    }

    func cancel() { work?.cancel() }

    /// macOS 26 throws `LanguageModelSession.GenerationError`, macOS 27 also
    /// `LanguageModelError`, which the SDK of Xcode 26 doesn't know. The
    /// names of their cases say the same. The mirror has the name: the error
    /// describes itself with a sentence.
    static func reason(for error: Error) -> String {
        let name = (Mirror(reflecting: error).children.first?.label ?? String(reflecting: error)).lowercased()
        func has(_ words: String...) -> Bool { words.contains(where: name.contains) }
        let failure: AIModelFailure? = if has("exceededcontextwindowsize", "contextsizeexceeded") {
            .tooLong
        } else if has("guardrailviolation", "refusal") {
            .refused
        } else if has("unsupportedlanguageorlocale") {
            .language
        } else if has("ratelimited", "concurrentrequests") {
            .busy
        } else if has("assetsunavailable") {
            .unavailable
        } else {
            nil
        }
        return failure?.rawValue ?? error.localizedDescription
    }
}
