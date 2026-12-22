import Foundation
import KiriKit
import Testing

struct PageMarksTests {
    @Test func everyMarkCanBeSeenOnAWhitePage() {
        for color in MarkColor.allCases {
            // Black text through a highlight, and a line against the paper.
            #expect(Honey.contrast(0x000000, color.value(for: .highlight)) >= 12, "\(color)")
            #expect(Honey.contrast(0xFFFFFF, color.value(for: .underline)) >= 3, "\(color)")
            #expect(color.value(for: .underline) == color.value(for: .strikethrough))
        }
        #expect(Set(MarkColor.allCases.map { $0.value(for: .highlight) }).count == 5)
    }

    @Test func aColorInAFileIsFoundAmongTheFive() {
        #expect(MarkColor(red: 1, green: 224.0 / 255, blue: 102.0 / 255) == .yellow)
        #expect(MarkColor(red: 0.1216, green: 0.4353, blue: 0.7686) == .blue)
        #expect(MarkColor(red: 1, green: 0, blue: 0) == nil)
    }

    @Test func kindsAndSubtypes() {
        for kind in MarkKind.allCases { #expect(MarkKind(subtype: kind.subtype) == kind) }
        #expect(MarkKind(subtype: "Squiggly") == nil)
        #expect(MediaText.annotations(1) == "1 annotation")
        #expect(MediaText.annotations(14) == "14 annotations")
    }

    @Test func cornersFollowTheText() {
        let rect = CGRect(x: 10, y: 20, width: 100, height: 12)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        #expect(MarkCorners.points(rect, turn: 0) == [p(10, 32), p(110, 32), p(10, 20), p(110, 20)])
        #expect(MarkCorners.points(rect, turn: 90) == [p(10, 20), p(10, 32), p(110, 20), p(110, 32)])
        #expect(MarkCorners.points(rect, turn: 180) == [p(110, 20), p(10, 20), p(110, 32), p(10, 32)])
        #expect(MarkCorners.points(rect, turn: 270) == [p(110, 32), p(110, 20), p(10, 32), p(10, 20)])
        // Turned back, they are always top left, top right, bottom left,
        // bottom right.
        for turn in [0, 90, 180, 270] {
            let angle = -Double(turn) * .pi / 180
            let seen = MarkCorners.points(rect, turn: turn).map { q in
                p(Double(q.x) * cos(angle) - Double(q.y) * sin(angle), Double(q.x) * sin(angle) + Double(q.y) * cos(angle))
            }
            #expect(seen[0].x < seen[1].x && seen[2].x < seen[3].x && seen[0].y > seen[2].y && seen[1].y > seen[3].y, "\(turn)")
        }
    }

    @Test func howALineLies() {
        func turn(_ x: Double, _ y: Double, _ rotation: Int = 0) -> Int {
            MarkCorners.turn(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50 + x, y: 50 + y), rotation: rotation)
        }
        #expect(turn(100, 1) == 0)
        #expect(turn(1, 100) == 90)
        #expect(turn(-1, -100) == 270)
        // Lying down on a page that is turned.
        #expect(turn(100, 0, 90) == 0)
        #expect(turn(0, 100, 90) == 90)
        // From right to left: another script, or upside down.
        #expect(turn(-100, 0) == 0)
        #expect(turn(-100, 0, 180) == 180)
        // One character lies as the page does.
        #expect(turn(0, 0, 270) == 270)
        #expect(turn(0, 0, -90) == 270)
    }

    @Test func whatIsLeftAlone() {
        func limit(_ size: Int = 1000, encrypted: Bool = false, commenting: Bool = true, signed: Bool = false) -> AnnotationLimit? {
            .limit(size: size, encrypted: encrypted, allowsCommenting: commenting, signed: signed)
        }
        #expect(limit() == nil)
        #expect(limit(256 << 20) == nil)
        #expect(limit((256 << 20) + 1) == .tooLarge)
        #expect(limit(encrypted: true) == .encrypted)
        #expect(limit(encrypted: true, commenting: false) == .restricted)
        #expect(limit(signed: true) == .signed)
        // A copy never gets around a protection.
        #expect(limit(encrypted: true, signed: true) == .encrypted)
        #expect(AnnotationLimit.allCases.filter(\.offersCopy) == [.signed])
    }

    @Test func aSignatureIsOneWhileItsBytesAreWhereItSays() {
        let file = Data("%PDF-1.7 before /Contents <30820a> after".utf8)
        let from = 26, to = 34
        #expect(PDFSignature.covers([0, from, to, file.count - to], file))
        #expect(PDFSignature.covers([0, from - 1, to + 1, 3], file))
        // Written anew: something else is there, or nothing.
        #expect(!PDFSignature.covers([0, 5, 12, 10], file))
        #expect(!PDFSignature.covers([0, 500, 900, 10], file))
        // No sense in it: left alone.
        #expect(PDFSignature.covers([], file))
        #expect(PDFSignature.covers([0, -4, 5, 5], file))
        // A slice counts from its own start.
        #expect(PDFSignature.covers([0, from, to, 4], (Data("xx".utf8) + file).dropFirst(2)))
    }

    @Test func aWrittenFileIsComparedPageByPage() {
        let rect = CGRect(x: 10, y: 10, width: 50, height: 12)
        let mark = AnnotationPrint(subtype: "Highlight", rect: rect, color: [1, 0.88, 0.4])
        let rounded = AnnotationPrint(subtype: "Highlight", rect: rect.offsetBy(dx: 0.004, dy: -0.004), color: [1, 0.8784, 0.4])
        let other = AnnotationPrint(subtype: "Square", rect: rect)
        #expect(AnnotationPrint.firstDifference([[mark, other], []], [[other, rounded], []]) == nil)
        #expect(AnnotationPrint.firstDifference([[mark], [mark]], [[mark], []]) == 1)
        #expect(AnnotationPrint.firstDifference([[mark]], [[mark], []]) == 1)
        #expect(!AnnotationPrint.agree([mark, mark], [mark, other]))
        #expect(!AnnotationPrint.agree([mark], [AnnotationPrint(subtype: "Highlight", rect: rect, color: [0, 0, 1])]))
        #expect(!AnnotationPrint.agree([mark], [AnnotationPrint(subtype: "Highlight", rect: rect.offsetBy(dx: 9, dy: 0))]))
        // A color that isn't known isn't a difference, nor is a rect
        // written from its other corner.
        #expect(AnnotationPrint.agree([mark], [AnnotationPrint(subtype: "Highlight", rect: CGRect(x: 60, y: 22, width: -50, height: -12))]))
    }
}
