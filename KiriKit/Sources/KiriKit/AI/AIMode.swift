import Foundation

/// What Ask AI works with: Settings ▸ AI.
public enum AIMode: String, CaseIterable, Sendable {
    /// The command isn't in the menus, and nothing of it is loaded.
    case off
    /// Apple's model, on this Mac.
    case apple
    /// A server of the person's own, with an OpenAI compatible API.
    case server
}

/// Whether macOS lets an app use Apple's model.
public enum AppleModelState: String, Sendable {
    case available
    /// This Mac can't run it.
    case notEligible
    /// Apple Intelligence is off in System Settings.
    case turnedOff
    /// macOS still downloads it.
    case notReady
    /// Another reason, or it can't be asked.
    case unavailable
}

/// The notice at the first use of Ask AI: what it says, and what its first
/// line does. "Not now", in both, turns the feature off.
public enum AINotice: Equatable, Sendable {
    /// Apple's model works here: the notice turns it on.
    case turnOnApple
    /// It doesn't: the notice goes to the settings.
    case openSettings(AppleModelState)

    /// What to show when the command is chosen with `mode` in the settings
    /// (nil: never answered). Nil when there is nothing to ask.
    public static func due(mode: AIMode?, apple: AppleModelState) -> AINotice? {
        guard mode == nil else { return nil }
        return apple == .available ? .turnOnApple : .openSettings(apple)
    }

    public var title: String { "Ask AI to change your text" }

    public var text: String {
        let what = "Select text and say what to do with it: correct it, translate it, make it shorter. You see each change before it is made."
        return switch self {
        case .turnOnApple: what + " Kiri uses Apple’s model, and your text stays on this Mac."
        case .openSettings(let state): what + " " + state.need
        }
    }

    public var action: String {
        switch self {
        case .turnOnApple: "Turn On"
        case .openSettings: "Open Settings…"
        }
    }
}

extension AppleModelState {
    /// What the feature needs, for the notice.
    var need: String {
        switch self {
        case .available: ""
        case .turnedOff: "It needs Apple Intelligence, which is turned off on this Mac, or an AI server of your own."
        case .notReady: "It needs Apple Intelligence, which macOS is still downloading, or an AI server of your own."
        case .notEligible: "Apple Intelligence doesn’t run on this Mac, so it needs an AI server of your own."
        case .unavailable: "It needs Apple Intelligence, which isn’t available now, or an AI server of your own."
        }
    }

    /// Its line in Settings ▸ AI.
    public var status: String {
        switch self {
        case .available: "Ready. Your text stays on this Mac."
        case .turnedOff: "Apple Intelligence is turned off. Turn it on in System Settings."
        case .notReady: "macOS is still downloading Apple’s model. Try again later."
        case .notEligible: "This Mac can’t run Apple Intelligence."
        case .unavailable: "Apple’s model isn’t available now."
        }
    }
}
