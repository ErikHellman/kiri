import Foundation
import KiriKit

extension URL {
    /// The place on a host this is the URL of (`RemoteLocation.url`), or nil.
    nonisolated var remote: RemoteLocation? { scheme == RemoteLocation.scheme ? RemoteLocation(url: self) : nil }
}

/// The files and folders on hosts that were open lately. The system keeps
/// only files of this Mac in its list of recent documents, so these are kept
/// in the preferences and put among them (`merged`). The hosts the Open
/// Remote panel offers come from here too.
enum RemoteRecents {
    static let key = "KiriRemoteRecents"
    private static let limit = 20

    struct Entry: Codable, Equatable {
        /// The location's URL. A folder's ends in a slash.
        var url: URL
        /// The newest recent file of this Mac when this was opened: in the
        /// list, this comes right before it.
        var before: String?
    }

    /// Newest first.
    private(set) static var entries: [Entry] = {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { return [] }
        #endif
        return UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }()

    static func note(_ url: URL, before: URL?) {
        entries.removeAll { $0.url.remote == url.remote }
        entries.insert(Entry(url: url, before: before?.path), at: 0)
        entries = Array(entries.prefix(limit))
        save()
    }

    /// A file has another name.
    static func moved(_ old: RemoteLocation, to new: RemoteLocation) {
        guard let index = entries.firstIndex(where: { $0.url.remote == old }) else { return }
        entries[index].url = new.url
        save()
        RecentDocuments.shared.refresh()
    }

    static func clear() {
        entries = []
        save()
    }

    private static func save() {
        #if DEBUG || KIRI_SELFTEST
        if SelfTest.isTestLaunch { return }
        #endif
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    /// The hosts, the one used last first.
    static var hosts: [String] {
        var seen: Set<String> = []
        return entries.compactMap { $0.url.remote?.host }.filter { seen.insert($0).inserted }
    }

    /// `local` with the remote ones in their places.
    static func merged(with local: [URL]) -> [URL] {
        guard !entries.isEmpty else { return local }
        var all = local
        for entry in entries {
            // (A file that has left the list was older than all in it.)
            let place = entry.before.flatMap { path in all.firstIndex { $0.isFileURL && $0.path == path } } ?? all.count
            all.insert(entry.url, at: place)
        }
        return all
    }
}
