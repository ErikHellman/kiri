import Foundation

/// One kind of file that Settings ▸ Files ▸ Default app can hand to Kiri: a name
/// and the extensions people know it by. macOS keeps the default app for a
/// type, not for an extension, and asks the person about each type. So one
/// kind is one type, the type of `fileExtension`, and one question.
public struct DefaultAppFile: Hashable, Sendable, Identifiable {
    public let name: String
    /// The extension that says which type this is.
    public let fileExtension: String
    /// More extensions, which count only where macOS gives them the same
    /// type (that can depend on the installed apps).
    public let more: [String]

    public var id: String { fileExtension }

    init(_ name: String, _ fileExtension: String, _ more: String...) {
        self.name = name
        self.fileExtension = fileExtension
        self.more = more
    }
}

/// The groups of Settings ▸ Files ▸ Default app. Only files that Kiri edits:
/// pictures, PDFs, documents and archives keep the app they have, and so
/// does HTML, which people expect in a browser.
///
/// TypeScript isn't here: to macOS a `.ts` file is a video (an MPEG-2
/// transport stream), so Kiri would get the videos too.
public struct DefaultAppGroup: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let files: [DefaultAppFile]
    /// One button for all of its files. Off for source code: that would be
    /// a question of macOS for each language, most of them unwanted.
    public let asOne: Bool

    public static let text = DefaultAppGroup(id: "text", title: "Text and Markdown", files: [
        DefaultAppFile("Plain text", "txt", "text"),
        DefaultAppFile("Markdown", "md", "markdown", "mdown", "mkd"),
        DefaultAppFile("Logs", "log"),
    ], asOne: true)

    public static let data = DefaultAppGroup(id: "data", title: "Data files", files: [
        DefaultAppFile("CSV", "csv"),
        DefaultAppFile("JSON", "json"),
        DefaultAppFile("YAML", "yaml", "yml"),
        DefaultAppFile("XML", "xml"),
        DefaultAppFile("TOML", "toml", "cfg"),
        DefaultAppFile("TSV", "tsv"),
        DefaultAppFile("INI", "ini"),
    ], asOne: true)

    public static let code = DefaultAppGroup(id: "code", title: "Source code", files: [
        DefaultAppFile("C", "c"),
        DefaultAppFile("C and C++ headers", "h"),
        DefaultAppFile("C#", "cs"),
        DefaultAppFile("C++", "cpp", "cc", "cxx"),
        DefaultAppFile("C++ headers", "hpp", "hh", "hxx"),
        DefaultAppFile("CSS", "css"),
        DefaultAppFile("Diff", "diff", "patch"),
        DefaultAppFile("Go", "go"),
        DefaultAppFile("HCL", "hcl"),
        DefaultAppFile("Java", "java"),
        DefaultAppFile("JavaScript", "js", "mjs", "cjs"),
        DefaultAppFile("JSX", "jsx"),
        DefaultAppFile("Kotlin", "kt"),
        DefaultAppFile("Objective-C", "m"),
        DefaultAppFile("OpenTofu", "tofu"),
        DefaultAppFile("Python", "py"),
        DefaultAppFile("Ruby", "rb"),
        DefaultAppFile("Rust", "rs"),
        DefaultAppFile("Shell scripts", "sh"),
        DefaultAppFile("SQL", "sql"),
        DefaultAppFile("Swift", "swift"),
        DefaultAppFile("Terraform", "tf"),
        DefaultAppFile("Terraform variables", "tfvars"),
        DefaultAppFile("TSX", "tsx"),
        DefaultAppFile("Zig", "zig"),
    ], asOne: false)

    public static let all: [DefaultAppGroup] = [text, data, code]
}

/// What opens one kind of file now, and what did before Kiri.
public struct DefaultAppState: Equatable, Sendable, Identifiable {
    public let file: DefaultAppFile
    /// The type macOS gives the file here ("public.json").
    public let type: String
    /// The extensions of the file that have this type.
    public let extensions: [String]
    /// The name of the app that opens it, nil without one.
    public let app: String?
    /// That app is Kiri.
    public let isKiri: Bool
    /// The app that Undo gives it back to. Nil when there is nothing to
    /// undo: Kiri didn't take it over here, or that app is gone.
    public let previous: String?

    public var id: String { file.id }

    public init(file: DefaultAppFile, type: String, extensions: [String], app: String?, isKiri: Bool, previous: String?) {
        self.file = file
        self.type = type
        self.extensions = extensions
        self.app = app
        self.isKiri = isKiri
        self.previous = previous
    }

    /// ".yaml, .yml"
    public var extensionList: String { extensions.map { "." + $0 }.joined(separator: ", ") }
}

/// The words of Settings ▸ Files ▸ Default app.
public enum DefaultAppText {
    /// What opens a group's files, in a sentence or two.
    public static func summary(_ states: [DefaultAppState]) -> String {
        let kiri = states.filter(\.isKiri), others = states.filter { !$0.isKiri }
        if others.isEmpty { return states.isEmpty ? "" : "Kiri opens \(list(kiri.map(\.file.name), atMost: 7))." }
        var apps: [String] = []
        for app in others.compactMap(\.app) where !apps.contains(app) { apps.append(app) }
        let rest = apps.isEmpty ? "No app opens" : "\(list(apps, atMost: 3)) \(apps.count == 1 ? "opens" : "open")"
        if kiri.isEmpty { return "\(rest) these files now." }
        return "Kiri opens \(list(kiri.map(\.file.name), atMost: 4)). \(rest) the others."
    }

    /// What to say when macOS left some files with their app: the person
    /// said so in its question, or it refused.
    public static func unchanged(_ names: [String]) -> String {
        "macOS did not change \(list(names, atMost: 4))."
    }

    /// "CSV", "CSV and JSON", "CSV, JSON and 3 more".
    static func list(_ names: [String], atMost limit: Int) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        // Never "and 1 more": its name is as short.
        if names.count > limit + 1 {
            return names.prefix(limit).joined(separator: ", ") + " and \(names.count - limit) more"
        }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

/// Which app each type had before Kiri took it over: bundle identifiers by
/// type, as kept in the preferences.
public struct DefaultAppHistory: Equatable, Sendable {
    public private(set) var apps: [String: String]

    public init(_ apps: [String: String] = [:]) { self.apps = apps }

    public subscript(type: String) -> String? { apps[type] }

    /// The default app of `type` changed from `before` to Kiri.
    public mutating func tookOver(_ type: String, from before: String?) { apps[type] = before }

    /// `type` opens in `app` now. If that isn't Kiri, somebody chose it
    /// (Undo, or Finder), and there is nothing left to undo.
    public mutating func opens(_ type: String, in app: String?, kiri: String) {
        if app != kiri { apps[type] = nil }
    }
}
