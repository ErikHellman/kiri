import Foundation
@testable import KiriKit
import Testing

/// The open folders of the sidebar, kept for the next time (`ExpandedFolderStore`).
struct ExpandedFoldersTests {
    @Test func openFoldersAreKeptForEachFolder() {
        var store = ExpandedFolderStore()
        let first = store.set(["src/deep", "src", "docs"], for: "a")
        let again = store.set(["docs", "src", "src/deep"], for: "a")
        #expect(first && !again)
        store.set(["other"], for: "b")
        #expect(store.paths(for: "a") == ["docs", "src", "src/deep"])
        #expect(store.paths(for: "b") == ["other"] && store.paths(for: "c").isEmpty)
        #expect(ExpandedFolderStore.decoded(store.encoded()) == store)
        // With nothing open there is nothing to keep.
        let closed = store.set([], for: "a")
        #expect(closed && store.count == 1 && store.paths(for: "a").isEmpty)
    }

    @Test func theFoldersNearestTheTopStay() {
        var store = ExpandedFolderStore(pathLimit: 100)
        // 60 folders at the top, each with one inside, and one in that.
        let top = (0..<60).map { "f\($0)" }
        let all = top + top.map { $0 + "/in" } + top.map { $0 + "/in/er" }
        store.set(all.shuffled(), for: "a")
        let kept = store.paths(for: "a")
        #expect(kept.count == 100 && Set(top).isSubset(of: kept) && !kept.contains { $0.hasSuffix("/er") })
        // Each comes after the folder it is in.
        for (i, path) in kept.enumerated() {
            let parent = ExpandedFolderStore.parent(of: path)
            #expect(parent.isEmpty || kept[..<i].contains(parent))
        }
        // However they come, the same ones stay, in the same order.
        store.set(all.shuffled(), for: "b")
        #expect(store.paths(for: "b") == kept)
    }

    @Test func theFoldersUsedLongestAgoGoFirst() {
        var store = ExpandedFolderStore(limit: 3)
        for key in ["a", "b", "c"] { store.set(["x"], for: key) }
        // Opened again, "a" is the latest used; once more says nothing new.
        let used = store.use("a"), again = store.use("a"), unknown = store.use("nobody")
        #expect(used && !again && !unknown)
        store.set(["x"], for: "d")
        #expect(store.count == 3 && store.paths(for: "b").isEmpty && store.paths(for: "a") == ["x"])
        // The order lasts from launch to launch, and so does a lower limit.
        var read = ExpandedFolderStore.decoded(store.encoded(), limit: 2, pathLimit: 1)
        #expect(read.count == 2 && read.paths(for: "c").isEmpty)
        read.set(["y", "x"], for: "a")
        #expect(read.paths(for: "a") == ["x"])
        #expect(ExpandedFolderStore.defaultLimit == 50 && ExpandedFolderStore.defaultPathLimit == 100)
    }

    @Test func damagedDataGivesAnEmptyStore() {
        for text in ["", "{", "[]", "null", #"{"entries":{"a":7},"clock":1}"#, #"{"entries":{"a":{"paths":"src","stamp":1}},"clock":1}"#] {
            #expect(ExpandedFolderStore.decoded(Data(text.utf8)) == ExpandedFolderStore(), "\(text)")
        }
        #expect(ExpandedFolderStore.decoded(nil).count == 0)
        // Paths that lead out of the folder, or are none, are not taken.
        let odd = #"{"entries":{"a":{"paths":["../x","/etc","a//b",".","","ok","ok/..","ok/in/"],"stamp":1}},"clock":1}"#
        #expect(ExpandedFolderStore.decoded(Data(odd.utf8)).paths(for: "a") == ["ok"])
    }

    @Test func spacesAndUnicodeStayAsTheyAre() {
        // An accent as a character of its own (as macOS may give it), one at
        // the start of a name, and names with quotes and a line break.
        let paths = ["My Files", "My Files/ two  spaces ", "Ra\u{308}ksmo\u{308}rga\u{30A}s", "蜂蜜", "蜂蜜/\u{301}accent", "🐝/it's \"a\"\nname"]
        var store = ExpandedFolderStore()
        store.set(paths, for: "a")
        let read = ExpandedFolderStore.decoded(store.encoded()).paths(for: "a")
        #expect(Set(read.map { Array($0.utf8) }) == Set(paths.map { Array($0.utf8) }))
        #expect(ExpandedFolderStore.names(in: "蜂蜜/\u{301}accent") == ["蜂蜜", "\u{301}accent"])
        #expect(ExpandedFolderStore.parent(of: "蜂蜜/\u{301}accent") == "蜂蜜" && ExpandedFolderStore.parent(of: "蜂蜜").isEmpty)
    }

    @Test func aPathIsFromTheFolderDown() {
        #expect(ExpandedFolderStore.path("/a/b/c d", from: "/a/b") == "c d")
        #expect(ExpandedFolderStore.path("/a/b/\u{301}x/y", from: "/a/b") == "\u{301}x/y")
        #expect(ExpandedFolderStore.path("/usr/lib", from: "/") == "usr/lib")
        #expect(ExpandedFolderStore.path("~/site/css", from: "~/site") == "css")
        for outside in ["/a/b", "/a/bc/d", "/a", "/x/b/c"] { #expect(ExpandedFolderStore.path(outside, from: "/a/b") == nil) }
    }

    @Test func aFolderShowsWhenEveryFolderAboveItIsOpen() {
        let pending: Set = ["a", "a/b", "a/b/c", "closed/in", "open/in", "shut/open/in"]
        let showing = ExpandedFolderStore.showing(pending, open: ["open", "shut/open"])
        #expect(showing == ["a", "a/b", "open/in", "a/b/c"])
        #expect(ExpandedFolderStore.showing([], open: ["a"]).isEmpty)
    }
}
