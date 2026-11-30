import Foundation
import Testing
@testable import KiriKit

@Suite struct GitBlameTests {
    /// What `git blame --porcelain --contents` gave for a file of five
    /// lines: two commits, a line changed in the editor and one added.
    /// The second commit's lines after its first have no headers.
    static let porcelain = """
    23e2c0006f7feef9c5a41837dc32ea24a86515a4 1 1 1
    author Ada Lovelace
    author-mail <ada@example.com>
    author-time 1796039379
    author-tz +0100
    committer Ada
    committer-mail <ada@example.com>
    committer-time 1796039379
    committer-tz +0100
    summary First commit
    boundary
    filename a.txt
    \tone
    8568f66104e8564cbd0ed7573753b47fc8c1a7f4 2 2 1
    author Bob Builder
    author-mail <bob@example.com>
    author-time 1796039400
    author-tz -0530
    committer Ada
    committer-mail <ada@example.com>
    committer-time 1796039379
    committer-tz +0100
    summary Second: change two
    previous af30ca951a3397d12f618fc1d20e30d8c595c0cd a.txt
    filename a.txt
    \tTWO
    0000000000000000000000000000000000000000 3 3 1
    author External file (--contents)
    author-mail <external.file>
    author-time 1796039383
    author-tz +0100
    committer External file (--contents)
    committer-mail <external.file>
    committer-time 1796039383
    committer-tz +0100
    summary Version of a.txt from ../contents.txt
    previous 8568f66104e8564cbd0ed7573753b47fc8c1a7f4 a.txt
    filename a.txt
    \tthree!
    8568f66104e8564cbd0ed7573753b47fc8c1a7f4 4 4 1
    \tfour
    0000000000000000000000000000000000000000 5 5 1
    \tfive

    """

    @Test func readsEveryLinesCommit() throws {
        let blame = try #require(GitBlame(porcelain: Self.porcelain))
        #expect(blame.lineCount == 5)
        let first = try #require(blame.commit(forLine: 0))
        #expect(first.author == "Ada Lovelace")
        #expect(first.email == "ada@example.com")
        #expect(first.summary == "First commit")
        #expect(first.date == Date(timeIntervalSince1970: 1_796_039_379))
        #expect(first.shortHash == "23e2c00")
        #expect(first.label == "Ada Lovelace <ada@example.com>")
        // A commit's later lines have only their first line.
        #expect(blame.commit(forLine: 1) == blame.commit(forLine: 3))
        #expect(blame.commit(forLine: 3)?.author == "Bob Builder")
        #expect(blame.commit(forLine: 3)?.authorTimeZone?.secondsFromGMT() == -(5 * 3600 + 30 * 60))
        #expect(blame.commits.count == 3)
        #expect(blame.commit(forLine: 5) == nil)
    }

    @Test func linesNotCommittedYetAreTheirOwn() throws {
        let blame = try #require(GitBlame(porcelain: Self.porcelain))
        for line in [2, 4] {
            let commit = try #require(blame.commit(forLine: line))
            #expect(commit.isUncommitted)
            // Not "External file (--contents)".
            #expect(commit.label == BlameCommit.uncommittedLabel)
            #expect(commit.author.isEmpty)
        }
        #expect(blame.commit(forLine: 0)?.isUncommitted == false)
    }

    @Test func linesArePlacedByTheirNumberNow() throws {
        // Groups come in the order git finds them, not the file's.
        let porcelain = """
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 7 2 1
        author B
        author-mail <b@example.com>
        summary b
        \ttwo
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 1 1
        author A
        author-mail <a@example.com>
        summary a
        \tone
        """
        let blame = try #require(GitBlame(porcelain: porcelain))
        #expect(blame.commit(forLine: 0)?.author == "A")
        #expect(blame.commit(forLine: 1)?.author == "B")
        // No date or zone: still a commit.
        #expect(blame.commit(forLine: 0)?.date == nil)
        #expect(blame.commit(forLine: 0)?.authorTimeZone == nil)
    }

    @Test func aFileWithWindowsLineEndingsIsReadAsWell() throws {
        // Each line's text keeps its "\r".
        let porcelain = Self.porcelain.replacingOccurrences(of: "\tone\n", with: "\tone\r\n")
            .replacingOccurrences(of: "\tTWO\n", with: "\tTWO\r\n").replacingOccurrences(of: "\tfour\n", with: "\tfour\r\n")
        #expect(porcelain.contains("\r\n"))
        let blame = try #require(GitBlame(porcelain: porcelain))
        #expect(blame.lineCount == 5)
        #expect(blame.commit(forLine: 1)?.author == "Bob Builder")
        #expect(blame.commit(forLine: 3)?.author == "Bob Builder")
    }

