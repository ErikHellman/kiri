/// What a double-click on a title bar does: System Settings ▸ Desktop &
/// Dock ▸ "Double-click a window's title bar to".
public enum TitleBarAction: Equatable, Sendable {
    case fill, zoom, minimize, nothing

    /// The key macOS keeps the choice under, in the global preferences.
    public static let key = "AppleActionOnDoubleClick"

    /// The choice that `setting` stands for. Without one, or with one that
    /// a later macOS adds, a title bar zooms.
    public init(setting: String?) {
        switch setting {
        case "Fill": self = .fill
        case "Minimize": self = .minimize
        case "None": self = .nothing
        default: self = .zoom
        }
    }
}
