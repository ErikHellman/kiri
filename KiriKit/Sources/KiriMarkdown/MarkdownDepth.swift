import cmark_gfm
import cmark_gfm_extensions
import Foundation
import Markdown

/// How many blocks and marks of a Markdown text are in one another: quotes
/// in quotes, lists in lists, emphasis in links.
///
/// swift-markdown and the walkers of its tree call themselves for each
/// level. A task has only 512 KB of stack on the Mac, which about 65 quotes
/// fill, and a full stack ends the app. cmark itself needs no stack for
/// them, so it says first how deep the text goes.
enum MarkdownDepth {
    /// Up to here, a text is read on the thread that asks.
    static let small = 24
    /// Up to here, on a thread with a stack of its own. Nobody writes a
    /// deeper text; the preview then shows it as it is in the file.
    static let limit = 500
    private static let stackSize = 64 << 20

    /// What `work` makes of the document of `text`; nil when it is too deep.
    static func read<T>(_ text: String, _ work: @escaping (Document) -> T) -> T? {
        let depth = depth(of: text)
        guard depth <= limit else { return nil }
        func run() -> T { work(Document(parsing: text, options: [.disableSmartOpts])) }
        return depth <= small ? run() : onLargeStack(run)
    }

    /// The levels of the tree of `text`, without the document itself.
    static func depth(of text: String) -> Int {
        cmark_gfm_core_extensions_ensure_registered()
        // (The options and the extensions of swift-markdown, so that it is the same tree.)
        let parser = cmark_parser_new(CMARK_OPT_TABLE_SPANS)
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist"] {
            cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
        }
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return 0 }
        defer { cmark_node_free(root) }
        var node = root, depth = 0, deepest = 0
        while true {
            if let child = cmark_node_first_child(node) {
                node = child
                depth += 1
                deepest = max(deepest, depth)
                continue
            }
            while cmark_node_next(node) == nil {
                guard depth > 0, let parent = cmark_node_parent(node) else { return deepest }
                node = parent
                depth -= 1
            }
            guard depth > 0, let next = cmark_node_next(node) else { return deepest }
            node = next
        }
    }

    /// Runs `work` on a thread with a large stack, and waits for it.
    private static func onLargeStack<T>(_ work: @escaping () -> T) -> T {
        // (Only the thread touches them until it is done.)
        nonisolated(unsafe) let work = work
        nonisolated(unsafe) var result: T?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = work()
            done.signal()
        }
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        return result!
    }
}
