import Foundation
import KiriKit
import os

/// Runs git for the blame column (`EditorBlame`), off the main thread: the
/// git a person has (Homebrew's, or Apple's when the developer tools are
/// installed), never one that would ask to install them.
nonisolated enum GitRunner {
    /// The git to run, nil when there is none.
    static func executable() -> URL? { found }

    private static let found: URL? = {
        let fm = FileManager.default
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        // /usr/bin/git is a stand-in that asks to install the developer
        // tools when they aren't there: only when `xcode-select` finds them.
        guard fm.isExecutableFile(atPath: "/usr/bin/git"), run(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"]) != nil
        else { return nil }
        return URL(fileURLWithPath: "/usr/bin/git")
    }()

    enum Outcome: Sendable {
        case blame(GitBlame)
        /// The repository has no commit of the file: every line is new.
        case notCommitted
        /// No git, or git said no.
        case failed
    }

    /// Who last changed each line of `file`, as `source` has it: the
    /// bytes Save would write, so lines changed in the editor show as not
    /// committed. Run in a task: cancelling it stops git.
    @concurrent static func blame(_ file: URL, source: TextFile) async -> Outcome {
        guard let git = executable(), let contents = try? source.data() else { return .failed }
        let folder = file.deletingLastPathComponent()
        let name = file.lastPathComponent
        // (A file of git's own for the text, which git reads at its pace:
        // writing to its input while reading its output can deadlock.)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-blame-\(UUID().uuidString)")
        do { try contents.write(to: copy) } catch { return .failed }
        defer { try? FileManager.default.removeItem(at: copy) }
        // The text as it is, not as a filter of the repository's would
        // show it (`--no-textconv`), and no program started for it: no
        // file monitor, no filters (`filterOverrides`), no server (`offline`).
        guard let filters = await filterOverrides(git, in: folder) else { return .failed }
        let args = ["-C", folder.path, "-c", "core.fsmonitor=false"] + filters + ["blame", "--porcelain", "--no-textconv",
                    "--contents", copy.path, "--", name]
        if let output = await offline(git, args) {
            // (Only the headers are read, and a file's lines in another
            // encoding than UTF-8 mustn't stop them.)
            guard let blame = GitBlame(porcelain: String(decoding: output, as: UTF8.self)) else { return .failed }
            return .blame(blame)
        }
        guard !Task.isCancelled else { return .failed }
        // Not known to git yet, or a repository with no commits.
        let tracked = await offline(git, ["-C", folder.path, "ls-files", "--error-unmatch", "--", name]) != nil
        let committed = await offline(git, ["-C", folder.path, "rev-parse", "--verify", "--quiet", "HEAD"]) != nil
        guard !Task.isCancelled else { return .failed }
        return tracked && committed ? .failed : .notCommitted
    }

    /// The whole message of commit `hash`, for the blame card.
    @concurrent static func message(_ hash: String, in folder: URL) async -> String? {
        guard let git = executable() else { return nil }
        // (Only the message: without `--no-show-signature` the configuration
        // can have git start a program that checks the commit's signature.)
        let args = ["-C", folder.path, "show", "-s", "--no-show-signature", "--format=%B", hash]
        guard let output = await offline(git, args) else { return nil }
        return String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `run`, stopped when the task is cancelled.
    static func cancellable(_ executable: URL, _ arguments: [String]) async -> Data? {
        let box = ProcessBox()
        return await withTaskCancellationHandler {
            run(executable, arguments, box: box)
        } onCancel: {
            box.cancel()
        }
    }

    /// Runs it to the end and returns what it wrote, nil when it failed
    /// (or took longer than `timeout`).
    private static func run(_ executable: URL, _ arguments: [String], box: ProcessBox = ProcessBox()) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        // Nothing for git to lock, ask or page.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_PAGER"] = "cat"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard box.start(process) else { return nil }
        let timer = DispatchWorkItem { box.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // Read while it runs: a full pipe would stop it.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0, !box.isCancelled else { return nil }
        return data
    }

    /// git blame on a long history takes a while; past this it is given up.
    static let timeout = 20.0
}

/// A process that can be stopped from another thread, before or after it
/// starts.
private nonisolated final class ProcessBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Starts it, unless it was cancelled already.
    func start(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        do { try process.run() } catch { return false }
        self.process = process
        return true
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
}
