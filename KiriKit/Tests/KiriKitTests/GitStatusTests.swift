import Foundation
import Testing
@testable import KiriKit

@Suite struct GitStatusTests {
    /// As `git status --porcelain=v1 -z` writes it.
    private func status(_ entries: [String], prefix: String = "") -> GitStatus {
        GitStatus(porcelain: Data(entries.map { $0 + "\0" }.joined().utf8), prefix: prefix)
    }

    @Test func eachKindOfChange() {
        let s = status([" M changed", "M  staged", "MM both", " T link", "A  new", "AM new-and-edited", " A intent", "?? unknown",
                        "UU merge", "AA two", "DU theirs", "!! ignored"])
        func mark(_ path: String) -> GitStatus.Mark? { s.mark(of: path, isFolder: false) }
        for path in ["changed", "staged", "both", "link"] { #expect(mark(path) == .modified, "\(path)") }
        for path in ["new", "new-and-edited", "intent"] { #expect(mark(path) == .added, "\(path)") }
        #expect(mark("unknown") == .untracked)
        for path in ["merge", "two", "theirs"] { #expect(mark(path) == .conflicted, "\(path)") }
        #expect(mark("ignored") == nil && mark("same") == nil)
        #expect(status([]).isEmpty && !s.isEmpty)
    }

    @Test func aFolderShowsWhatIsInIt() {
        let s = status([" M a/b/changed", "?? a/b/new", "?? a/c/new", "A  a/c/d/added", " D gone/file", "UU x/y/z/merge", "?? x/new"])
        func mark(_ path: String) -> GitStatus.Mark? { s.mark(of: path, isFolder: true) }
        #expect(mark("a") == .modified && mark("a/b") == .modified)
        #expect(mark("a/c") == .added && mark("a/c/d") == .added)
        #expect(mark("x") == .conflicted && mark("x/y") == .conflicted && mark("x/y/z") == .conflicted)
        #expect(mark("gone") == .modified, "a deleted file has no row, so its folder says it")
        #expect(s.mark(of: "gone/file", isFolder: false) == nil)
        #expect(mark("other") == nil && mark("a/b/none") == nil)
        // The order in which git says them is no matter.
        #expect(status(["?? a/new", "UU a/merge", " M a/changed"]).mark(of: "a", isFolder: true) == .conflicted)
    }

    @Test func allInAnUntrackedFolderIsUntracked() {
        let s = status(["?? lib/new/", "?? top/"])
        #expect(s.mark(of: "lib", isFolder: true) == .untracked)
        #expect(s.mark(of: "lib/new", isFolder: true) == .untracked && s.mark(of: "lib/new/deep", isFolder: true) == .untracked)
        #expect(s.mark(of: "lib/new/deep/file", isFolder: false) == .untracked && s.mark(of: "top/file", isFolder: false) == .untracked)
        #expect(s.mark(of: "lib/newer", isFolder: false) == nil && s.mark(of: "lib/file", isFolder: false) == nil)
    }

    @Test func aFolderBelowTheRootOfTheRepository() {
        let s = status([" M app/src/main", "?? app/src/new/", " M app/src2/other", " M readme"], prefix: "app/src/")
        #expect(s.mark(of: "main", isFolder: false) == .modified && s.mark(of: "new/file", isFolder: false) == .untracked)
        #expect(s.mark(of: "readme", isFolder: false) == nil && s.mark(of: "app", isFolder: true) == nil)
        // The window's folder is untracked itself, or in one that is.
        for path in ["?? app/", "?? app/src/"] {
            let all = status([path], prefix: "app/src/")
            #expect(all.mark(of: "main", isFolder: false) == .untracked && all.mark(of: "deep", isFolder: true) == .untracked, "\(path)")
        }
    }

    @Test func aFileTakenOutOfTheIndexThatIsStillThere() {
        #expect(status(["D  a/kept", "?? a/kept"]).mark(of: "a/kept", isFolder: false) == .untracked)
    }

    @Test func aRenameIsTwoFields() {
        let s = status(["R  new name", "old name", " M next"])
        #expect(s.mark(of: "new name", isFolder: false) == .added && s.mark(of: "next", isFolder: false) == .modified)
        #expect(s.mark(of: "old name", isFolder: false) == nil)
    }

    @Test func aSubmoduleIsAFolder() {
        #expect(status([" M vendor/lib"]).mark(of: "vendor/lib", isFolder: true) == .modified)
    }

    @Test func namesOfAnyKind() {
        let s = status([" M with space", " M line\nbreak", " M sm\u{F6}rg\u{E5}s"])
        #expect(s.mark(of: "with space", isFolder: false) == .modified && s.mark(of: "line\nbreak", isFolder: false) == .modified)
        // The disk may have the accents as letters of their own.
        #expect(s.mark(of: "smo\u{308}rga\u{30A}s", isFolder: false) == .modified)
        #expect(status(["", "M", "?? ", "nonsense"]).isEmpty)
    }

    @Test func whatChangesTheAnswer() {
        let hidden: Set = [".git", "node_modules", ".build"]
        func affected(_ names: String...) -> Bool { GitStatus.isAffected(by: names, hidden: hidden) }
        #expect(affected() && affected("src", "deep") && affected(".git") && affected(".git", "refs", "heads") && affected(".git", "info"))
        #expect(affected("vendor", "lib", ".git"), "a commit in a submodule")
        #expect(!affected(".git", "objects", "4f") && !affected(".git", "logs") && !affected("site", "node_modules", "x") && !affected(".build"))
    }

    /// 5,000 changed files in one folder, and 20,000 in 2,000 folders.
    @Test func manyFilesAreFast() {
        let clock = ContinuousClock()
        let flat = Data((0..<5000).map { " M big/file-\($0).swift\0" }.joined().utf8)
        let deep = Data((0..<20_000).map { " M a/b/c/folder-\($0 % 2000)/d/file-\($0).swift\0" }.joined().utf8)
        var s = GitStatus(porcelain: Data())
        let read = clock.measure { s = GitStatus(porcelain: flat) }
        #expect(read < timeLimit(.milliseconds(200)), "\(read)")
        let asked = clock.measure {
            for i in 0..<5000 { #expect(s.mark(of: "big/file-\(i).swift", isFolder: false) == .modified) }
        }
        #expect(asked < timeLimit(.milliseconds(400)), "\(asked)")
        let readDeep = clock.measure { s = GitStatus(porcelain: deep) }
        #expect(readDeep < timeLimit(.seconds(1)), "\(readDeep)")
        #expect(s.mark(of: "a/b/c/folder-1999/d", isFolder: true) == .modified)
    }

    @Test func eachMarkHasALetterAndWordsOfItsOwn() {
        #expect(Set(GitStatus.Mark.allCases.map(\.letter)).count == GitStatus.Mark.allCases.count)
        for isFolder in [false, true] {
            #expect(Set(GitStatus.Mark.allCases.map { $0.words(isFolder: isFolder) }).count == GitStatus.Mark.allCases.count)
        }
    }

    /// Names are small text: 4.5:1 on what a row of the sidebar can be on,
    /// and 7:1 with high contrast.
    @Test(arguments: Honey.Theme.all) func namesCanBeRead(_ theme: Honey.Theme) {
        for m in HoneyContrastTests.modes {
            for mark in GitStatus.Mark.allCases {
                for bg in [Honey.surface2, Honey.canvas, Honey.surface, Honey.accentSoft] {
                    let r = Honey.contrast(mark.ink(in: theme).value(dark: m.dark, highContrast: m.hc),
                                           theme[bg].value(dark: m.dark, highContrast: m.hc))
                    #expect(r >= (m.hc ? 7 : 4.5), "\(theme.id) \(mark) on \(bg.name) in \(m): \(r)")
                }
            }
        }
    }
}
