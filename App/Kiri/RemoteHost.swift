import AppKit
import KiriKit

/// The person said no to a question of ssh or sudo.
nonisolated struct RemoteCancelled: Error {}

/// A host that ssh reaches: its connection, which every tab and folder of
/// it shares, and the questions that come up while it connects.
///
/// Nothing connects until something is asked of the host, and never by
/// itself: a person opened, selected or saved something. The work runs off
/// the main thread, and hears its answers through `OnMain`, so that it goes
/// on while Kiri quits.
@Observable final class RemoteHost {
    nonisolated let name: String
    /// The host's name in the interface: without the account.
    nonisolated let shortName: String
    @ObservationIgnored nonisolated let connection: SSHConnection
    /// What `kiri-askpass` says to be answered for this host.
    @ObservationIgnored nonisolated let token = UUID().uuidString

    /// There is a connection, as far as is known.
    private(set) var isConnected = false
    /// Something ssh waits for that isn't an answer: a touch on a security key.
    private(set) var notice: String?

    /// The window that asked for the host last: its questions show there.
    @ObservationIgnored weak var window: DocumentNSWindow?

    /// What a process of ssh has asked for. (With a jump host there are
    /// several, and they may ask for the same.)
    private struct Asked: Hashable {
        let key: RemoteSecrets.Key
        let process: Int
    }
    /// How often each was asked for in this try to connect (`RemoteAskpass`).
    @ObservationIgnored private var asked: [Asked: Int] = [:]
    /// What the person answered last to each, and to which time of asking by
    /// the process that got the answer last.
    @ObservationIgnored private var given: [RemoteSecrets.Key: (answer: Answer, time: Int)] = [:]
    /// A one-time code was asked for after the password.
    @ObservationIgnored private var askedForCode = false
    /// The questions of a try that is over are being taken away.
    @ObservationIgnored private var isEnding = false
    @ObservationIgnored nonisolated private let cancelled = RemoteFlag()

    /// A secret that the person typed.
    nonisolated struct Answer: Sendable {
        let secret: String
        let remember: Bool
    }

    fileprivate init(name: String, launcher: SSHCommand) {
        self.name = name
        shortName = RemoteLocation(host: name, path: "/")?.hostName ?? name
        var launcher = launcher
        launcher.environment["KIRI_ASKPASS_TOKEN"] = token
        connection = SSHConnection(host: name, launcher: launcher)
    }

    // MARK: Connecting

    /// The host's files, connecting first if need be.
    nonisolated func files() async throws -> SFTPClient {
        if await connection.isConnected { return try await connection.files() }
        await connection.whenClosed { _ in OnMain.run { self.isConnected = false } }
        do {
            let client = try await connection.files()
            // (Cancelled at the last moment, or ssh got in with another key.)
            guard !cancelled.isSet else {
                await connection.disconnect()
                throw RemoteCancelled()
            }
            OnMain.run { self.attemptEnded(connected: true) }
            return client
        } catch {
            let wasCancelled = cancelled.isSet
            OnMain.run { self.attemptEnded(connected: false) }
            throw wasCancelled ? RemoteCancelled() : error
        }
    }

    /// The host's files with sudo's rights, which the person is asked the
    /// password for.
    nonisolated func elevatedFiles() async throws -> SFTPClient {
        _ = try await files()
        do {
            let client = try await withSudo { try await connection.elevatedFiles(password: $0) }
            OnMain.run { self.attemptEnded(connected: true) }
            return client
        } catch SudoError.cancelled {
            OnMain.run { self.attemptEnded(connected: false) }
            throw RemoteCancelled()
        } catch {
            OnMain.run { self.attemptEnded(connected: false) }
            throw error
        }
    }

    nonisolated func files(elevated: Bool) async throws -> SFTPClient {
        elevated ? try await elevatedFiles() : try await files()
    }

