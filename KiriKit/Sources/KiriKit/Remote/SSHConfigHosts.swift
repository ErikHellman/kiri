import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The hosts that an ssh configuration names, to pick one from. Only the
/// names are read (`Host` lines, also in files that `Include` brings in):
/// what they mean is ssh's to say.
public enum SSHConfigHosts {
    /// The most files that are read, and the most of each.
    static let fileLimit = 64
    static let sizeLimit = 1 << 20

    /// The names in the configuration at `file`, in their order, each once.
    /// Patterns (`*.example.com`) are not names.
    public static func names(in file: URL) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        var files = 0
        func read(_ url: URL, depth: Int) {
            guard depth <= 16, files < fileLimit else { return }
            files += 1
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: sizeLimit) else { return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                var words = words(in: line)
                guard let keyword = words.first?.lowercased() else { continue }
                words.removeFirst()
                switch keyword {
                case "host":
                    for name in words where !name.contains(where: { "*?!".contains($0) }) && RemoteLocation.isHost(name) {
                        if seen.insert(name).inserted { names.append(name) }
                    }
                case "include":
                    // From the folder of the configuration, as ssh takes it.
                    for pattern in words {
                        for path in expand(pattern, in: file.deletingLastPathComponent()) {
                            read(URL(fileURLWithPath: path), depth: depth + 1)
                        }
                    }
                default: break
                }
            }
        }
        read(file, depth: 0)
        return names
    }

    /// The words of a line: `Host a "b c"`, `Host=a`. A `#` begins a comment.
    static func words(in line: Substring) -> [String] {
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        for c in line {
            if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                inWord = true
            } else if c == "#", !inWord {
                break
            } else if c.isWhitespace || c == "=" && words.isEmpty {
                if inWord { words.append(word) }
                word = ""
                inWord = false
            } else if c == "=", words.count == 1, !inWord {
                continue // `Host = a`
            } else {
                word.append(c)
                inWord = true
            }
        }
        if inWord { words.append(word) }
        return words
    }

    /// The files a pattern of an `Include` line stands for, in name order.
    private static func expand(_ pattern: String, in folder: URL) -> [String] {
        let path = pattern.hasPrefix("~/") ? NSHomeDirectory() + pattern.dropFirst()
            : pattern.hasPrefix("/") ? pattern : folder.path + "/" + pattern
        var found = glob_t()
        defer { globfree(&found) }
        guard glob(path, 0, nil, &found) == 0 else { return [] }
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
    }
}
