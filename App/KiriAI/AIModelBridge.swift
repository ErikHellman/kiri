import Foundation

/// How the app and `KiriAI.framework` talk. This file is in both: the app
/// doesn't link the framework, and finds the class by its name
/// (`AppleModelPlugin`). An Objective-C protocol is the same one in both.
@objc(KiriAIModelBridge) protocol AIModelBridge: NSObjectProtocol {
    /// Whether macOS lets Kiri use the model: a raw `AppleModelState`.
    var state: String { get }
    /// How many tokens a request and its answer have together.
    var contextSize: Int { get }
    /// Starts a request. `onText` gets all of the answer until now, each
    /// time there is more of it. `onEnd` comes one time: nil for a complete
    /// answer, else an `AIModelFailure` or a text for the person.
    func start(rules: String, prompt: String, onText: @escaping (String) -> Void, onEnd: @escaping (String?) -> Void)
    /// Ends it: `onEnd` comes with `cancelled`.
    func cancel()
}

/// Why a request to Apple's model gave no answer.
enum AIModelFailure: String {
    case cancelled, refused, language, busy, unavailable, tooLong
}
