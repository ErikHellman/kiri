import Foundation
import Testing
@testable import KiriKit

@Suite struct GitStateTests {
    private static let hash = "1aa0c3720788f878545af97fa817be4a183a1868"

    private func output(_ head: String, _ rest: String = "", oid: String = hash) -> String {
        "# branch.oid \(oid)\n# branch.head \(head)\n\(rest)"
    }

    @Test func readsTheBranch() {
        #expect(GitState(porcelain: output("main")) == GitState(head: .branch("main"), isDirty: false))
        #expect(GitState(porcelain: output("main", "# branch.upstream origin/main\n# branch.ab +1 -0\n"))?.isDirty == false)
        // No commit yet.
        #expect(GitState(porcelain: output("main", oid: "(initial)")) == GitState(head: .branch("main"), isDirty: false))
        #expect(GitState(porcelain: output("(detached)")) == GitState(head: .detached(Self.hash), isDirty: false))
    }

    @Test(arguments: [
        "1 .M N... 100644 100644 100644 45b983b 45b983b a.txt\n",
        "1 A. N... 000000 100644 100644 0000000 45b983b a.txt\n",
        "u UU N... 100644 100644 100644 100644 1 2 3 a.txt\n",
        "? new.txt\n",
    ])
    func anyFileMakesItDirty(_ line: String) {
        #expect(GitState(porcelain: output("main", "# branch.ab +0 -0\n" + line))?.isDirty == true)
    }

    @Test func refusesOtherOutput() {
        #expect(GitState(porcelain: "") == nil)
        #expect(GitState(porcelain: "fatal: not a git repository") == nil)
        #expect(GitState(porcelain: "## main\n M a.txt\n") == nil)
    }

    @Test func labels() {
        #expect(GitState(head: .branch("main"), isDirty: true).label == "main")
        #expect(GitState(head: .detached(Self.hash), isDirty: false).label == "Detached · 1aa0c37")
        let long = GitState(head: .branch("feature/sidebar-colors-for-git-status-1234"), isDirty: false)
        #expect(long.label == "feature/sideba…t-status-1234")
        #expect(long.label.count == GitState.longestLabel)
        #expect(long.help.contains("feature/sidebar-colors-for-git-status-1234"))
        let fits = String(repeating: "a", count: GitState.longestLabel)
        #expect(GitState(head: .branch(fits), isDirty: false).label == fits)
    }

    @Test func words() {
        #expect(GitState(head: .branch("main"), isDirty: true).help == "Git branch: main\nUncommitted changes")
        #expect(GitState(head: .detached(Self.hash), isDirty: false).help
                == "No git branch: commit 1aa0c37 is checked out\nNo uncommitted changes")
        #expect(GitState(head: .branch("main"), isDirty: true).spoken == "main, uncommitted changes")
        #expect(GitState(head: .detached(Self.hash), isDirty: false).spoken == "detached at 1aa0c37")
    }

    @Test func findsTheGitFolder() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("kiri-state-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let main = base.appendingPathComponent("main"), tree = base.appendingPathComponent("tree")
        try fm.createDirectory(at: main.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        #expect(GitRepository.gitFolder(of: main).path == main.appendingPathComponent(".git").path)
        let entry = tree.appendingPathComponent(".git")
        try Data("gitdir: ../main/.git/worktrees/tree\n".utf8).write(to: entry)
        #expect(GitRepository.gitFolder(of: tree).path == main.appendingPathComponent(".git/worktrees/tree").standardizedFileURL.path)
        try Data("gitdir: /elsewhere/tree\n".utf8).write(to: entry)
        #expect(GitRepository.gitFolder(of: tree).path == "/elsewhere/tree")
    }

    @Test func whichFoldersMatter() {
        let skipped: Set = [".git", "node_modules"]
        #expect(GitRepository.affectsState([], skipping: skipped))
        #expect(GitRepository.affectsState(["Sources", "App"], skipping: skipped))
        #expect(!GitRepository.affectsState(["web", "node_modules", "x"], skipping: skipped))
        #expect(GitRepository.affectsState([".git"], skipping: skipped))
        #expect(GitRepository.affectsState([".git", "refs", "heads"], skipping: skipped))
        #expect(!GitRepository.affectsState([".git", "objects", "1a"], skipping: skipped))
        #expect(!GitRepository.affectsState(["module", ".git"], skipping: skipped))
    }
}