    @Test func somethingElseIsNotABlame() {
        #expect(GitBlame(porcelain: "fatal: no such path 'a.txt' in HEAD\n") == nil)
        // A line left out.
        let gap = """
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 1 1
        author A
        \tone
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 3 3 1
        \tthree
        """
        #expect(GitBlame(porcelain: gap) == nil)
        // Cut off before a line's text.
        #expect(GitBlame(porcelain: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 1 1\nauthor A\n") == nil)
        // An empty file has no lines.
        #expect(GitBlame(porcelain: "")?.lineCount == 0)
    }

    @Test func aFileWithNoCommitIsAllNew() {
        let blame = GitBlame(uncommittedLines: 3)
        #expect(blame.lineCount == 3)
        #expect(blame.commit(forLine: 2)?.isUncommitted == true)
        #expect(GitBlame(uncommittedLines: -1).lineCount == 0)
    }

    @Test func labelsWithoutANameOrAnEmail() {
        let noMail = BlameCommit(hash: "abc1234", author: "Ada", email: "", date: nil, timeZone: "", summary: "")
        #expect(noMail.label == "Ada")
        let noName = BlameCommit(hash: "abc1234", author: "", email: "ada@example.com", date: nil, timeZone: "", summary: "")
        #expect(noName.label == "<ada@example.com>")
    }

    @Test func gitCountsNoLineAfterAFinalNewline() {
        #expect(GitBlame.lineCount(of: LineIndex("a\nb\n"), endsWithNewline: true) == 2)
        #expect(GitBlame.lineCount(of: LineIndex("a\nb"), endsWithNewline: false) == 2)
        #expect(GitBlame.lineCount(of: LineIndex(""), endsWithNewline: false) == 0)
        #expect(GitBlame.lineCount(of: LineIndex("\n"), endsWithNewline: true) == 1)
    }

    @Test func anEditedLineIsNotCommitted() throws {
        var blame = try #require(GitBlame(porcelain: Self.porcelain))
        let ada = blame.commit(forLine: 0)
        let bob = blame.commit(forLine: 1)
        // Typing on line 2 (0-based 1).
        blame.edited(first: 1, oldLast: 1, newLast: 1, lineCount: 5)
        #expect(blame.lineCount == 5)
        #expect(blame.commit(forLine: 0) == ada)
        #expect(blame.commit(forLine: 1)?.isUncommitted == true)
        #expect(blame.commit(forLine: 3) == bob)
    }

    @Test func linesAddedAndTakenAwayMoveTheOnesAfter() throws {
        var blame = try #require(GitBlame(porcelain: Self.porcelain))
        let bob = blame.commit(forLine: 3)
        // Return pressed in line 1: lines 0...1 now, the rest one down.
        blame.edited(first: 0, oldLast: 0, newLast: 1, lineCount: 6)
        #expect(blame.lineCount == 6)
        #expect(blame.commit(forLine: 4) == bob)
        #expect(blame.commit(forLine: 0)?.isUncommitted == true)
        #expect(blame.commit(forLine: 1)?.isUncommitted == true)
        // Lines 1...3 joined into one.
        blame.edited(first: 1, oldLast: 3, newLast: 1, lineCount: 4)
        #expect(blame.lineCount == 4)
        #expect(blame.commit(forLine: 2) == bob)
    }

    @Test func anEditPastGitsLastLineKeepsTheCount() throws {
        var blame = try #require(GitBlame(porcelain: Self.porcelain))
        // Typing on the empty line after a final newline (line 5, which
        // git doesn't have yet): git counts six lines now.
        blame.edited(first: 5, oldLast: 5, newLast: 5, lineCount: 6)
        #expect(blame.lineCount == 6)
        #expect(blame.commit(forLine: 5)?.isUncommitted == true)
        // Everything taken away.
        blame.edited(first: 0, oldLast: 5, newLast: 0, lineCount: 0)
        #expect(blame.lineCount == 0)
    }

    @Test func theRepositoryIsTheNearestFolderWithAGitEntry() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("kiri-blame-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let deep = base.appendingPathComponent("repo/sub/deeper")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("repo/.git"), withIntermediateDirectories: true)
        let file = deep.appendingPathComponent("file.txt")
        #expect(GitRepository.root(containing: file)?.standardizedFileURL.path
                == base.appendingPathComponent("repo").standardizedFileURL.path)
        // A worktree's or a submodule's `.git` is a file.
        let worktree = base.appendingPathComponent("repo/sub")
        try Data("gitdir: ../.git/worktrees/sub\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        #expect(GitRepository.root(containing: file)?.standardizedFileURL.path == worktree.standardizedFileURL.path)
        // None above.
        let outside = base.appendingPathComponent("elsewhere/file.txt")
        if GitRepository.root(containing: base) == nil {
            #expect(GitRepository.root(containing: outside) == nil)
        }
    }
}
