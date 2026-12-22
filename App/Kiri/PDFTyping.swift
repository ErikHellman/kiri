import AppKit
import KiriKit
import PDFKit

/// The text of a note or a text box, while it is typed. The annotation has
/// what is typed so far at every moment, so a save, a recovery copy or a tab
/// that goes to another window loses nothing. The undo step is made when the
/// typing ends: one, for all of it. ⌘S ends one too, and the typing goes on
/// in the next. While the person types, ⌘Z is the text view's own.
extension PDFFile {
    final class Typing {
        /// On its page: a new one from the start, one that `replaces`
        /// another from the first change.
        let mark: Mark
        /// The text box it was, as it was.
        let replaces: Mark?
        let isNew: Bool
        let text: String
        let rich: String?
        /// Something was typed, or its look was changed.
        fileprivate(set) var changed = false
        /// A file that was written has what is typed.
        var isWritten = false

        fileprivate init(_ mark: Mark, replaces: Mark?, isNew: Bool, rich: String?) {
            self.mark = mark
            self.replaces = replaces
            self.isNew = isNew
            self.rich = rich
            text = mark.annotation.contents ?? ""
        }

        var isBlank: Bool { PDFFile.isBlank(mark.annotation.contents) }
        /// What is on the page now.
        var shown: Mark { changed ? mark : replaces ?? mark }
    }

    static func isBlank(_ text: String?) -> Bool { text?.allSatisfy(\.isWhitespace) ?? true }

    /// There is text (or no text any more) that has no undo step yet.
    var hasTypedText: Bool { typing.map { $0.changed && !($0.isNew && $0.isBlank) } ?? false }

    /// Starts typing in `mark`; `new` puts it on its page. A text box is
    /// changed as a copy of it (`replacing`), which takes its place.
    func beginTyping(in mark: Mark, replacing old: Mark? = nil, new: Bool = false) {
        endTyping()
        typing = Typing(mark, replaces: old, isNew: new, rich: details(of: mark.annotation, on: mark.page).rich)
        if new {
            touched.insert(ObjectIdentifier(mark.annotation))
            mark.page.addAnnotation(mark.annotation)
            show(changesOf: [mark])
        }
    }

    /// The text is `text` now.
    func typed(_ text: String) {
        change { typing in
            if typing.rich != nil { put(text, rich: nil, in: typing.mark.annotation) } else { typing.mark.annotation.contents = text }
            (typing.mark.annotation as? TextBoxAnnotation)?.fit(on: typing.mark.page)
        }
    }

    /// The text box being typed in gets another size or color.
    func restyleTyped(_ style: TextBoxStyle) {
        change { typing in
            guard let box = typing.mark.annotation as? TextBoxAnnotation else { return }
            box.set(style)
            box.fit(on: typing.mark.page)
        }
    }

    private func change(_ body: (Typing) -> Void) {
        guard let typing else { return }
        if !typing.changed {
            typing.changed = true
            if let old = typing.replaces { swap(old, for: typing.mark) }
            touched.insert(ObjectIdentifier(typing.mark.annotation))
        }
        body(typing)
        typing.isWritten = false
        edited = true
        owner?.typedOnPage()
    }

    /// The typing is over: what was typed becomes an undo step. One that is
    /// left empty goes.
    func endTyping() {
        guard typing != nil else { return }
        finish()
        onTypingEnd?()
    }

    /// A save: what is typed so far is a step, and the typing goes on.
    func commitTyping() {
        guard let typing, typing.changed else { return }
        if typing.isBlank {
            endTyping()
        } else {
            finish()
            let mark = typing.mark
            if mark.annotation is TextBoxAnnotation, let copy = TextBoxAnnotation.copy(of: mark.annotation, PDFDetails(), on: mark.page) {
                self.typing = Typing(Mark(page: mark.page, annotation: copy), replaces: mark, isNew: false, rich: nil)
            } else {
                self.typing = Typing(mark, replaces: nil, isNew: false, rich: nil)
            }
        }
        // The document counts a step when its group ends, which is after
        // this event: after the save, that would be a change again.
        guard let undo = owner?.undoManager else { return }
        while undo.groupingLevel > 0 { undo.endUndoGrouping() }
    }

    private func finish() {
        guard let typing else { return }
        self.typing = nil
        let mark = typing.mark, box = mark.annotation as? TextBoxAnnotation
        let what = box == nil ? "Note" : "Text Box"
        if typing.isNew {
            if typing.isBlank {
                mark.page.removeAnnotation(mark.annotation)
                show(changesOf: [mark])
            } else {
                changed([mark], count: 1, named: "Add \(what)", undo: { $0.remove([mark], named: "Add \(what)") })
                Telemetry.track("pdf_annotate", ["tool": (box == nil ? AnnotationTool.note : .text).rawValue])
            }
            if typing.changed { owner?.typedOnPage() }
            return
        }
        guard typing.changed else { return }
        if let old = typing.replaces {
            if typing.isBlank {
                swap(mark, for: old)
                remove([old], named: "Delete \(what)")
            } else if let box, box.contents == typing.text, let before = old.annotation as? TextBoxAnnotation, before.style == box.style {
                swap(mark, for: old)
                show(changesOf: [old])
            } else {
                changed([old, mark], count: 0, named: "Edit \(what)", undo: { $0.replace(mark, with: old, named: "Edit \(what)") })
            }
            return
        }
        // A note's text, or that of the note on a mark. From here the change
        // is made again, as a step, from the text as it was.
        let text = mark.annotation.contents ?? ""
        put(typing.text, rich: typing.rich, in: mark.annotation)
        if text == typing.text {
            show(changesOf: [mark])
        } else if Self.isBlank(text) {
            if mark.annotation.type == "Text" {
                remove([mark] + replies(to: mark), named: "Delete Note")
            } else {
                setText(mark, to: nil, rich: nil, named: "Delete Note")
            }
        } else {
            let first = Self.isBlank(typing.text)
            setText(mark, to: text, rich: nil, named: first ? "Add Note" : "Edit Note")
            if first { Telemetry.track("pdf_annotate", ["tool": AnnotationTool.note.rawValue]) }
        }
    }

    /// The answers to a note, which go with it.
    func replies(to mark: Mark) -> [Mark] {
        guard mark.annotation.type == "Text", !details(of: mark.annotation, on: mark.page).replies.isEmpty else { return [] }
        let place = mark.annotation.bounds
        return mark.page.annotations.filter { annotation in
            annotation !== mark.annotation && annotation.type == "Text" && details(of: annotation, on: mark.page).isReply
                && annotation.bounds.intersects(place.insetBy(dx: -2, dy: -2))
        }.map { Mark(page: mark.page, annotation: $0) }
    }

    /// The document is read again, and this one goes.
    func dropTyping() {
        guard typing != nil else { return }
        typing = nil
        onTypingEnd?()
    }
}
