import KiriKit
import SwiftUI

/// One line of the sidebar's list. Each is exactly one view, so that the
/// list makes only the views near those that show, however many files an
/// open folder has.
enum SidebarLine: Identifiable {
    /// A file or a folder.
    case row(FolderSession.Row)
    /// The field of New File…, at the top of its folder.
    case newFile(depth: Int)
    /// Under an open folder of a host that has no rows yet: that it is being
    /// read, or why it can't be (`FileNode.remoteState`).
    case state(String, of: URL, depth: Int)

    /// What the list tells its lines apart by, and what it scrolls to: also
    /// to a line that has not been made yet.
    nonisolated enum ID: Hashable {
        case row(URL)
        case newFile
        case state(URL)
    }

    nonisolated var id: ID {
        switch self {
        case .row(let row): .row(row.node.url)
        case .newFile: .newFile
        case .state(_, let url, _): .state(url)
        }
    }
}

/// The tree as the sidebar shows it, in one flat list from top to bottom:
/// the root's children and the contents of every open folder.
/// `FolderSession.rows` keeps it until the tree changes.
final class SidebarRows {
    /// The files and folders: what the keyboard and find go through.
    let all: [FolderSession.Row]
    /// What the list draws: the same, and the state of folders on a host.
    private let lines: [SidebarLine]
    /// Where each file and folder is in `all`.
    private lazy var places = Dictionary(all.enumerated().map { ($1.node.url, $0) }, uniquingKeysWith: { first, _ in first })

    init(root: FileNode, expanded: Set<URL>) {
        var all: [FolderSession.Row] = [], lines: [SidebarLine] = []
        func walk(_ folder: FileNode, parent: URL?, depth: Int) {
            for node in folder.children {
                let row = FolderSession.Row(node: node, depth: depth, parent: parent)
                all.append(row)
                lines.append(.row(row))
                guard node.isDirectory, expanded.contains(node.url) else { continue }
                if let words = node.remoteState { lines.append(.state(words, of: node.url, depth: depth)) }
                walk(node, parent: node.url, depth: depth + 1)
            }
        }
        walk(root, parent: nil, depth: 0)
        self.all = all
        self.lines = lines
    }

    /// Where the file or folder at `url` is in `all`, if it shows.
    func index(of url: URL?) -> Int? { url.flatMap { places[$0] } }

    func row(at url: URL?) -> FolderSession.Row? { index(of: url).map { all[$0] } }

    /// What the list draws, with the field of New File… in `folder`, if it is given.
    func lines(namingIn folder: URL?) -> [SidebarLine] {
        guard let folder, let row = row(at: folder), let i = lines.firstIndex(where: { $0.id == .row(folder) }) else { return lines }
        var lines = lines
        lines.insert(.newFile(depth: row.depth + 1), at: i + 1)
        return lines
    }
}