    /// Does something with sudo. It gets what to ask the password with, and
    /// what the person typed last is kept when all of it has worked: then it
    /// is the one that sudo took.
    nonisolated func withSudo<T: Sendable>(_ work: (@escaping SSHConnection.Password) async throws -> T) async throws -> T {
        let typed = SudoAnswer()
        let result = try await work { again in
            await withCheckedContinuation { c in
                OnMain.run { self.askForSudo(again: again, typed) { c.resume(returning: $0) } }
            }
        }
        OnMain.run { if let answer = typed.last { RemoteSecrets.keep(answer.secret, for: .sudo(on: self.name), inKeychain: answer.remember) } }
        return result
    }

    /// What the person typed last for one use of sudo.
    private final class SudoAnswer { var last: Answer? }

    private func attemptEnded(connected: Bool) {
        if connected, !isConnected {
            isConnected = true
            // Folder windows that came back at launch and wait for it.
            for tree in FolderSessions.remote where tree.host === self { tree.hostConnected() }
        }
        if connected { keep(given) }
        given = [:]
        asked = [:]
        askedForCode = false
        if notice != nil { notice = nil }
        // Whatever ssh still asks, nobody waits for. (That is no Cancel of
        // the person's: a connection that is there stays.)
        isEnding = true
        RemoteQuestions.shared.drop(from: self)
        isEnding = false
        cancelled.clear()
    }

    /// Keeps the secrets that ssh has taken. That there is a connection does
    /// not say it: another key may have got in after them. But ssh asks again
    /// for a wrong one, up to its number of tries. So the last thing typed
    /// was right if ssh could have asked once more. The answer to its last
    /// try is not kept: nobody can tell.
    private func keep(_ given: [RemoteSecrets.Key: (answer: Answer, time: Int)]) {
        guard !given.isEmpty else { return }
        Task.detached { [connection] in
            guard let tries = await connection.passwordTries() else { return }
            OnMain.run {
                for (key, typed) in given where typed.time < tries && !typed.answer.secret.isEmpty {
                    RemoteSecrets.keep(typed.answer.secret, for: key, inKeychain: typed.answer.remember)
                }
            }
        }
    }

    /// The person gives up connecting.
    func cancel() {
        cancelled.set()
        disconnect()
    }

    private func disconnect() { Task.detached { [connection] in await connection.disconnect() } }

    // MARK: Questions

    /// ssh asks something (`RemoteAskpass`). A secret that is known is
    /// given without a word, once: when the same ssh asks again, it was wrong.
    fileprivate func answer(_ question: RemoteAskpass.Question, reply: @escaping RemoteAskpass.Reply) {
        guard !cancelled.isSet else { reply(nil); return }
        let prompt = SSHPrompt(question.text, hint: question.hint)
        if prompt.kind == .notice {
            notice = prompt.text
            reply(nil)
            return
        }
        ask(prompt, key: RemoteSecrets.Key(prompt, host: name), process: question.process) { [weak self] answer in
            if answer == nil, let self, !isEnding { cancel() }
            reply(answer)
        }
    }

    private func askForSudo(again: Bool, _ typed: SudoAnswer, reply: @escaping @MainActor @Sendable (String?) -> Void) {
        let key = RemoteSecrets.Key.sudo(on: name)
        func askPerson() {
            RemoteQuestions.shared.ask(RemoteQuestion(host: self, prompt: nil, again: again) { answer, remember in
                typed.last = answer.map { Answer(secret: $0, remember: remember) }
                reply(answer)
            })
        }
        if again {
            RemoteSecrets.forget(key)
            askPerson()
            return
        }
        RemoteSecrets.find(key) { secret in
            if let secret { reply(secret) } else { askPerson() }
        }
    }

