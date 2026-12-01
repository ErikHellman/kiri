import Foundation

/// A commit, as `git blame --porcelain` tells of it: who wrote the lines
/// it gave a file, and when.
public struct BlameCommit: Equatable, Sendable {
    /// The full hash; all zeros for lines that aren't committed.
    public let hash: String
    public let author: String
    /// Without the angle brackets.
    public let email: String
    /// When the author made it (`author-time`).
    public let date: Date?
    /// The author's offset from UTC then, such as "+0100".
    public let timeZone: String
    /// The first line of its message.
    public let summary: String

    public init(hash: String, author: String, email: String, date: Date?, timeZone: String, summary: String) {
        self.hash = hash
        self.author = author
        self.email = email
        self.date = date
        self.timeZone = timeZone
        self.summary = summary
    }

    /// Lines changed since the last commit: in the editor, not in git yet.
    public static let uncommitted = BlameCommit(hash: String(repeating: "0", count: 40), author: "", email: "",
                                                date: nil, timeZone: "", summary: "")

    public var isUncommitted: Bool { hash.allSatisfy { $0 == "0" } }

    /// The hash as `git log --oneline` shortens it.
    public var shortHash: String { String(hash.prefix(7)) }

    /// What the blame column shows: "Ada Lovelace <ada@example.com>".
    public var label: String {
        if isUncommitted { return BlameCommit.uncommittedLabel }
        if email.isEmpty { return author }
        return author.isEmpty ? "<\(email)>" : "\(author) <\(email)>"
    }

    public static let uncommittedLabel = "Not committed yet"

    /// The author's own clock at the time, as a time zone ("+0100", "-0530").
    public var authorTimeZone: TimeZone? {
        let digits = timeZone.dropFirst()
        guard timeZone.count == 5, let sign = timeZone.first, sign == "+" || sign == "-",
              let hhmm = Int(digits) else { return nil }
        let seconds = (hhmm / 100 * 3600 + hhmm % 100 * 60) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }
}

/// Who last changed each line of a file: `git blame`, read from its
/// porcelain output, and kept lined up with the text while it is edited
/// (`edited`) until git is asked again.
///
/// Lines are git's: a text that ends in a newline has no line after it,
/// where `LineIndex` counts an empty one (`lineCount(of:)`).
public struct GitBlame: Equatable, Sendable {
    /// Every commit the file's lines came from, `BlameCommit.uncommitted`
    /// first.
    public private(set) var commits: [BlameCommit] = [.uncommitted]
    /// For each line, its commit's index in `commits`.
    public private(set) var lines: [Int] = []

    public init() {}

    /// A file git has no commit of: every line is new.
    public init(uncommittedLines count: Int) {
        lines = Array(repeating: 0, count: max(count, 0))
    }

    public var lineCount: Int { lines.count }

    /// The commit that last changed `line` (0-based), nil past the end.
    public func commit(forLine line: Int) -> BlameCommit? {
        guard line >= 0, line < lines.count else { return nil }
        return commits[lines[line]]
    }

    /// How many lines git counts in a text with this index: one fewer than
    /// `LineIndex` when the text ends in a newline, none in an empty one.
    public static func lineCount(of index: LineIndex, endsWithNewline: Bool) -> Int {
        if index.length == 0 { return 0 }
        return index.lineCount - (endsWithNewline ? 1 : 0)
    }

    /// Reads `git blame --porcelain` (or `--line-porcelain`). Nil when it
    /// isn't that, or leaves a line out.
    public init?(porcelain: String) {
        var byHash: [String: Int] = [BlameCommit.uncommitted.hash: 0]
        var assigned: [Int: Int] = [:]
        var pending: (hash: String, final: Int, fields: [String: String])?

        func finish() {
            guard let entry = pending else { return }
            pending = nil
            let index: Int
            if let known = byHash[entry.hash] {
                index = known
            } else {
                let f = entry.fields
                let mail = f["author-mail"] ?? ""
                let email = mail.hasPrefix("<") && mail.hasSuffix(">") ? String(mail.dropFirst().dropLast()) : mail
                let date = f["author-time"].flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
                commits.append(BlameCommit(hash: entry.hash, author: f["author"] ?? "", email: email, date: date,
                                           timeZone: f["author-tz"] ?? "", summary: f["summary"] ?? ""))
                index = commits.count - 1
                byHash[entry.hash] = index
            }
            assigned[entry.final] = index
        }

        // By scalars: a file's line that ends in "\r" ("\r\n" is one
        // Character) must not run into the next header.
        for scalars in porcelain.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            if scalars.first == "\t" {
                // The line's text ends its group.
                finish()
                continue
            }
            let raw = String(String.UnicodeScalarView(scalars))
            if pending == nil {
                if raw.isEmpty { continue }
                // "<hash> <line in the commit> <line now> [<lines in the group>]"
                let parts = raw.split(separator: " ")
                guard parts.count >= 3, parts[0].count >= 4, parts[0].allSatisfy(\.isHexDigit),
                      let final = Int(parts[2]), final >= 1 else { return nil }
                // Uncommitted lines are all zeros, however long git writes the hash.
                let hash = parts[0].allSatisfy { $0 == "0" } ? BlameCommit.uncommitted.hash : String(parts[0])
                pending = (hash, final, [:])
                continue
            }
            // "author Ada Lovelace", "boundary", "filename a.txt"…
            let field = raw.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            pending?.fields[String(field[0])] = field.count > 1 ? String(field[1]) : ""
        }
        guard pending == nil else { return nil }
        let count = assigned.keys.max() ?? 0
        guard assigned.count == count else { return nil }
        lines = (0..<count).map { assigned[$0 + 1] ?? 0 }
    }

    /// The text changed: lines `first...oldLast` (0-based, as they were)
    /// became `first...newLast`, which git hasn't seen, and the text now has
    /// `lineCount` of git's lines. The lines around keep their commits.
    public mutating func edited(first: Int, oldLast: Int, newLast: Int, lineCount: Int) {
        let start = min(max(first, 0), lines.count)
        let end = min(max(oldLast + 1, start), lines.count)
        let inserted = max(newLast - first + 1, 0)
        lines.replaceSubrange(start..<end, with: repeatElement(0, count: inserted))
        // (An edit on the empty line after a final newline, which git
        // doesn't count, or one that took that newline away.)
        if lines.count > lineCount {
            lines.removeLast(lines.count - lineCount)
        } else if lines.count < lineCount {
            lines.append(contentsOf: repeatElement(0, count: lineCount - lines.count))
        }
    }
}

/// Where a file's git repository is, found by its `.git`: a folder, or in
/// a worktree or a submodule a file naming the real one.
public enum GitRepository {
    /// The folder holding the `.git` nearest above `file`, nil when no
    /// folder above it has one.
    public static func root(containing file: URL, fileManager: FileManager = .default) -> URL? {
        var folder = (file.standardizedFileURL.path as NSString).deletingLastPathComponent
        while true {
            if fileManager.fileExists(atPath: (folder as NSString).appendingPathComponent(".git")) {
                return URL(fileURLWithPath: folder, isDirectory: true)
            }
            let parent = (folder as NSString).deletingLastPathComponent
            if parent == folder || parent.isEmpty { return nil }
            folder = parent
        }
    }
}
