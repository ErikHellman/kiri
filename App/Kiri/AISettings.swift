import Foundation
import KiriKit
import Observation
import Security

/// What Ask AI works with (Settings ▸ AI): the mode, and the person's own
/// server. The API key is in the Keychain (`AIKeychain`).
///
/// A test launch reads only what its arguments say (`-aiMode server`), and
/// writes nothing.
@Observable final class AISettings {
    static let shared = AISettings()

    /// Nil until the person answers the notice at the first use, or picks
    /// one in Settings.
    private(set) var mode: AIMode?
    /// The server's address as typed (`AIServerAddress`).
    var address: String { didSet { if address != oldValue { save(address, Prefs.aiServerKey) } } }
    /// The id of the server's model.
    var model: String { didSet { if model != oldValue { save(model, Prefs.aiModelKey) } } }

    private init() {
        let stored = Telemetry.allowed ? nil : UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        func read(_ key: String) -> String? {
            Telemetry.allowed ? UserDefaults.standard.string(forKey: key) : stored?[key] as? String
        }
        mode = read(Prefs.aiModeKey).flatMap(AIMode.init(rawValue:))
        address = read(Prefs.aiServerKey) ?? ""
        model = read(Prefs.aiModelKey) ?? ""
    }

    var server: AIServerAddress? { AIServerAddress(address) }

    /// The command is in the menus: until the person says no.
    var showsCommand: Bool { mode != .off }

    func choose(_ mode: AIMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        save(mode.rawValue, Prefs.aiModeKey)
    }

    private func save(_ value: String, _ key: String) {
        guard Telemetry.allowed else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    #if DEBUG || KIRI_SELFTEST
    /// As in a launch that has never seen Ask AI, or with these settings.
    func testStart(mode: AIMode?, address: String = "", model: String = "") {
        self.mode = mode
        self.address = address
        self.model = model
    }
    #endif
}

/// The API keys of the person's servers, each under the server it is for:
/// a key never goes to another server because the address was changed. The
/// Keychain can make the person wait, so it is read off the main thread.
nonisolated enum AIKeychain {
    /// The Keychain service: Kiri's own, or a test's.
    static let service: String = {
        #if DEBUG || KIRI_SELFTEST
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Kiri") }) { return "se.hellsoft.kiri.ai.test-\(getpid())" }
        #endif
        return "se.hellsoft.kiri.ai"
    }()

    private static func query(_ server: AIServerAddress) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: server.origin]
    }

    @concurrent static func key(for server: AIServerAddress) async -> String? {
        var query = query(server)
        query[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Keeps `key`, or with nil forgets the one there is. False when the
    /// Keychain refuses.
    @concurrent static func keep(_ key: String?, for server: AIServerAddress) async -> Bool {
        guard let key, !key.isEmpty else {
            let status = SecItemDelete(query(server) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query(server) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var new = query(server)
        new[kSecValueData] = data
        new[kSecAttrLabel] = "Kiri: AI server " + server.name
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }

    #if DEBUG || KIRI_SELFTEST
    /// Everything the test kept. (Its service has a name of its own.)
    static func selfTestClean() {
        guard service.contains(".test-") else { return }
        while SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) == errSecSuccess {}
    }
    #endif
}