    private func ask(_ prompt: SSHPrompt, key: RemoteSecrets.Key?, process: Int, reply: @escaping @MainActor @Sendable (String?) -> Void) {
        let time = key.map { (asked[Asked(key: $0, process: process)] ?? 0) + 1 } ?? 1
        func askPerson(again: Bool) {
            RemoteQuestions.shared.ask(RemoteQuestion(host: self, prompt: prompt, again: again) { [weak self] answer, remember in
                if let key, let answer { self?.given[key] = (Answer(secret: answer, remember: remember), time) }
                reply(answer)
            })
        }
        guard let key else {
            if prompt.kind == .code { askedForCode = true }
            askPerson(again: false)
            return
        }
        let codeCameAfter = askedForCode
        askedForCode = false
        asked[Asked(key: key, process: process)] = time
        guard time == 1 else {
            given[key] = nil
            // A host that asks for both again doesn't say which was wrong:
            // most often it is the code, so a password that is kept stays.
            if codeCameAfter {
                askPerson(again: false)
                return
            }
            RemoteSecrets.forget(key)
            askPerson(again: true)
            return
        }
        // Typed for another ssh of this try, a jump host's.
        if let typed = given[key] {
            given[key] = (typed.answer, time)
            reply(typed.answer.secret)
            return
        }
        RemoteSecrets.find(key) { secret in
            if let secret { reply(secret) } else { askPerson(again: false) }
        }
    }
}

nonisolated final class RemoteFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    func clear() { lock.withLock { value = false } }
}

/// The hosts of this launch. Nothing here exists until the first remote
/// file: the socket for ssh's questions is made then.
enum RemoteHosts {
    private static var hosts: [String: RemoteHost] = [:]
    private static var askpass: RemoteAskpass?
    private static var started = false

    static func host(_ name: String) -> RemoteHost {
        if let host = hosts[name] { return host }
        start()
        let host = RemoteHost(name: name, launcher: launcher)
        hosts[name] = host
        return host
    }

    static func host(of location: RemoteLocation) -> RemoteHost { host(location.host) }

    /// The names the Open Remote panel offers from the person's ssh
    /// configuration.
    @concurrent nonisolated static func configured() async -> [String] {
        SSHConfigHosts.names(in: configuration)
    }

    nonisolated private static var configuration: URL {
        #if DEBUG || KIRI_SELFTEST
        if isTest { return testFolder?.appendingPathComponent("ssh_config") ?? URL(fileURLWithPath: "/dev/null") }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
    }

    private static func start() {
        guard !started else { return }
        started = true
        Task.detached(priority: .utility) { RemoteCopy.clean() }
        askpass = try? RemoteAskpass { question, reply in
            OnMain.run {
                guard let host = hosts.values.first(where: { $0.token == question.token }) else { reply(nil); return }
                host.answer(question, reply: reply)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                askpass?.stop()
                RemoteCopy.clean(own: true)
                for name in hosts.keys { launcher.disconnect(name) }
            }
        }
        // What has changed on the hosts while the person was elsewhere.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { checkForChanges() }
        }
    }

    /// Every open file and folder of a host that is connected.
    static func checkForChanges() {
        for tree in FolderSessions.remote { tree.checkForChanges() }
        for document in NSDocumentController.shared.documents { (document as? KiriDocument)?.remote?.checkForChanges() }
    }

    private static var launcher: SSHCommand {
        var environment = ProcessInfo.processInfo.environment
        // ssh asks through Kiri, also when Kiri was started from a terminal.
        environment["SSH_ASKPASS"] = Bundle.main.url(forResource: "kiri-askpass", withExtension: nil)?.path ?? "/usr/bin/false"
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment["KIRI_ASKPASS_SOCKET"] = askpass?.path
        var command = SSHCommand(environment: environment, controlFolder: RemoteFolder.sockets)
        #if DEBUG || KIRI_SELFTEST
        // A test launch never reads the person's ssh configuration, keys,
        // agent or known hosts: it has the test server's, or none.
        if isTest {
            command.options = testFolder.map { ["-F", $0.path + "/ssh_config"] }
                ?? ["-F", "/dev/null", "-o", "IdentityAgent=none", "-o", "IdentityFile=none", "-o", "UserKnownHostsFile=/dev/null"]
            if let program = UserDefaults.standard.string(forKey: "KiriRemoteSSH") { command.executable = URL(fileURLWithPath: program) }
        }
        #endif
        return command
    }

    #if DEBUG || KIRI_SELFTEST
    nonisolated private static let isTest = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Kiri") }
    /// -KiriRemoteFolder <folder>: the folder of `scripts/test-sshd.sh`.
    nonisolated static var testFolder: URL? {
        UserDefaults.standard.string(forKey: "KiriRemoteFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    #endif
}
