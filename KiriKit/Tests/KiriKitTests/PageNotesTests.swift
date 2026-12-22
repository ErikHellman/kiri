import Foundation
import KiriKit
import Testing

struct PageNotesTests {
    @Test func textCanBeReadOnAWhitePage() {
        for color in MarkColor.allCases {
            #expect(Honey.contrast(0xFFFFFF, color.value(with: .text)) >= 5.5, "\(color)")
            #expect(color.value(with: .note) == color.value(for: .highlight))
            let value = color.value(with: .text)
            let parts = [16, 8, 0].map { Double((value >> UInt32($0)) & 0xFF) / 255 }
            #expect(MarkColor(red: parts[0], green: parts[1], blue: parts[2]) == color)
        }
        for kind in MarkKind.allCases { #expect(AnnotationTool(kind).mark == kind && AnnotationTool(kind).name == kind.name) }
        #expect(AnnotationTool.note.mark == nil && AnnotationTool.text.mark == nil)
    }

    @Test func aStyleInTheFile() {
        let style = TextBoxStyle(size: 14, color: [0.1, 0.372549, 1])
        #expect(style.appearance == "0.1 0.373 1 rg /Helvetica 14 Tf")
        #expect(TextBoxStyle(appearance: style.appearance) == TextBoxStyle(size: 14, color: [0.1, 0.373, 1]))
        #expect(TextBoxStyle(appearance: "/Helv 12.5 Tf 0 g") == TextBoxStyle(size: 12.5, color: [0, 0, 0]))
        #expect(TextBoxStyle(appearance: "1 0 0 rg /TiRo 9 Tf") == TextBoxStyle(font: "Times-Roman", size: 9, color: [1, 0, 0]))
        #expect(TextBoxStyle(appearance: "0 1 1 0 k /Cour 9 Tf")?.color == [1, 0, 0])
        #expect(TextBoxStyle(appearance: "/Helv 0 Tf 0 g") == nil)
        #expect(TextBoxStyle(appearance: "") == nil)
        #expect(TextBoxStyle(appearance: "rg Tf / g") == nil)
    }

    @Test func formattingThatWouldBeLost() {
        func body(_ inner: String) -> String { "<?xml version=\"1.0\"?><body xmlns=\"http://www.w3.org/1999/xhtml\" style=\"font-size:12pt\">\(inner)</body>" }
        #expect(AnnotationRichText.isPlain(body("<p>Just text</p>")))
        #expect(AnnotationRichText.isPlain(body("<p dir=\"ltr\"><span style=\"color:#ff0000\">All of it</span></p>")))
        #expect(!AnnotationRichText.isPlain(body("<p>Some <span style=\"font-weight:bold\">bold</span></p>")))
        #expect(!AnnotationRichText.isPlain(body("<p><span>a</span><span>b</span></p>")))
        #expect(!AnnotationRichText.isPlain(body("<p>Some <b>bold</b></p>")))
        #expect(!AnnotationRichText.isPlain("<p"))
    }

    @Test(arguments: [0, 90, 180, 270, -90, 450]) func placesOnATurnedPage(rotation: Int) {
        let page = TurnedPage(box: CGRect(x: 40, y: 60, width: 300, height: 400), rotation: rotation)
        let point = CGPoint(x: 100, y: 200)
        #expect(page.page(page.shown(point)) == point)
        let rect = CGRect(x: 50, y: 70, width: 80, height: 20)
        #expect(page.page(page.shown(rect)) == rect)
        #expect(page.shown(rect).width == (page.rotation % 180 == 0 ? 80 : 20))
        #expect(page.shown(page.box) == CGRect(origin: .zero, size: page.size))
        #expect(page.kept(CGRect(x: -10, y: 1000, width: 50, height: 30)) == CGRect(x: 0, y: page.size.height - 30, width: 50, height: 30))
    }

    /// Turned clockwise by 90, a page's top left corner shows at the top right.
    @Test func aQuarterTurn() {
        let page = TurnedPage(box: CGRect(x: 0, y: 0, width: 300, height: 400), rotation: 90)
        #expect(page.shown(CGPoint(x: 0, y: 400)) == CGPoint(x: 400, y: 300))
        #expect(page.shown(CGPoint(x: 0, y: 0)) == CGPoint(x: 0, y: 300))
    }

    @Test func whereANewTextBoxGoes() {
        let page = TurnedPage(box: CGRect(x: 0, y: 0, width: 400, height: 500), rotation: 0)
        let click = CGPoint(x: 100, y: 300)
        let new = TextBoxPlace.new(from: click, to: click, lineHeight: 16, on: page)
        #expect(new.corner == CGPoint(x: 97, y: 311) && new.width == TextBoxPlace.usualWidth)
        #expect(TextBoxPlace.new(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 300, y: 300), lineHeight: 16, on: page).width == 103)
        let edge = TextBoxPlace.new(from: CGPoint(x: 395, y: 300), to: CGPoint(x: 395, y: 300), lineHeight: 16, on: page)
        #expect(edge.corner.x == 320 && edge.width == 80)
        let back = TextBoxPlace.new(from: CGPoint(x: 250, y: 300), to: CGPoint(x: 120, y: 290), lineHeight: 16, on: page)
        #expect(back.corner == CGPoint(x: 120, y: 300) && back.width == 130)
        let out = TextBoxPlace.new(from: CGPoint(x: 250, y: 300), to: CGPoint(x: 900, y: 290), lineHeight: 16, on: page)
        #expect(out.width == 150)
    }

    @Test func aTextBoxStaysOnItsPage() {
        let page = TurnedPage(box: CGRect(x: 0, y: 0, width: 400, height: 500), rotation: 0)
        #expect(TextBoxPlace.frame(corner: CGPoint(x: 10, y: 100), width: 100, height: 40, on: page) == CGRect(x: 10, y: 60, width: 100, height: 40))
        // At the bottom it grows up.
        #expect(TextBoxPlace.frame(corner: CGPoint(x: 10, y: 30), width: 100, height: 40, on: page) == CGRect(x: 10, y: 0, width: 100, height: 40))
        let frame = CGRect(x: 100, y: 60, width: 100, height: 40)
        #expect(TextBoxPlace.pulled(frame, leftSide: false, to: 900, on: page).maxX == 400)
        #expect(TextBoxPlace.pulled(frame, leftSide: false, to: 0, on: page).width == 40)
        #expect(TextBoxPlace.pulled(frame, leftSide: true, to: -9, on: page) == CGRect(x: 0, y: 60, width: 200, height: 40))
        #expect(TextBoxPlace.pulled(frame, leftSide: true, to: 300, on: page) == CGRect(x: 160, y: 60, width: 40, height: 40))
    }

    @Test func whereACardGoes() {
        let room = CGRect(x: 12, y: 50, width: 600, height: 400), size = CGSize(width: 260, height: 120)
        func origin(_ x: Double, _ y: Double) -> CGPoint { NoteCardPlace.origin(size: size, beside: CGRect(x: x, y: y, width: 24, height: 24), in: room) }
        #expect(origin(100, 100) == CGPoint(x: 132, y: 100))
        #expect(origin(500, 100) == CGPoint(x: 232, y: 100))
        #expect(origin(100, 440) == CGPoint(x: 132, y: 330))
        #expect(origin(100, 0) == CGPoint(x: 132, y: 50))
        // No room on either side: below it, or above.
        let narrow = CGRect(x: 0, y: 0, width: 300, height: 400)
        let below = NoteCardPlace.origin(size: size, beside: CGRect(x: 140, y: 100, width: 24, height: 24), in: narrow)
        #expect(below == CGPoint(x: 40, y: 132))
        #expect(NoteCardPlace.origin(size: size, beside: CGRect(x: 140, y: 300, width: 24, height: 24), in: narrow).y == 172)
    }

    @Test func aSavedFileNeedsTheVeryText() {
        let rect = CGRect(x: 0, y: 0, width: 24, height: 24)
        func one(_ text: String?) -> [AnnotationPrint] { [AnnotationPrint(subtype: "Text", rect: rect, text: text)] }
        #expect(AnnotationPrint.agree(one("Räksmörgås 😀\nb"), one("Räksmörgås 😀\rb")))
        #expect(AnnotationPrint.agree(one(nil), one("")))
        #expect(!AnnotationPrint.agree(one("a"), one("b")))
        #expect(!AnnotationPrint.agree(one("a"), one(nil)))
    }
}
