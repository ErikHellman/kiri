import Foundation
import Testing
@testable import KiriKit

/// Where a symbolic link leads, when Kiri asks before it follows one, and
/// what it says.
struct SymbolicLinkTests {
    /// A folder `kiri` with links, and things beside it.
    private final class Files {
        let base: String
        init() throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-links-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            base = SymbolicLink.realPath(folder.path)!
            for name in ["kiri/docs", "kiri/real/deep", "kiri-old", "shared"] { try make(folder: name) }
            for name in ["kiri/AGENTS.md", "kiri/docs/plan.md", "kiri-old/plan.md", "shared/notes.md"] { try write(name) }
        }
        deinit { try? FileManager.default.removeItem(atPath: base) }
        func path(_ name: String) -> String { base + "/" + name }
        func make(folder name: String) throws { try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true) }
        func write(_ name: String) throws { try Data(name.utf8).write(to: URL(fileURLWithPath: path(name))) }
        /// Links `name` to `target`, and follows it.
        func link(_ name: String, _ target: String) throws -> SymbolicLink {
            try FileManager.default.createSymbolicLink(atPath: path(name), withDestinationPath: target)
            return try #require(SymbolicLink(at: path(name)))
        }
    }

    @Test func aTargetInTheFolderOrBelowIsInside() throws {
        let files = try Files(), root = files.path("kiri")
        let same = try files.link("kiri/CLAUDE.md", "AGENTS.md")
        #expect(same == SymbolicLink(path: files.path("kiri/AGENTS.md"), target: .file))
        #expect(same.path(from: root) == "AGENTS.md")
        #expect(try files.link("kiri/plan.md", "docs/plan.md").path(from: root) == "docs/plan.md")
        #expect(try files.link("kiri/docs/up.md", "../AGENTS.md").path(from: root) == "AGENTS.md")
        // A link from another place into the folder.
        #expect(try files.link("shared/agents.md", files.path("kiri/AGENTS.md")).path(from: root) == "AGENTS.md")
        // A folder, and the folder itself.
        let deep = try files.link("kiri/deep", "real/deep")
        #expect(deep.target == .folder && deep.path(from: root) == "real/deep")
        #expect(try files.link("kiri/self", ".").path(from: root)?.isEmpty == true)
    }

    @Test func anyOtherPlaceIsOutside() throws {
        let files = try Files(), root = files.path("kiri")
        #expect(try files.link("kiri/notes.md", "../shared/notes.md").path(from: root) == nil)
        // The same letters at the start do not make it the same folder.
        #expect(try files.link("kiri/old.md", "../kiri-old/plan.md").path(from: root) == nil)
        #expect(SymbolicLink.path("/a/kiri-old/x", from: "/a/kiri") == nil)
        #expect(SymbolicLink.path("/a", from: "/a/kiri") == nil)
        #expect(SymbolicLink.path("/a/kiri", from: "/") == "a/kiri")
        let folder = try files.link("kiri/assets", files.path("shared"))
        #expect(folder.target == .folder && folder.path(from: root) == nil)
    }

    @Test func aChainIsFollowedToItsEnd() throws {
        let files = try Files(), root = files.path("kiri")
        // It leaves the folder and comes back, or only seems to stay in it.
        _ = try files.link("shared/back.md", "../kiri/AGENTS.md")
        #expect(try files.link("kiri/round.md", "../shared/back.md").path(from: root) == "AGENTS.md")
        _ = try files.link("kiri/out.md", "../shared/notes.md")
        #expect(try files.link("kiri/first.md", "out.md") == SymbolicLink(path: files.path("shared/notes.md"), target: .file))
        // Through a folder that is a link.
        _ = try files.link("kiri/way", "../shared")
        #expect(try files.link("kiri/through.md", "way/notes.md").path(from: root) == nil)
    }

    @Test func aFolderThatIsALinkIsComparedByItsRealPath() throws {
        let files = try Files()
        _ = try files.link("project", "kiri")
        let link = try files.link("kiri/CLAUDE.md", "AGENTS.md")
        #expect(SymbolicLink(at: files.path("project/CLAUDE.md")) == link)
        #expect(link.path(from: files.path("project")) == nil)
        #expect(link.path(from: try #require(SymbolicLink.realPath(files.path("project")))) == "AGENTS.md")
    }

    @Test func aBrokenLinkSaysWhereItPoints() throws {
        let files = try Files()
        #expect(try files.link("kiri/gone.md", "docs/../nothing.md") == SymbolicLink(path: files.path("kiri/nothing.md"), target: .missing))
        #expect(try files.link("kiri/far.md", "/no/such/place.md") == SymbolicLink(path: "/no/such/place.md", target: .missing))
        // The end of a chain, not its first step.
        #expect(try files.link("kiri/chain.md", "gone.md").path == files.path("kiri/nothing.md"))
        // A file where a folder would have to be.
        #expect(try files.link("kiri/odd.md", "AGENTS.md/x").isBroken)
    }

    @Test func aLoopEnds() throws {
        let files = try Files()
        try FileManager.default.createSymbolicLink(atPath: files.path("kiri/a"), withDestinationPath: "b")
        let loop = try files.link("kiri/b", "a")
        #expect(loop.target == .loop && loop.isBroken && loop.path == files.path("kiri/a"))
        #expect(try files.link("kiri/me", "me") == SymbolicLink(path: files.path("kiri/me"), target: .loop))
    }

    @Test func onlyTheLastNameMakesItALink() throws {
        let files = try Files()
        _ = try files.link("way", "kiri")
        #expect(SymbolicLink.isLink(files.path("way")))
        #expect(!SymbolicLink.isLink(files.path("way/AGENTS.md")) && SymbolicLink(at: files.path("way/AGENTS.md")) == nil)
        #expect(!SymbolicLink.isLink(files.path("none")) && SymbolicLink(at: files.path("none")) == nil)
    }

    // MARK: Words

    @Test func theHelpTagIsShortInTheFolder() {
        let inside = SymbolicLink(path: "/Users/me/kiri/docs/a.md", target: .file)
        #expect(inside.words(from: "/Users/me/kiri", home: "/Users/me") == "Symbolic link to docs/a.md")
        #expect(inside.words(from: "/Users/me/other", home: "/Users/me") == "Symbolic link to ~/kiri/docs/a.md")
        #expect(SymbolicLink(path: "/etc/x", target: .missing).words(from: nil, home: "/Users/me") == "Broken symbolic link to /etc/x")
        #expect(SymbolicLink(path: "/a", target: .folder).words(from: "/a", home: "/b") == "Symbolic link to /a")
    }

    @Test func theQuestionNamesTheLinkAndTheTarget() {
        let file = SymbolicLink(path: "/Users/me/shared/shared-notes.md", target: .file)
        let notice = LinkNotice(link: "notes.md", to: file, folder: "kiri", home: "/Users/me")
        #expect(notice.title == "Open “shared-notes.md” from outside this folder?")
        #expect(notice.text == "“notes.md” is a symbolic link. It opens this file, which is not in the folder “kiri”:")
        #expect(notice.name == "shared-notes.md" && notice.path == "~/shared/shared-notes.md" && notice.asks && !notice.isFolder)

        let alone = LinkNotice(link: ".zshrc", to: SymbolicLink(path: "/Users/me/dotfiles/zshrc", target: .file), folder: nil, home: "/Users/me")
        #expect(alone.title == "Open “zshrc”?" && alone.text == "“.zshrc” is a symbolic link. It opens this file in another folder:")

        let folder = LinkNotice(link: "assets", to: SymbolicLink(path: "/srv/kiri-assets", target: .folder), folder: "kiri", home: "/Users/me")
        #expect(folder.title == "Open the folder “kiri-assets” in a new window?" && folder.isFolder)
        #expect(folder.text == "“assets” is a symbolic link. It opens this folder, which is not in the folder “kiri”:")

        let broken = LinkNotice(link: "old-plan.txt", to: SymbolicLink(path: "/srv/plan.txt", target: .missing), folder: "kiri", home: "/Users/me")
        #expect(broken.title == "“old-plan.txt” is a broken link" && !broken.asks)
        #expect(broken.text == "The file that this symbolic link points to does not exist:")

        let host = LinkNotice(link: "a", to: SymbolicLink(path: "/Users/me/b", target: .file), folder: nil, home: "/Users/me", host: "server")
        #expect(host.path == "server:/Users/me/b")
    }

    @Test func aNameCannotChangeTheQuestion() {
        #expect(SymbolicLink.shown("a\nb\u{1b}c\u{2029}d") == "a\u{FFFD}b\u{FFFD}c\u{FFFD}d")
        // "gpj.exe" that reads as "exe.jpg".
        #expect(SymbolicLink.shown("\u{202E}gpj.exe") == "\u{FFFD}gpj.exe")
        #expect(SymbolicLink.shown("x\u{2066}\u{200F}y") == "x\u{FFFD}\u{FFFD}y")
        // A Hebrew name stays readable, and keeps its direction to itself.
        #expect(SymbolicLink.shown("שלום.md") == "\u{2068}שלום.md\u{2069}")
        #expect(SymbolicLink.shown("résumé 👩‍💻.md") == "résumé 👩‍💻.md")
        let long = SymbolicLink.shown(String(repeating: "a", count: 250) + ".md")
        #expect(long.count <= 80 && long.hasSuffix(".md") && long.contains("…"))

        let notice = LinkNotice(link: "a”?\nOpen “b", to: SymbolicLink(path: "/x\u{202E}/y\n", target: .file), folder: "f\n", home: "/")
        #expect(!(notice.title + notice.text + notice.name + notice.path).unicodeScalars.contains { $0 == "\n" || $0 == "\u{202E}" })
        // (The whole of a long path is there.)
        let deep = "/" + String(repeating: "b", count: 200) + "/c"
        #expect(LinkNotice(link: "a", to: SymbolicLink(path: deep, target: .file), folder: nil, home: "/").path == deep)
    }
}
