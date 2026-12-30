import AppKit
import KiriKit
import SwiftUI

/// A file Kiri shows instead of editing it (`KiriDocument.media`): what it
/// is, where, and how large.
struct MediaFile: Equatable {
    let url: URL
    let kind: MediaKind
    let size: Int
}

/// What the status bar says about a file in a viewer: "PNG · 1920 × 1080 · 2.4 MB".
struct MediaStatus: Equatable {
    var symbol: String
    var text: String
    var help: String
    /// The widest `text` gets as the file is scrolled, so the bar keeps its
    /// width.
    var widest: String?
    /// How many pages a PDF that shows has: it can be searched, and Go to
    /// Line goes to one of them. Nil for anything else, and for a PDF that
    /// waits for its password.
    var pages: Int?
    /// What the viewer leaves out of the file, told above it (`DocumentGaps`).
    var notice: String?
}

/// ⌘+, ⌘− and ⌘0 (View ▸ Bigger Text, Smaller Text, Actual Size), which
/// zoom a picture or a PDF instead of the text.
enum MediaZoom { case bigger, smaller, actualSize }

/// One kind of viewer: a picture (`ImageViewer`), a video (`VideoViewer`),
/// a PDF (`PDFViewer`), a document of Office or iWork (`DocumentViewer`), an
/// archive's contents (`ArchiveViewer`), a program's symbols (`ProgramViewer`),
/// music as notes (`MIDIViewer`), a font (`FontViewer`) or a certificate
/// (`CertificateViewer`).
@MainActor protocol MediaContent: AnyObject {
    /// What goes in the editor's place.
    var view: NSView { get }
    /// What takes the keyboard (to scroll, or play and pause).
    var keyView: NSView { get }
    /// Called with what the status bar adds about the file, as it is
    /// learned ("1920 × 1080", "36 frames").
    var onDetails: (([String]) -> Void)? { get set }
    /// Shows the file at `url`: when it opens, and again when it changes on disk.
    func load(_ url: URL)
    /// The tab is going, or shows another file.
    func stop()
    /// False when it doesn't zoom (the text size changes instead).
    func zoom(_ step: MediaZoom) -> Bool
    /// A pinch or a ⌘-scroll over it, as `ZoomTarget.zoomGesture` takes it.
    func zoomGesture(_ event: NSEvent) -> Bool?
}

/// The viewer of one tab's picture, video, PDF, document or archive (read-only, but
/// for a PDF's annotations), in the editor's place (`TabEditorSlot`), as `LargeFileViewer` is for a large
/// text file. Made when the tab shows such a file, never at launch: the
/// video player and its frameworks load only when a video opens
/// (`VideoPlugin`).
final class MediaViewer {
    let view: ViewerContainer
    let kind: MediaKind
    private(set) weak var document: KiriDocument?
    private weak var model: EditorModel?
    private let content: MediaContent
    private var file: MediaFile
    private var details: [String] = []
    private var gaps: String?

    init(document: KiriDocument, media: MediaFile, model: EditorModel) {
        self.document = document
        self.model = model
        file = media
        kind = media.kind
        switch media.kind {
        case .image: content = ImageViewer()
        case .video: content = VideoViewer()
        case .pdf: content = PDFViewer(file: document.pdf ?? PDFFile(), model: model)
        case .archive(let format): content = ArchiveViewer(format: format)
        case .document(let format): content = DocumentViewer(format: format)
        case .program: content = ProgramViewer(place: document.programPlace)
        case .midi: content = MIDIViewer()
        case .font: content = FontViewer()
        case .certificate(let format): content = CertificateViewer(format: format)
        }
        view = ViewerContainer(content: content.view)
        view.zoomHandler = { [weak content] event in content?.zoomGesture(event) }
        content.onDetails = { [weak self] details in
            self?.details = details
            self?.publish()
        }
        (content as? DocumentViewer)?.onGaps = { [weak self] in
            self?.gaps = $0
            self?.publish()
        }
        if let program {
            program.showInHex = { [weak document] offset in document?.setHex(true, selecting: offset..<offset) }
            program.onStop = { [weak document] in document?.programPlace = $0 }
        }
        model.media = self
        document.mediaViewer = self
        publish()
        content.load(media.url)
    }

    var keyView: NSView { content.keyView }
    /// The PDF's viewer, when it is one.
    var pdf: PDFViewer? { content as? PDFViewer }
    /// The picture, when it is one and shows: for a print job.
    var picture: (image: CGImage, size: CGSize)? { (content as? ImageViewer)?.picture }
    /// The list of a program's symbols, when it is one.
    var program: ProgramViewer? { content as? ProgramViewer }

    /// The file changed on disk (or was renamed): it shows again.
    func reload(_ new: MediaFile) {
        file = new
        publish()
        content.load(new.url)
    }

    /// The file is the same, somewhere else or of another size (a save).
    func moved(to new: MediaFile) {
        file = new
        pdf?.moved(to: new.url)
        publish()
    }

    func stop() {
        content.stop()
        if model?.media === self {
            model?.media = nil
            model?.mediaStatus = nil
        }
        if document?.mediaViewer === self { document?.mediaViewer = nil }
    }

    func zoom(_ step: MediaZoom) -> Bool { content.zoom(step) }

    #if DEBUG || KIRI_SELFTEST
    /// For the self-test.
    var contentForTests: MediaContent { content }
    #endif

