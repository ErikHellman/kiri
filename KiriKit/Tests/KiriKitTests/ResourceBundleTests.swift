import Foundation
import Testing
@testable import KiriKit

@Suite struct ResourceBundleTests {
    @Test func anAppThatIsGoneHasNoBundle() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-bundles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Kiri.app")
        for module in ["Some", "Late"] {
            let resources = app.appendingPathComponent("Contents/Resources/KiriKit_\(module).bundle/Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        }
        var isAsked = false
        func module() -> Bundle { isAsked = true; return .main }

        #expect(ResourceBundle.find("Some", app: app, or: module()) != nil)
        #expect(ResourceBundle.find("Other", app: app, or: module()) == nil)
        try FileManager.default.moveItem(at: app, to: folder.appendingPathComponent("Moved.app"))
        // (Not "Some": Foundation can keep a bundle that it has opened.)
        #expect(ResourceBundle.find("Late", app: app, or: module()) == nil)
        // `Bundle.module` would have stopped the app.
        #expect(!isAsked)
    }

    @Test func outsideAnAppTheModuleHasIt() {
        #expect(ResourceBundle.find("Some", app: URL(fileURLWithPath: "/usr/bin"), or: .main) === Bundle.main)
    }
}
