import AppKit
import KiriKit

/// The content of the editor's text for TextKit 2, without the folded lines:
/// the layout asks it for the paragraphs, and it jumps over those that don't
/// show. The text, its offsets and the selection keep all of them.
///
/// (A delegate can leave paragraphs out too, but it is asked about each
/// hidden one: a fold of 100,000 lines then takes some 300 ms, not 4.)
nonisolated final class FoldingContentStorage: NSTextContentStorage {
    /// Whose folded lines to leave out. TextKit lays out on the main thread.
    @MainActor weak var folding: EditorFolding?

    override func enumerateTextElements(from location: (any NSTextLocation)?, options: NSTextContentManager.EnumerationOptions = [],
                                        using block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        let folded = MainActor.assumeIsolated { folding?.hiding }
        guard let folded else { return super.enumerateTextElements(from: location, options: options, using: block) }
        return options.contains(.reverse) ? enumerateUp(from: location, options, folded, block)
            : enumerateDown(from: location, options, folded, block)
    }

    private var start: any NSTextLocation { documentRange.location }
    private func place(of location: any NSTextLocation) -> Int { offset(from: start, to: location) }

    /// Each turn goes on from the end of a hidden part, so it always ends.
    private func enumerateDown(from location: (any NSTextLocation)?, _ options: NSTextContentManager.EnumerationOptions,
                               _ folded: FoldedText, _ block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        var from = location.map(place(of:)) ?? 0
        let end = documentRange.endLocation, length = place(of: end)
        while true {
            let part = folded.nextHiddenPart(from: from)
            if let part, part.contains(from) {
                from = part.upperBound
                if from >= length { return end }
                continue
            }
            var reachesPart = false
            let edge = super.enumerateTextElements(from: self.location(start, offsetBy: from), options: options) { element in
                if let part, let range = element.elementRange, self.place(of: range.location) >= part.lowerBound {
                    reachesPart = true
                    return false
                }
                return block(element)
            }
            guard reachesPart, let part else { return edge }
            from = part.upperBound
            if from >= length { return end }
        }
    }

    /// Up, TextKit starts with the paragraph before the one that has the
    /// location. Each turn goes on from the start of a hidden part.
    private func enumerateUp(from location: (any NSTextLocation)?, _ options: NSTextContentManager.EnumerationOptions,
                             _ folded: FoldedText, _ block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        var from = place(of: location ?? documentRange.endLocation)
        while true {
            let part = folded.previousHiddenPart(from: from)
            if let part, from <= part.upperBound {
                from = part.lowerBound
                continue
            }
            var reachesPart = false
            let edge = super.enumerateTextElements(from: self.location(start, offsetBy: from), options: options) { element in
                if let part, let range = element.elementRange, self.place(of: range.location) < part.upperBound {
                    reachesPart = true
                    return false
                }
                return block(element)
            }
            guard reachesPart, let part else { return edge }
            from = part.lowerBound
        }
    }
}

extension KiriTextView {
    /// On TextKit 2, with a storage that can leave out folded lines.
    static func folding() -> KiriTextView {
        let storage = FoldingContentStorage(), manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        storage.primaryTextLayoutManager = manager
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        manager.textContainer = container
        let view = KiriTextView(frame: .zero, textContainer: container)
        view.foldingStorage = storage
        return view
    }

    /// The lines in `parts` came or went: they are laid out again when they
    /// show. (An attribute edit would do that too, but after one of all the
    /// text, TextKit needs seconds to find a place in it again.)
    func foldsChanged(in parts: [Range<Int>]) {
        guard !parts.isEmpty, let tlm = textLayoutManager else { return }
        let document = tlm.documentRange, length = textStorage?.length ?? 0
        if parts.count > Self.partsLaidOutAlone {
            tlm.invalidateLayout(for: document)
        } else {
            for part in parts {
                // (An edit since may have made the text shorter.)
                guard let start = tlm.location(document.location, offsetBy: min(part.lowerBound, length)),
                      let end = tlm.location(document.location, offsetBy: min(part.upperBound, length)),
                      let range = NSTextRange(location: start, end: end) else { continue }
                tlm.invalidateLayout(for: range)
            }
        }
        needsLayout = true
    }

    /// With more parts, all of the text is cheaper.
    private static let partsLaidOutAlone = 100
}
