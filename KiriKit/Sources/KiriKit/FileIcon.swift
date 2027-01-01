import Foundation

/// The small icon a file has in the folder sidebar: a shape for what kind
/// of file it is and a tint for its language, so a folder can be scanned
/// by color. The tints are the syntax tokens the editor already uses, and
/// a file Kiri has no language for keeps the plain muted document.
///
/// The shape carries the kind (code, markup, data, settings, a script, a
/// table, prose) and the tint only tells languages of a kind apart, so
/// color is never the only thing that says what a file is.
public struct FileIcon: Hashable, Sendable {
    /// An SF Symbol's name.
    public let symbol: String
    /// The syntax token it is tinted with, or nil for `fg-muted`.
    public let tint: SyntaxKind?

    public init(symbol: String, tint: SyntaxKind? = nil) {
        self.symbol = symbol
        self.tint = tint
    }

    /// A file of no known language, and plain text.
    public static let document = FileIcon(symbol: "doc.text")

    private static let code = "chevron.left.forwardslash.chevron.right"
    private static let data = "curlybraces"
    private static let settings = "gearshape"
    private static let script = "terminal"
    private static let table = "tablecells"
    private static let prose = "doc.richtext"
    private static let database = "cylinder"
    private static let infrastructure = "square.stack.3d.up"

    /// By language id. Markup shares the code shape (it is tags) in the
    /// tag color; folders are amber, so no file is (`heading`, the amber
    /// token, is not used).
    private static let byLanguage: [String: FileIcon] = [
        Language.markdown.id: FileIcon(symbol: prose, tint: .function),
        Language.json.id: FileIcon(symbol: data, tint: .attribute),
        Language.yaml.id: FileIcon(symbol: settings, tint: .property),
        Language.toml.id: FileIcon(symbol: settings, tint: .property),
        Language.ini.id: FileIcon(symbol: settings, tint: .property),
        Language.xml.id: FileIcon(symbol: code, tint: .tag),
        Language.html.id: FileIcon(symbol: code, tint: .tag),
        Language.css.id: FileIcon(symbol: data, tint: .type),
        Language.csv.id: FileIcon(symbol: table, tint: .string),
        Language.swift.id: FileIcon(symbol: code, tint: .number),
        Language.javascript.id: FileIcon(symbol: code, tint: .attribute),
        Language.typescript.id: FileIcon(symbol: code, tint: .function),
        Language.tsx.id: FileIcon(symbol: code, tint: .function),
        Language.python.id: FileIcon(symbol: code, tint: .string),
        Language.ruby.id: FileIcon(symbol: code, tint: .tag),
        Language.go.id: FileIcon(symbol: code, tint: .function),
        Language.rust.id: FileIcon(symbol: code, tint: .property),
        Language.java.id: FileIcon(symbol: code, tint: .tag),
        Language.kotlin.id: FileIcon(symbol: code, tint: .type),
        Language.csharp.id: FileIcon(symbol: code, tint: .type),
        Language.c.id: FileIcon(symbol: code, tint: .keyword),
        Language.cpp.id: FileIcon(symbol: code, tint: .keyword),
        Language.objectiveC.id: FileIcon(symbol: code, tint: .keyword),
        Language.zig.id: FileIcon(symbol: code, tint: .number),
        Language.gradle.id: FileIcon(symbol: code, tint: .string),
        Language.sql.id: FileIcon(symbol: database, tint: .escape),
        Language.shell.id: FileIcon(symbol: script, tint: .string),
        Language.makefile.id: FileIcon(symbol: script, tint: .property),
        Language.dockerfile.id: FileIcon(symbol: script, tint: .function),
        Language.terraform.id: FileIcon(symbol: infrastructure, tint: .keyword),
        Language.openTofu.id: FileIcon(symbol: infrastructure, tint: .attribute),
        Language.hcl.id: FileIcon(symbol: infrastructure, tint: .property),
        Language.batch.id: FileIcon(symbol: script, tint: .attribute),
        Language.powershell.id: FileIcon(symbol: script, tint: .function),
        Language.diff.id: FileIcon(symbol: "plus.forwardslash.minus", tint: .string),
        Language.calendar.id: FileIcon(symbol: "calendar", tint: .tag),
        Language.email.id: FileIcon(symbol: "envelope", tint: .function),
    ]

    /// The tints in use: each is checked for contrast on the sidebar's
    /// fills in every theme and mode (`FileIconTests`).
    public static let tints: Set<SyntaxKind> = Set(byLanguage.values.compactMap(\.tint))

    public static func of(_ language: Language) -> FileIcon { byLanguage[language.id] ?? document }

    /// The icon for a file, from its name alone (nothing is read): a
    /// picture, a video, a PDF, a document or an archive (which Kiri shows in a viewer)
    /// by its kind, any other by its language.
    public static func forFile(named name: String) -> FileIcon {
        switch MediaKind.guess(fileName: name) {
        case .image?: image
        case .video?: video
        case .pdf?: pdf
        case .archive?: archive
        case .document(let format)?: document(format.family)
        case .program?: program
        case .midi?: midi
        case .font?: font
        case .certificate?: certificate
        case nil: of(Language.detect(fileName: name))
        }
    }

    // In tints the languages use already (`tints`).
    public static let image = FileIcon(symbol: "photo", tint: .function)
    public static let video = FileIcon(symbol: "film", tint: .keyword)
    public static let pdf = FileIcon(symbol: "doc.text.image", tint: .tag)
    public static let archive = FileIcon(symbol: "doc.zipper", tint: .property)
    public static let font = FileIcon(symbol: "textformat", tint: .heading)
    public static let certificate = FileIcon(symbol: "checkmark.seal", tint: .number)
    public static let midi = FileIcon(symbol: "pianokeys", tint: .keyword)
    public static let program = FileIcon(symbol: "cpu", tint: .number)

    /// A Word or Pages document, a spreadsheet, or slides.
    public static func document(_ family: DocumentFormat.Family) -> FileIcon {
        switch family {
        case .word: FileIcon(symbol: prose, tint: .keyword)
        case .spreadsheet: FileIcon(symbol: table, tint: .type)
        case .slides: FileIcon(symbol: "play.rectangle", tint: .number)
        }
    }
}

/// The round badge at the bottom left of the icon of a symbolic link. The
/// icon below it stays that of the file. A broken link has another shape,
/// too, so the color is not the only sign.
public struct LinkBadge: Hashable, Sendable {
    /// An SF Symbol's name.
    public let symbol: String
    /// The round, and the symbol on it.
    public let fill: Honey.Token
    public let ink: Honey.Token

    public static let link = LinkBadge(symbol: "arrow.turn.up.right", fill: Honey.fg, ink: Honey.surface)
    public static let broken = LinkBadge(symbol: "xmark", fill: Honey.danger, ink: Honey.surface)

    /// Its width, and the gap that is cut out of the icon around it, in points.
    public static let size = 9.0
    public static let gap = 1.0

    public static func of(_ link: SymbolicLink?) -> LinkBadge { link?.isBroken == true ? broken : self.link }

    public static func == (a: LinkBadge, b: LinkBadge) -> Bool { a.symbol == b.symbol }
    public func hash(into hasher: inout Hasher) { hasher.combine(symbol) }
}
