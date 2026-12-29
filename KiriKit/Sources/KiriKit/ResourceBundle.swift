import Foundation

/// The resource bundle of a module (`KiriKit_<module>.bundle`), when it is
/// there.
///
/// `Bundle.module`, which SwiftPM generates, stops the app when it finds no
/// bundle. It looks at the first use, which can be days after the launch, and
/// by then the app can be gone from its place: moved, renamed, in the Trash
/// or taken away by an update. So code that reads a resource when it needs it
/// asks here, and does without it if there is none.
public enum ResourceBundle {
    /// `fallback` is the module's own `Bundle.module`. It is asked only
    /// outside an app: in the tests, which have their bundles elsewhere.
    public static func find(_ module: String, or fallback: @autoclosure () -> Bundle) -> Bundle? {
        find(module, app: Bundle.main.bundleURL, or: fallback())
    }

    static func find(_ module: String, app: URL, or fallback: @autoclosure () -> Bundle) -> Bundle? {
        guard app.pathExtension == "app" else { return fallback() }
        return Bundle(url: app.appendingPathComponent("Contents/Resources/KiriKit_\(module).bundle"))
    }
}
