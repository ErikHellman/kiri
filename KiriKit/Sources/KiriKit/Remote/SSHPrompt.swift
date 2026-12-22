import Foundation

/// A question ssh asks while it connects, which it gives to the program
/// that `SSH_ASKPASS` names as plain text. What it is about is read from
/// that text: ssh says it no other way.
///
/// A host writes the text of some questions itself (one-time codes and the
/// like). ssh puts the account in parentheses before those, `(user@host) `,
/// so a host can't pass its own question off as one about a key on this Mac.
public struct SSHPrompt: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The host is not known yet. The fingerprint of its key, when the
        /// question has it.
        case hostKey(fingerprint: String?)
        /// The passphrase of a key file on this Mac.
        case passphrase(key: String)
        /// A password, of this account when the question says which.
        case password(account: String?)
        /// Anything else: a one-time code, a PIN, a choice. Never kept.
        case code
        /// Nothing to answer: ssh waits for a touch on a security key.
        case notice
    }

    public let kind: Kind
    /// What ssh asked, for the person to read.
    public let text: String

    /// The longest question that is shown.
    static let limit = 4000

    /// - Parameter hint: what ssh says in `SSH_ASKPASS_PROMPT`: "confirm",
    ///   "none" or nothing.
    public init(_ raw: String, hint: String = "") {
        let text = Self.cleaned(raw)
        self.text = text
        let lower = text.lowercased()
        let (account, question) = Self.account(in: text)
        if hint == "none" {
            kind = .notice
        } else if account == nil, lower.contains("(yes/no") || lower.hasPrefix("please type 'yes'") || hint == "confirm" {
            let found = text.range(of: "(SHA256:[A-Za-z0-9+/=]+|MD5:[0-9a-f:]+)", options: .regularExpression)
            kind = .hostKey(fingerprint: found.map { String(text[$0]) })
        } else if account == nil, let key = Self.match("^Enter passphrase for (?:key )?['\"]?(.+?)['\"]?: ?$", in: text) {
            kind = .passphrase(key: key)
        } else if account == nil, let name = Self.match("^(\\S+)'s password: ?$", in: text) {
            kind = .password(account: name)
        } else if question.range(of: "^password(?: for [^:]+)? ?:? ?$", options: [.regularExpression, .caseInsensitive]) != nil {
            kind = .password(account: account)
        } else {
            kind = .code
        }
    }

    /// Whether the answer may be kept, in memory or in the keychain.
    public var canBeRemembered: Bool {
        switch kind {
        case .passphrase, .password: true
        case .hostKey, .code, .notice: false
        }
    }

    /// The answer is typed unseen.
    public var isSecret: Bool {
        switch kind {
        case .passphrase, .password, .code: true
        case .hostKey, .notice: false
        }
    }

    /// `(user@host) Password:` as its account and its question.
    private static func account(in text: String) -> (String?, String) {
        guard text.hasPrefix("("), let close = text.firstIndex(of: ")") else { return (nil, text) }
        let account = String(text[text.index(after: text.startIndex)..<close])
        guard account.contains("@"), !account.contains(where: \.isWhitespace) else { return (nil, text) }
        return (account, text[text.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func match(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(found.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// `raw` without what a terminal would act on, and no longer than `limit`.
    public static func cleaned(_ raw: String) -> String {
        let kept = raw.unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }
        return String(String(String.UnicodeScalarView(kept)).prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
            // (The space after the colon is part of how ssh asks; the patterns allow for it.)
    }
}
