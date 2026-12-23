#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriSidebarGitTest YES` (and part of `-KiriBehaviorTest`): the git marks
/// of the folder sidebar, in a repository of the test's own in the temporary
/// folder. Changed, added, untracked and conflicting files and the folders
/// they are in are marked; the marks follow a save, `git add` and a commit
/// without a word from the person; VoiceOver hears them; a program that the
/// repository names never runs; View ▸ Git Changes turns them off; a folder
/// outside a repository has none.
extension SelfTest {
    /// Runs git in `folder`, with nothing of the person's configuration.
    @discardableResult
    nonisolated static func runGit(_ arguments: [String], in folder: URL) -> Bool {
        guard let git = GitRunner.executable() else { return false }
        let process = Process()
        process.executableURL = git
        process.arguments = ["-C", folder.path, "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] { environment[key] = "Ada Lovelace" }
        for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] { environment[key] = "ada@example.com" }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    static func sidebarGitStage(_ original: NSWindow) async {
        guard GitRunner.executable() != nil else {
            print("SELFTEST SKIP the git marks of the sidebar: no git on this Mac")
            fflush(stdout)
            return
        }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-sidebar-git-test-\(getpid())").standardizedFileURL
        let repo = base.appendingPathComponent("repo"), plain = base.appendingPathComponent("plain"), ran = base.appendingPathComponent("ran")
        try? fm.removeItem(at: base)
        defer {
            try? fm.removeItem(at: base)
            original.orderFront(nil)
            FrontEditor.shared.selfTestMain(original)
        }
        func write(_ path: String, _ text: String, in folder: URL? = nil) {
            let url = (folder ?? repo).appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        func git(_ arguments: String...) -> Bool { runGit(arguments, in: repo) }

        // Two branches that change merge.txt, and one file of each kind.
        for path in ["same.txt", "changed.txt", "touched.txt", "merge.txt", "src/deep/inner.txt", "gone/file.txt", "gone/other.txt"] { write(path, "start\n") }
        write(".gitattributes", "*.txt filter=loud\n")
        write("a.txt", "outside\n", in: plain)
        var made = git("init", "-q") && git("add", ".") && git("commit", "-q", "-m", "Start") && git("checkout", "-q", "-b", "other")
        write("merge.txt", "theirs\n")
        made = made && git("commit", "-q", "-a", "-m", "Theirs") && git("checkout", "-q", "main")
        write("merge.txt", "ours\n")
        made = made && git("commit", "-q", "-a", "-m", "Ours")
        _ = git("merge", "-q", "other") // It stops with a conflict.
        write("changed.txt", "start\nmore\n")
        write("src/deep/inner.txt", "start\nmore\n")
        write("staged.txt", "new\n")
        write("new/one.txt", "new\n")
        try? fm.removeItem(at: repo.appendingPathComponent("gone/file.txt"))
        made = made && git("add", "staged.txt")
        // The repository names a program for git to run over a file that
        // may have changed, and this one may have.
        made = made && git("config", "filter.loud.clean", "touch '\(ran.path)'; cat")
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: repo.appendingPathComponent("touched.txt").path)
        guard made else { report(false, "the repository of the sidebar's git checks is made"); return }

        func wait(_ seconds: Double = 8, until done: () -> Bool) async -> Bool {
            let clock = ContinuousClock(), start = clock.now
            while clock.now - start < .seconds(seconds) {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return done()
        }
        func open(_ root: URL) async -> (window: NSWindow, session: FolderSession)? {
            let before = Set(DocumentWindow.all.map { ObjectIdentifier($0) })
            KiriCLI.open(KiriCLI.Request(entries: [.folder(root)]))
            var found: NSWindow?
            _ = await wait {
                found = DocumentWindow.all.first { !before.contains(ObjectIdentifier($0)) && FolderSessions.session(for: $0)?.root.url == root }
                return found != nil
            }
            guard let found, let session = FolderSessions.session(for: found) else { return nil }
            return (found, session)
        }
        guard let (window, session) = await open(repo), let marks = session.git else { report(false, "a folder window on the repository"); return }
        func mark(_ path: String) -> GitStatus.Mark? {
            var folder = session.root
            let names = path.split(separator: "/").map(String.init)
            for name in names.dropLast() {
                guard let next = folder.children.first(where: { $0.name == name }) else { return nil }
                folder = next
            }
            return folder.children.first { $0.name == names.last }.flatMap { marks.mark(of: $0) }
        }
        func said(_ paths: [String]) -> String { paths.map { "\($0) \(mark($0).map { "\($0)" } ?? "none")" }.joined(separator: ", ") }

        // (A window that is covered doesn't draw its sidebar, which is what starts git.)
        let answered = await wait { marks.status != nil }
        report(answered, "git answers once the sidebar shows")
        report(mark("changed.txt") == .modified && mark("staged.txt") == .added && mark("new/one.txt") == .untracked && mark("merge.txt") == .conflicted
               && mark("same.txt") == nil, "files are marked by what git says (\(said(["changed.txt", "staged.txt", "new/one.txt", "merge.txt", "same.txt"])))")
        report(mark("src") == .modified && mark("src/deep") == .modified && mark("new") == .untracked && mark("gone") == .modified && mark("gone/other.txt") == nil,
               "a folder shows what is in it, also a file that was deleted (\(said(["src", "src/deep", "new", "gone", "gone/other.txt"])))")
        report(mark("touched.txt") == nil && !fm.fileExists(atPath: ran.path),
               "git compares a file that was only touched, and runs no program that the repository names (\(said(["touched.txt"])))")

        // What VoiceOver hears.
        if window.occlusionState.contains(.visible) {
            await settle(400)
            await wakeAccessibility()
            let rows = accessibilityElements(of: window).filter { $0.role == NSAccessibility.Role.button.rawValue && $0.frame.maxY < window.frame.maxY - 60 }
            func value(_ name: String) -> String { rows.first { $0.name == name }?.value ?? "no row" }
            report(value("changed.txt") == "modified" && value("src, folder") == "collapsed, contains changes" && value("same.txt").isEmpty,
                   "VoiceOver hears the marks (“\(value("changed.txt"))”, “\(value("src, folder"))”, “\(value("same.txt"))”)")
        } else {
            print("SELFTEST SKIP what VoiceOver hears of a git mark (the window is covered or the screen locked: SwiftUI isn't updating it)")
        }

        // The marks follow the disk and git.
        write("same.txt", "start\nchanged\n")
        let changed = await wait { mark("same.txt") == .modified }
        report(changed, "a file changed outside Kiri gets its mark (\(said(["same.txt"])))")
        write("merge.txt", "both\n")
        let committed = git("add", ".") && git("-c", "filter.loud.clean=cat", "commit", "-q", "-m", "All")
        let clean = await wait { marks.status?.isEmpty == true }
        report(committed && clean, "after a commit no row has a mark (committed \(committed), \(said(["same.txt", "changed.txt", "src", "new", "merge.txt"])))")

        // Off and on with the marks in the gutter.
        write("changed.txt", "again\n")
        let again = await wait { mark("changed.txt") == .modified }
        setArgument(Prefs.gitChangesKey, plist: false)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        let off = marks.status == nil
        setArgument(Prefs.gitChangesKey, plist: nil)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        let on = await wait { mark("changed.txt") == .modified }
        report(again && off && on, "View ▸ Git Changes turns the marks of the sidebar off and on (\(again) \(off) \(on))")
        window.performClose(nil)
        _ = await wait { FolderSessions.session(for: window) == nil }

        guard let (outside, other) = await open(plain) else { report(false, "a folder window outside a repository"); return }
        await settle(1500)
        report(other.git != nil && other.git?.status == nil, "a folder outside a repository has no marks")
        outside.performClose(nil)
        _ = await wait { FolderSessions.session(for: outside) == nil }
    }
}
#endif
