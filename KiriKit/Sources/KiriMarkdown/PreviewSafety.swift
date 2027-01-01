import Foundation

/// What the preview does with pictures and media a file loads from the
/// internet or from outside its own folder (Settings ▸ General ▸ Privacy). Such a
/// load tells a server that the file was opened, and when, or reads a
/// file the document's author picked, so by default none of it loads
/// until the person says so.
public enum PreviewExternalContent: String, CaseIterable, Sendable {
    /// Held back, with a notice over the preview to accept or deny it.
    case ask
    /// Never loaded, and no notice.
    case deny
    /// Loaded as the file says.
    case allow

    /// The saved setting: `ask` when nothing, or nothing known, is saved.
    public init(saved: String?) { self = saved.flatMap(Self.init(rawValue:)) ?? .ask }

    /// Whether it loads, given the person's answer for this document (nil:
    /// not answered).
    public func loads(answer: Bool?) -> Bool {
        switch self {
        case .ask: answer == true
        case .deny: false
        case .allow: true
        }
    }

    /// Whether a document that holds something back shows the notice.
    public func asks(answer: Bool?) -> Bool { self == .ask && answer == nil }

    /// Whether an HTML page runs its scripts and loads what it wants. The
    /// setting is about pictures, so Always Allow isn't an answer for
    /// scripts: only the person's own answer for this page is.
    public func acceptsPage(answer: Bool?) -> Bool { self != .deny && answer == true }

    /// Whether an HTML page that holds something back shows the notice.
    public func asksForPage(answer: Bool?) -> Bool { self != .deny && answer == nil }
}

/// What a preview holds back.
public struct PreviewHeldBack: Equatable, Sendable {
    /// Pictures or media from the internet (`http:`, `https:`).
    public var remote: Bool
    /// Files outside the document's folder.
    public var outside: Bool
    /// The page's own scripts. Only of an HTML page: a script in any other
    /// file never runs.
    public var scripts: Bool
    /// It is of an HTML page, which loads more than pictures.
    public var isPage: Bool

    public init(remote: Bool = false, outside: Bool = false, scripts: Bool = false, isPage: Bool = false) {
        self.remote = remote
        self.outside = outside
        self.scripts = scripts
        self.isPage = isPage
    }

    public var isEmpty: Bool { !remote && !outside && !scripts }

    /// This, and what `other` holds back.
    public func union(_ other: PreviewHeldBack) -> PreviewHeldBack {
        PreviewHeldBack(remote: remote || other.remote, outside: outside || other.outside,
                        scripts: scripts || other.scripts, isPage: isPage || other.isPage)
    }

    /// What the notice says.
    public var notice: String {
        if isPage {
            let parts = [scripts ? "run scripts" : nil, remote ? "load content from the internet" : nil,
                         outside ? "load files from outside its folder" : nil].compactMap(\.self)
            let list = parts.count > 2 ? parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "")
                : parts.joined(separator: " and ")
            return "This page wants to \(list)."
        }
        return switch (remote, outside) {
        case (true, true): "This document loads pictures or media from the internet and from outside its folder."
        case (true, false): "This document loads pictures or media from the internet."
        default: "This document loads pictures from outside its folder."
        }
    }
}

/// Where a link clicked in the preview goes.
public enum PreviewLink: Equatable, Sendable {
    /// A web page or an address to write to: the browser or the mail app,
    /// as a link anywhere does.
    case web
    /// A file on this Mac: text opens in Kiri, anything else only after
    /// the person agrees.
    case file(URL)
    /// Another app's own kind of link (`x-apple.systempreferences:`,
    /// `zoommtg:`…): only after the person agrees.
    case app(scheme: String)

    public init(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == MarkdownPage.scheme, let file = MarkdownPage.fileURL(for: url) {
            self = .file(file)
        } else if url.isFileURL {
            self = .file(url.standardizedFileURL)
        } else if ["http", "https", "mailto"].contains(scheme) {
            self = .web
        } else {
            self = .app(scheme: scheme)
        }
    }
}
