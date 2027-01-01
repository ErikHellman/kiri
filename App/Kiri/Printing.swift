import AppKit
import KiriKit
import PDFKit
import WebKit

// File ▸ Print… (⌘P). What the front tab shows goes on paper: its text in
// the colors of a light theme (`TextPrintView`), its preview, a PDF or a
// picture (`SheetPrintView`). macOS has the print window, with its preview
// of the pages and Save as PDF. Nothing of this is made before the person
// prints.

extension DocumentTab {
    enum Printable { case text, preview, pdf, picture }

    /// What of the tab prints, or nil for what Kiri doesn't print: a table,
    /// a video, an archive, an Office document, the bytes of a file, and a
    /// text as long as a large file. With the preview beside the text, the
    /// side that has the keyboard prints.
    var printable: Printable? {
        guard document.remote?.isReady != false, document.hex == nil, !document.isLargeFile else { return nil }
        if document.media != nil {
            if model.mediaStatus?.pages != nil { return document.pdf?.document?.allowsPrinting == true ? .pdf : nil }
            return mediaViewer?.picture == nil ? nil : .picture
        }
        guard document.holdsText, !document.holdsLongText else { return nil }
        if showsTextPreview { return textPreview is TablePreview ? nil : .preview }
        return previewHasKeyboard && !(textPreview is TablePreview) ? .preview : .text
    }

    /// The keyboard is in the preview beside the text.
    private var previewHasKeyboard: Bool {
        guard previewsBeside, let view = textPreview?.view, let first = view.window?.firstResponder as? NSView else { return false }
        return first.isDescendant(of: view)
    }

    /// Its name on the paper, and that of the PDF it is saved as.
    private var printName: String { document.place?.lastPathComponent ?? document.displayName ?? "Untitled" }

    /// Shows the print window and prints. False if nothing was printed.
    /// `set` changes the job before it runs (the self-test).
    @discardableResult
    func printShown(set: (NSPrintOperation) -> Void = { _ in }) async -> Bool {
        guard let printable, !isPrinting else { return false }
        isPrinting = true
        defer { isPrinting = false }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let page = printable == .preview ? textPreview as? MarkdownPreview : nil
        await page?.startPrinting()
        defer { page?.endPrinting() }
        guard let operation = await printOperation(printable, info), let window, window.attachedSheet == nil else { return false }
        operation.jobTitle = printName
        operation.printPanel.options = [.showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsScaling, .showsPreview]
        set(operation)
        return await PrintRun(operation).run(in: window)
    }

    private func printOperation(_ printable: Printable, _ info: NSPrintInfo) async -> NSPrintOperation? {
        switch printable {
        case .text:
            guard let textView = controller.textView else { return nil }
            info.setMargins(sides: 45, ends: 50)
            let text = await PrintedText.read(textView.string, language: model.language)
            let view = TextPrintView(text, name: printName, tab: textView.tabColumns, numbers: Prefs.lineNumbers,
                                     direction: controller.look.lines, systemLetters: controller.look.systemLetters)
            return NSPrintOperation(view: view, printInfo: info)
        case .preview:
            guard let textPreview, textPreview.isReady else { return nil }
            info.setMargins(sides: 54, ends: 54)
            let webView = (textPreview as? MarkdownPreview)?.webView ?? (textPreview as? HTMLPreview)?.webView
            if let webView {
                let operation = webView.printOperation(with: info)
                // (WebKit prints nothing in a view without a size.)
                operation.view?.frame = NSRect(origin: .zero, size: info.paperSize)
                return operation
            }
            return (textPreview as? RichTextPreview).map { NSPrintOperation(view: $0.printView(for: info), printInfo: info) }
        case .pdf:
            guard let file = document.pdf else { return nil }
            // A note that is typed in prints as it is so far.
            file.commitTyping()
            guard let pages = file.document, let first = pages.page(at: 0) else { return nil }
            // The page has its own margins.
            info.setMargins(sides: 0, ends: 0)
            info.setOrientation(for: TurnedPage(first).size)
            return NSPrintOperation(view: SheetPrintView(pages), printInfo: info)
        case .picture:
            guard let picture = mediaViewer?.picture else { return nil }
            info.setMargins(sides: 36, ends: 36)
            info.setOrientation(for: picture.size)
            return NSPrintOperation(view: SheetPrintView(picture.image, size: picture.size), printInfo: info)
        }
    }
}

private extension NSPrintInfo {
    func setMargins(sides: CGFloat, ends: CGFloat) {
        (leftMargin, rightMargin, topMargin, bottomMargin) = (sides, sides, ends, ends)
    }

    /// The way the paper is turned at first: the person can change it.
    func setOrientation(for size: CGSize) {
        orientation = size.width > size.height ? .landscape : .portrait
    }
}

extension NSPrintInfo {
    /// The paper inside the margins, at full scale.
    var room: CGSize {
        CGSize(width: max(1, paperSize.width - leftMargin - rightMargin), height: max(1, paperSize.height - topMargin - bottomMargin))
    }
}

/// Runs a print job as a sheet of the window, and says when it is over.
private final class PrintRun: NSObject {
    private let operation: NSPrintOperation
    private var done: CheckedContinuation<Bool, Never>?

    init(_ operation: NSPrintOperation) { self.operation = operation }

    func run(in window: NSWindow) async -> Bool {
        await withCheckedContinuation { done in
            self.done = done
            // (WebKit makes its pages in turns of the run loop: `run()` would
            // print empty ones.)
            operation.runModal(for: window, delegate: self, didRun: #selector(didRun(_:success:info:)), contextInfo: nil)
        }
    }

    /// (A web view prints on a thread of its own, and this is called there.)
    @objc private nonisolated func didRun(_ operation: NSPrintOperation, success: Bool, info: UnsafeMutableRawPointer?) {
        Task { @MainActor in finish(success) }
    }

    private func finish(_ success: Bool) {
        done?.resume(returning: success)
        done = nil
    }
}
