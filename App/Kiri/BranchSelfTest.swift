#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import SwiftUI

/// `-KiriBranchTest YES` (and part of `-KiriBehaviorTest`): the git branch
/// in the top bar, in repositories of the test's own in the temporary
/// folder. It names the branch of the file that shows, has its dot from a
/// change on disk to its commit, and follows a checkout, a detached HEAD
/// and a new file, all made outside Kiri; an ignored file is no change; a
/// file outside a repository has no branch; the repository's own
/// configuration starts no program; a narrow window has the symbol only.
extension SelfTest {
    static func branchStage(_ window: NSWindow) async {
        guard let git = GitRunner.executable() else {
            print("SELFTEST SKIP git branch: no git on this Mac")
            fflush(stdout)
            return
        }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-branch-test-\(getpid())")
        try? fm.removeItem(at: base)
        let repo = base.appendingPathComponent("repo"), hostile = base.appendingPathComponent("hostile")
        for folder in [repo, hostile] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: base) }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []

        @discardableResult
        func run(_ args: [String], in folder: URL) -> Bool {
            let p = Process()
            p.executableURL = git
            p.arguments = ["-C", folder.path, "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
            var env = ProcessInfo.processInfo.environment
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] { env[key] = "Ada Lovelace" }
            for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] { env[key] = "ada@example.com" }
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        func write(_ name: String, _ text: String, in folder: URL) -> URL {
            let url = folder.appendingPathComponent(name)
            try? Data(text.utf8).write(to: url)
            return url
        }
        func wait(_ seconds: Double = 8, until done: () -> Bool) async -> Bool {
            let clock = ContinuousClock()
            let start = clock.now
            while clock.now - start < .seconds(seconds) {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return done()
        }
        func open(_ url: URL) async -> DocumentTab? {
            let doc: NSDocument? = await withCheckedContinuation { c in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
            }
            guard let doc else { return nil }
            var found: DocumentTab?
            _ = await wait {
                found = DocumentWindow.tab(of: doc)
                return found?.window != nil && isShowing(doc)
            }
            return found
        }
        func close(_ tab: DocumentTab) async {
            let doc = tab.document
            doc.updateChangeCount(.changeCleared)
            closeTab(of: doc)
            _ = await wait { !NSDocumentController.shared.documents.contains { $0 === doc } }
        }

        let file = write("branch.txt", "one\n", in: repo)
        _ = write(".gitignore", "*.log\n", in: repo)
        let outside = write("outside.txt", "no repository\n", in: base)
        guard run(["init", "-q"], in: repo), run(["add", "."], in: repo), run(["commit", "-q", "-m", "Start"], in: repo) else {
            report(false, "the branch test's repository is made")
            return
        }
        guard let tab = await open(file), let tabs = tab.window?.tabs else { report(false, "the branch test's file opens"); return }
        func state() -> GitState? { tabs.branch.repository?.state }
        func said() -> String { state()?.spoken ?? "none" }
        func shows(_ head: GitState.Head, dirty: Bool) async -> Bool {
            await wait { state() == GitState(head: head, isDirty: dirty) }
        }

        report(await shows(.branch("main"), dirty: false), "the top bar has the branch of the file, without a dot (\(said()))")

        // What happens on disk, Kiri being in the background all the while.
        _ = write("branch.txt", "one\ntwo\n", in: repo)
        report(await shows(.branch("main"), dirty: true), "a file changed outside Kiri brings the dot (\(said()))")
        run(["commit", "-q", "-a", "-m", "More"], in: repo)
        report(await shows(.branch("main"), dirty: false), "a commit takes it away (\(said()))")
        run(["checkout", "-q", "-b", "feature/tea"], in: repo)
        report(await shows(.branch("feature/tea"), dirty: false), "another branch checked out shows (\(said()))")
        _ = write("noise.log", "x\n", in: repo)
        try? await Task.sleep(for: .seconds(2))
        report(state()?.isDirty == false, "an ignored file is no change (\(said()))")
        let new = write("new.txt", "new\n", in: repo)
        report(await shows(.branch("feature/tea"), dirty: true), "a new file is one (\(said()))")
        try? fm.removeItem(at: new)
        run(["checkout", "-q", "--detach"], in: repo)
        let detached = await wait { if case .detached? = state()?.head { state()?.isDirty == false } else { false } }
        report(detached && state()?.label.hasPrefix("Detached · ") == true, "without a branch it has the commit (\(state()?.label ?? "none"))")
        run(["checkout", "-q", "main"], in: repo)
        _ = await shows(.branch("main"), dirty: false)

        // Kiri's own save.
        let tv = tab.container.textView
        tv.insertText("zero\n", replacementRange: NSRange(location: 0, length: 0))
        tab.document.save(nil)
        report(await shows(.branch("main"), dirty: true), "a save in Kiri brings the dot (\(said()))")

        // Another tab.
        let other = await open(outside)
        report(await wait { tabs.branch.repository == nil }, "a file outside a repository has no branch")
        show(tab.document)
        report(await shows(.branch("main"), dirty: true), "back in the first tab, its branch shows again (\(said()))")
        if let other { await close(other) }

        await hostileRepository(hostile, marker: base.appendingPathComponent("ran"), run: { run($0, in: hostile) },
                                write: { write($0, $1, in: hostile) })

        // Room.
        let long = GitState(head: .branch("feature/a-name-that-is-longer-than-the-top-bar-has-room-for"), isDirty: true)
        func width(_ state: GitState, compact: Bool) -> CGFloat {
            NSHostingView(rootView: BranchLabel(state: state, compact: compact)).fittingSize.width
        }
        let full = width(long, compact: false), compact = width(long, compact: true)
        report(full < 260 && compact < 50, "a long name is shortened, and a narrow window has the symbol only (\(Int(full)) and \(Int(compact)) pt)")

        await close(tab)
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore,
               "the branch writes nothing to the saved preferences")
        window.orderFront(nil)
    }

    /// A folder from somebody else, whose `.git/config` names a command
    /// line as the filter of its files.
    private static func hostileRepository(_ folder: URL, marker: URL, run: ([String]) -> Bool, write: (String, String) -> URL) async {
        let fm = FileManager.default
        let file = write("a.txt", "one\n")
        _ = write(".gitattributes", "*.txt filter=evil\n")
        let made = run(["init", "-q"]) && run(["add", "."]) && run(["commit", "-q", "-m", "Start"])
            && run(["config", "filter.evil.clean", "touch '\(marker.path)'; cat"]) && run(["config", "filter.evil.required", "true"])
        guard made else { report(false, "the hostile repository is made"); return }
        // As long as before, and from another time: git has to read it.
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: file.path)
        let state = await GitRunner.state(of: folder)
        report(state == GitState(head: .branch("main"), isDirty: false) && !fm.fileExists(atPath: marker.path),
               "a filter in the repository's own configuration doesn't run (\(state?.spoken ?? "none"))")
        if let source = try? TextFile(data: Data("one\n".utf8)) { _ = await GitRunner.blame(file, source: source) }
        report(!fm.fileExists(atPath: marker.path), "nor does it for git blame")
        let message = await signedMessage(in: folder, marker: marker, run: run, write: write)
        report(message == "Signed" && !fm.fileExists(atPath: marker.path),
               "nor does a program that checks signatures, for the message of a commit (\(message ?? "none"))")

        // A partial clone without the committed text, whose server is a command.
        let objects = folder.appendingPathComponent(".git/objects")
        for name in (try? fm.contentsOfDirectory(atPath: objects.path)) ?? [] where name.count == 2 {
            try? fm.removeItem(at: objects.appendingPathComponent(name))
        }
        let lazy = [["core.repositoryformatversion", "1"], ["extensions.partialClone", "origin"], ["remote.origin.promisor", "true"],
                    ["remote.origin.url", "ext::touch \(marker.path)"], ["protocol.ext.allow", "always"]]
        for pair in lazy where !run(["config"] + pair) { report(false, "the hostile repository is a partial clone") }
        _ = await GitRunner.state(of: folder)
        _ = await GitRunner.committed(file)
        report(!fm.fileExists(atPath: marker.path), "nor does the command it names as its server")
    }

    /// What Kiri reads as the message of a signed commit, in a repository
    /// that names the program to check the signature with.
    private static func signedMessage(in folder: URL, marker: URL, run: ([String]) -> Bool, write: (String, String) -> URL) async -> String? {
        let program = write("check.sh", "#!/bin/sh\ntouch '\(marker.path)'\n")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        guard let git = GitRunner.executable(), run(["config", "log.showSignature", "true"]), run(["config", "gpg.program", program.path])
        else { return nil }
        func said(_ arguments: [String]) async -> String? {
            await GitRunner.offline(git, ["-C", folder.path] + arguments)
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard let tree = await said(["rev-parse", "HEAD^{tree}"]) else { return nil }
        let who = "Kiri <kiri@example.invalid> 1600000000 +0000"
        let commit = write("commit.txt", """
            tree \(tree)
            author \(who)
            committer \(who)
            gpgsig -----BEGIN PGP SIGNATURE-----
             \("")
             none
             -----END PGP SIGNATURE-----

            Signed

            """)
        guard let hash = await said(["hash-object", "-t", "commit", "-w", "--no-filters", commit.path]) else { return nil }
        return await GitRunner.message(hash, in: folder)
    }
}

#endif
