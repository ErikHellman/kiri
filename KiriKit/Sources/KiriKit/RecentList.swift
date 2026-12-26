import Foundation

/// The recent files and folders of this Mac, as Kiri keeps them while it
/// runs. macOS has the real list, but it answers a question for it only when
/// all that was noted before is written, and the app waits for that. So Kiri
/// puts what it opens at the top itself, as macOS does.
public enum RecentList {
    /// `list` with `url` at the top, once, and at most `limit` items. A
    /// folder is the same with and without the slash at its end.
    public static func noting(_ url: URL, in list: [URL], limit: Int) -> [URL] {
        let path = path(of: url)
        return Array(([url] + list.filter { self.path(of: $0) != path }).prefix(max(limit, 0)))
    }

    private static func path(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
