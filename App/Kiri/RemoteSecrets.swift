import Foundation
import KiriKit
import Security

/// The passwords and passphrases the person has given: in memory until Kiri
/// quits, and in the Keychain when they chose Remember. One-time codes never
/// get here (`SSHPrompt.canBeRemembered`).
enum RemoteSecrets {
    /// What a secret is for: the password of an account, the passphrase of a
    /// key file on this Mac, or the password for sudo on a host.
    nonisolated struct Key: Hashable, Sendable {
        let account: String

        static func sudo(on host: String) -> Key { Key(account: "sudo " + host) }

        init(account: String) { self.account = account }

        /// The key of what ssh asks for while it connects to `host`; nil for
        /// what is never kept.
        init?(_ prompt: SSHPrompt, host: String) {
            switch prompt.kind {
            case .password(let account): self.account = "password " + (account ?? host)
            case .passphrase(let key): account = "passphrase " + key
            case .hostKey, .code, .notice: return nil
            }
        }
    }

    /// The Keychain service: Kiri's own, or a test's.
    nonisolated static let service: String = {
        #if DEBUG || KIRI_SELFTEST
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Kiri") }) { return "se.hellsoft.kiri.ssh.test-\(getpid())" }
        #endif
        return "se.hellsoft.kiri.ssh"
    }()

    private static var inMemory: [Key: String] = [:]
    /// One thing at a time: what is forgotten and then given anew is kept.
    private static let keychain = DispatchQueue(label: "se.hellsoft.kiri.keychain", qos: .userInitiated)

    /// The secret for `key`, from memory or the Keychain. The Keychain may
    /// ask the person first, so it is read off the main thread.
    static func find(_ key: Key, then done: @escaping @MainActor @Sendable (String?) -> Void) {
        if let secret = inMemory[key] {
            done(secret)
            return
        }
        keychain.async {
            let secret = Self.inKeychain(key)
            OnMain.run { done(secret) }
        }
    }

    /// Keeps a secret that worked.
    static func keep(_ secret: String, for key: Key, inKeychain: Bool) {
        inMemory[key] = secret
        guard inKeychain else { return }
        keychain.async { Self.store(secret, for: key) }
    }

    /// Forgets a secret that didn't work, everywhere.
    static func forget(_ key: Key) {
        inMemory[key] = nil
        keychain.async { Self.delete(key) }
    }

    // MARK: The Keychain

    nonisolated private static func query(_ key: Key) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key.account]
    }

    nonisolated static func inKeychain(_ key: Key) -> String? {
        var query = query(key)
        query[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private static func store(_ secret: String, for key: Key) {
        let data = Data(secret.utf8)
        let update = [kSecValueData: data] as CFDictionary
        if SecItemUpdate(query(key) as CFDictionary, update) == errSecItemNotFound {
            var new = query(key)
            new[kSecValueData] = data
            new[kSecAttrLabel] = "Kiri: " + key.account
            SecItemAdd(new as CFDictionary, nil)
        }
    }

    nonisolated static func delete(_ key: Key) { SecItemDelete(query(key) as CFDictionary) }

    #if DEBUG || KIRI_SELFTEST
    /// As after a relaunch: only the Keychain knows.
    static func selfTestForgetMemory() { inMemory = [:] }

    /// Everything the test kept. (Its service has a name of its own.)
    static func selfTestClean() {
        guard service.contains(".test-") else { return }
        while SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) == errSecSuccess {}
    }
    #endif
}
