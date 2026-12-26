import Testing
@testable import KiriKit

@Suite struct FolderChangeSetTests {
    private let root = "/private/var/tidepool"
    private let hidden: Set = [".git", "node_modules"]
    private let skipped: Set = [".git", "node_modules", "build"]

    private func changes(_ folders: [String]) -> FolderChangeSet {
        FolderChangeSet(folders: folders, under: [root, "/var/tidepool"], hidden: hidden, skipped: skipped)
    }

    @Test func aFolderIsFoundByItsNames() {
        let set = changes([root + "/", root + "/Sources/Tidepool/", root + "/Sources/Tidepool/"])
        #expect(set.contains(""))
        #expect(set.contains(FolderChangeSet.key(of: ["Sources", "Tidepool"])))
        #expect(set.contains(FolderChangeSet.key(of: "TIDEPOOL", in: FolderChangeSet.key(of: "Sources", in: ""))))
        #expect(!set.contains(FolderChangeSet.key(of: ["Sources"])))
        #expect(set.reachesIndex && set.affectsGit && !set.isEverything && !set.isEmpty)
    }

    @Test func thePathAsItWasOpenedCountsToo() {
        #expect(changes(["/var/tidepool/docs"]).contains("docs"))
        #expect(changes(["/Users/erik", "/"]).isEmpty)
    }

    @Test func whatTheSidebarHidesIsNotKept() {
        let packages = changes([root + "/node_modules/react"])
        #expect(packages.isEmpty)
        // A commit: git says something else, and nothing is to be read.
        let commit = changes([root + "/.git/refs/heads"])
        #expect(commit.affectsGit && !commit.reachesIndex && !commit.contains(".git/refs/heads"))
        // The sidebar shows a build folder, which the index skips.
        let build = changes([root + "/build/out"])
        #expect(build.contains("build/out") && !build.reachesIndex && build.affectsGit)
    }

    @Test func changesJoin() {
        var all = FolderChangeSet()
        #expect(all.isEmpty)
        all.formUnion(changes([root + "/.git/refs"]))
        all.formUnion(changes([root + "/a"]))
        all.formUnion(changes([root + "/b"]))
        #expect(all.contains("a") && all.contains("b") && !all.contains("c") && all.reachesIndex && all.affectsGit)
        all.formUnion(.everything)
        #expect(all.contains("c") && all.isEverything)
        all.formUnion(changes([root + "/a"]))
        #expect(all == .everything)
    }

    @Test func thousandsOfFoldersAreOneSet() {
        let folders = (0..<20_000).map { "\(root)/packages/p\($0 % 5000)/src" }
        let set = changes(folders)
        #expect(set.contains("packages/p0/src") && set.contains("packages/p4999/src") && !set.contains("packages/p5000/src"))
    }
}
