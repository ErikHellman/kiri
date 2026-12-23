import AppKit
import KiriKit

/// What the status bar says of a file that shows in hex.
struct HexStatus: Equatable {
    /// The byte the caret is on, or where the selection starts.
    var offset: Int
    /// How many bytes are selected.
    var selected: Int
    var size: Int
    var isEditing: Bool

    /// "0x1F0 (496)", or "0x1F0 (496), 16 selected".
    var position: String {
        let place = "\(HexText.offset(offset)) (\(offset))"
        return selected == 0 ? place : "\(place), \(selected.formatted()) selected"
    }

    /// "Read-only · 2.4 MB".
    var state: String {
        [isEditing ? "Overwrite" : "Read-only", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)]
            .joined(separator: " · ")
    }
}

/// The hex view of one tab (`KiriDocument.hex`): made when the document
/// goes to hex and gone when it goes back.
final class HexViewer {
    let view: HexView
    private(set) weak var document: KiriDocument?
    private weak var model: EditorModel?

    init(document: KiriDocument, file: HexFile, model: EditorModel) {
        self.document = document
        self.model = model
        view = HexView(file: file)
        view.model = model
        view.document = document
        model.hex = self
        document.hexViewer = self
        publish()
        if let range = document.takeHexTarget() { view.select(range) }
    }

    /// The tab is going, or shows something else.
    func stop() {
        if model?.hex === self {
            model?.hex = nil
            model?.hexStatus = nil
            // A search of these bytes, and its matches, end with it.
            model?.find.hexGone()
        }
        if document?.hexViewer === self { document?.hexViewer = nil }
    }

    /// The file was saved, or read again.
    func show(_ file: HexFile) {
        view.replaceFile(file)
        publish()
        model?.find.hexEdited()
    }

    func publish() {
        guard let model, let document else { return }
        let selection = view.selectedBytes
        let status = HexStatus(offset: selection.lowerBound, selected: selection.count, size: view.file.size, isEditing: document.canEditHex)
        if model.hexStatus != status { model.hexStatus = status }
    }
}
