/// How wide the text of a preview gets (Settings ▸ Editor). Wide and Full
/// go by the preview's panel, so they follow the window, and none is ever
/// narrower than Standard: in a small panel all three look the same.
public enum PreviewWidth: String, CaseIterable, Sendable {
    /// A column that reads well, whatever the width of the panel.
    case standard
    /// Three quarters of the panel.
    case wide
    /// All of the panel, but for its margins.
    case full

    /// The saved setting: `standard` when nothing, or nothing known, is saved.
    public init(saved: String?) { self = saved.flatMap(Self.init(rawValue:)) ?? .standard }

    /// The page's `max-width`.
    var css: String {
        switch self {
        case .standard: "50rem"
        case .wide: "max(50rem, 75%)"
        case .full: "none"
        }
    }
}
