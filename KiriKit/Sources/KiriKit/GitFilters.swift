import Foundation

/// The programs a repository's own configuration would have git run.
///
/// `git status` compares a changed file through its filter
/// (`filter.<name>.clean` or `.process`), a command line. Those in the
/// person's own configuration (Git LFS, say) are theirs. One in the
/// repository's `.git/config` came with the folder, which can be somebody
/// else's, and Kiri asks git without being told to: it must not run.
public enum GitFilters {
    /// The `-c` arguments that turn the filters of the repository's own
    /// configuration off, or back to what the person's says, given the output
    /// of `git config --list --show-scope -z`. Nil when that can't be
    /// done, and git is not to be asked for the status.
    public static func overrides(config: Data) -> [String]? {
        let fields = config.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var trusted: [String: String] = [:]
        var names: Set<String> = []
        // A scope, then "key\nvalue" (or the key alone, for a switch).
        var index = 0
        while index + 1 < fields.count {
            let scope = fields[index]
            let entry = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            index += 2
            let key = entry.first.map(String.init) ?? ""
            guard key.hasPrefix("filter."), let dot = key.lastIndex(of: "."), dot > key.index(key.startIndex, offsetBy: 6) else { continue }
            if ["system", "global", "command"].contains(scope) {
                trusted[key] = entry.count > 1 ? String(entry[1]) : "true"
            } else {
                names.insert(String(key[key.index(key.startIndex, offsetBy: 7)..<dot]))
            }
        }
        // (`-c` ends the key at the first "=".)
        guard !names.contains(where: { $0.contains("=") }) else { return nil }
        return names.sorted().flatMap { name in
            [("clean", ""), ("process", ""), ("required", "false")].flatMap { variable, off in
                let key = "filter.\(name).\(variable)"
                return ["-c", "\(key)=\(trusted[key] ?? off)"]
            }
        }
    }
}
