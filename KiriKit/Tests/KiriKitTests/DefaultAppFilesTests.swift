import Testing
@testable import KiriKit

@Suite struct DefaultAppFilesTests {
    private func state(_ file: DefaultAppFile, in app: String?, previous: String? = nil) -> DefaultAppState {
        DefaultAppState(file: file, type: "type." + file.id, extensions: [file.fileExtension], app: app, isKiri: app == "Kiri", previous: previous)
    }

    @Test func eachExtensionIsOfferedOnce() {
        let all = DefaultAppGroup.all.flatMap(\.files).flatMap { [$0.fileExtension] + $0.more }
        #expect(Set(all).count == all.count)
        #expect(DefaultAppGroup.data.files.contains { $0.fileExtension == "csv" })
    }

    /// Everything offered is text that Kiri knows, and nothing that people
    /// open in a browser or that macOS takes for a video.
    @Test func onlyFilesThatKiriEditsAreOffered() {
        for file in DefaultAppGroup.all.flatMap(\.files) {
            for ext in [file.fileExtension] + file.more {
                #expect(Language.all.contains { $0.extensions.contains(ext) }, "\(ext)")
            }
        }
        let offered = Set(DefaultAppGroup.all.flatMap(\.files).flatMap { [$0.fileExtension] + $0.more })
        #expect(offered.isDisjoint(with: ["html", "htm", "xhtml", "svg", "ts", "mts", "cts", "command", "ics", "eml"]))
    }

    @Test func theSummarySaysWhatOpensTheFiles() {
        let files = DefaultAppGroup.data.files
        #expect(DefaultAppText.summary([]).isEmpty)
        #expect(DefaultAppText.summary([state(files[0], in: "Numbers")]) == "Numbers opens these files now.")
        #expect(DefaultAppText.summary([state(files[0], in: "Numbers"), state(files[1], in: "Xcode"), state(files[2], in: "Xcode")])
            == "Numbers and Xcode open these files now.")
        #expect(DefaultAppText.summary([state(files[0], in: "Kiri"), state(files[1], in: "Xcode"), state(files[2], in: nil)])
            == "Kiri opens CSV. Xcode opens the others.")
        #expect(DefaultAppText.summary([state(files[0], in: "Kiri"), state(files[1], in: "Kiri")]) == "Kiri opens CSV and JSON.")
        #expect(DefaultAppText.summary([state(files[0], in: nil)]) == "No app opens these files now.")
        #expect(DefaultAppText.summary([state(files[0], in: "Kiri"), state(files[1], in: nil)]) == "Kiri opens CSV. No app opens the others.")
    }

    @Test func longListsAreCut() {
        #expect(DefaultAppText.list(["A"], atMost: 2) == "A")
        #expect(DefaultAppText.list(["A", "B", "C"], atMost: 2) == "A, B and C")
        #expect(DefaultAppText.list(["A", "B", "C", "D"], atMost: 2) == "A, B and 2 more")
        #expect(DefaultAppText.unchanged(["CSV", "XML"]) == "macOS did not change CSV and XML.")
    }

    @Test func theHistoryKeepsTheAppBeforeKiri() {
        var history = DefaultAppHistory()
        history.tookOver("public.json", from: "com.apple.dt.Xcode")
        #expect(history["public.json"] == "com.apple.dt.Xcode")
        history.opens("public.json", in: "se.hellsoft.kiri", kiri: "se.hellsoft.kiri")
        #expect(history["public.json"] == "com.apple.dt.Xcode")
        // Finder gave the files to another app: nothing to undo.
        history.opens("public.json", in: "com.apple.TextEdit", kiri: "se.hellsoft.kiri")
        #expect(history["public.json"] == nil)
        // No app opened them before.
        history.tookOver("dyn.rs", from: nil)
        #expect(history.apps.isEmpty)
    }

    @Test func extensionsReadAsPeopleWriteThem() {
        let yaml = DefaultAppFile("YAML", "yaml", "yml")
        let state = DefaultAppState(file: yaml, type: "public.yaml", extensions: ["yaml", "yml"], app: nil, isKiri: false, previous: nil)
        #expect(state.extensionList == ".yaml, .yml")
    }
}