    private func publish() {
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)
        func text(_ details: [String]) -> String { ([kind.name] + details + [size]).joined(separator: " · ") }
        var status = MediaStatus(symbol: symbol, text: text(details), help: help)
        status.notice = gaps
        if let pdf, pdf.isReady {
            status.pages = pdf.pageCount
            status.widest = text([MediaText.page(pdf.pageCount, of: pdf.pageCount)] + details.dropFirst())
        }
        if model?.mediaStatus != status { model?.mediaStatus = status }
    }

    private var symbol: String {
        switch kind {
        case .image: FileIcon.image.symbol
        case .video: FileIcon.video.symbol
        case .pdf: FileIcon.pdf.symbol
        case .archive: FileIcon.archive.symbol
        case .document(let format): FileIcon.document(format.family).symbol
        case .program: FileIcon.program.symbol
        case .midi: FileIcon.midi.symbol
        case .font: FileIcon.font.symbol
        case .certificate: FileIcon.certificate.symbol
        }
    }

    /// The View menu's key for it now, or its name where it has none.
    private func keys(_ command: ShortcutCommand) -> String {
        ShortcutStore.shared[command]?.glyphs ?? command.info.title
    }

    private var help: String {
        switch kind {
        case .image: "Read-only. Pinch, or scroll with ⌘ held, to zoom (or \(keys(.bigger)) and \(keys(.smaller)), \(keys(.actualSize)) for the actual size); drag to move around; double-click to fit."
        case .video: "Read-only. Space plays and pauses. Pinch, or scroll with ⌘ held, to zoom; double-click to fit again."
        case .pdf: (document?.isReadOnly == false ? "" : "Read-only. ") + "Pinch, or scroll with ⌘ held, to zoom (or \(keys(.bigger)) and \(keys(.smaller)), \(keys(.actualSize)) for the actual size); double-click beside the text to fit the width; \(keys(.goToLine)) goes to a page."
        case .archive: "Read-only: what the archive holds, with each file’s size unpacked."
        case .document(let format): "Read-only, as macOS draws it: \(format.name) may show it differently."
        case .midi: "Read-only: the Mac’s own instruments play it. Space plays and pauses."
        case .font: "Read-only: the font isn’t installed. Click a character to see its name; \(keys(.hex)) shows the file’s bytes."
        case .certificate: "Read-only: what it says. Kiri doesn’t check whether it is to be trusted."
        case .program: "Read-only: the functions and data in it, and what it uses. \(keys(.hex)) shows its bytes."
        }
    }
}

/// Where a viewer sits in the editor's place: its content, inset (a video
/// is a card on the paper, clear of the status bar), a message over it
/// when the file can't be shown, and files dropped on it opening as they
/// do anywhere on the window.
final class ViewerContainer: NSView {
    let content: NSView
    /// Around `content`; a corner radius rounds it.
    var insets = NSEdgeInsets() { didSet { needsLayout = true } }
    private(set) var message: NSView?
    /// Takes a pinch or a ⌘-scroll over it (`ZoomTarget`); nil leaves it
    /// to the view around it.
    var zoomHandler: ((NSEvent) -> Bool?)?

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
        registerForDraggedTypes(FileDrop.types)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        content.frame = NSRect(x: insets.left, y: insets.top, width: max(0, bounds.width - insets.left - insets.right),
                               height: max(0, bounds.height - insets.top - insets.bottom))
        message?.frame = bounds
    }

    /// Shows `view` over the content (nil takes it away), and hides the content under it.
    func show(message view: NSView?) {
        message?.removeFromSuperview()
        message = view
        content.isHidden = view != nil
        if let view {
            view.frame = bounds
            addSubview(view)
        }
    }

    // Files dropped on a picture, a video, a PDF, a document or an archive open, as anywhere else on the window.
    // (The window knows which side of the editors they are over.)
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingEntered(sender) ?? FileDrop.operation(sender)
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (window as? DocumentNSWindow)?.draggingUpdated(sender) ?? FileDrop.operation(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { (window as? DocumentNSWindow)?.draggingExited(sender) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !FileDrop.operation(sender).isEmpty }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let window else { return false }
        if let window = window as? DocumentNSWindow { return window.performDragOperation(sender) }
        return FileDrop.perform(sender, in: window)
    }
}

/// What a viewer says when it can't show its file: what went wrong in a
/// line or two on the paper, and a way to open the file elsewhere.
struct ViewerMessage: View {
    let symbol: String
    let title: String
    let detail: String
    /// Offers "Open in <app>" for this file.
    var url: URL?
    /// Offers to show the file's bytes.
    var showInHex: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.honeyMuted)
                .accessibilityHidden(true)
            Text(title).font(.honey(.title3, weight: .heavy)).multilineTextAlignment(.center)
            Text(detail).font(.honey(.body)).foregroundStyle(Color.honeyMuted).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let url { OpenElsewhereButton(url: url).padding(.top, 6) }
            if let showInHex { Button("Show in Hex", action: showInHex).buttonStyle(.honeyGlass).padding(.top, 6) }
        }
        .padding(24)
        .padding(.bottom, 40) // clear of the status bar
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// As a view for a `ViewerContainer`.
    func hosted() -> NSView {
        let host = NSHostingView(rootView: self)
        host.sizingOptions = []
        return host
    }
}

/// "Open in <app>": the file in the app that opens it by default. Nothing,
/// when that is Kiri or no app does.
struct OpenElsewhereButton: View {
    let url: URL

    var body: some View {
        if let app = NSWorkspace.shared.urlForApplication(toOpen: url),
           app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL {
            Button("Open in \(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""))") {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            .buttonStyle(.honeyGlass)
        }
    }
}

// MARK: Telemetry

extension Telemetry {
    /// A picture, video, PDF, document or archive opened in a viewer: which kind, and its format.
    static func mediaOpened(_ kind: MediaKind, bytes: Int) {
        track("viewer_open", ["kind": kind.family, "format": kind.name])
        fileOpened(language: .plainText, bytes: bytes)
    }
}
