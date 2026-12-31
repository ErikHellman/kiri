import Foundation
@testable import KiriKit
import Testing

struct SyntaxRunTests {
    @Test func coverTheWholeRange() {
        #expect(SyntaxRun.runs(of: [], in: 3..<9) == [SyntaxRun(3..<9)])
        #expect(SyntaxRun.runs(of: [], in: 4..<4).isEmpty)
        let runs = SyntaxRun.runs(of: [SyntaxSpan(5..<7, .string)], in: 3..<9)
        #expect(runs == [SyntaxRun(3..<5), SyntaxRun(5..<7, color: .string), SyntaxRun(7..<9)])
    }

    @Test func theInnermostSpanGivesTheColorAndKeepsTheFace() {
        let runs = SyntaxRun.runs(of: [SyntaxSpan(0..<10, .heading), SyntaxSpan(4..<6, .code)], in: 0..<10)
        #expect(runs == [SyntaxRun(0..<4, color: .heading, face: .heading), SyntaxRun(4..<6, color: .code, face: .heading),
                         SyntaxRun(6..<10, color: .heading, face: .heading)])
    }

    @Test func spansThatGoOnOutsideAreCut() {
        let spans = [SyntaxSpan(0..<100, .comment), SyntaxSpan(18..<40, .link)]
        #expect(SyntaxRun.runs(of: spans, in: 10..<20) == [SyntaxRun(10..<18, color: .comment), SyntaxRun(18..<20, color: .link)])
        #expect(SyntaxRun.runs(of: [SyntaxSpan(0..<5, .link)], in: 10..<12) == [SyntaxRun(10..<12)])
    }

    @Test func aHeadingGivesItsLevelToItsWholeLine() {
        let runs = SyntaxRun.runs(of: [SyntaxSpan(0..<1, .escape), SyntaxSpan(2..<9, .heading), SyntaxSpan(4..<5, .punctuation, isMark: true)],
                                  headings: [HeadingSpan(0..<9, level: 2)], in: 0..<12)
        #expect(runs == [SyntaxRun(0..<1, color: .escape, level: 2), SyntaxRun(1..<2, level: 2),
                         SyntaxRun(2..<4, color: .heading, face: .heading, level: 2), SyntaxRun(4..<5, color: .punctuation, level: 2),
                         SyntaxRun(5..<9, color: .heading, face: .heading, level: 2), SyntaxRun(9..<12)])
        // A part of it, and the levels that are no larger.
        #expect(SyntaxRun.runs(of: [], headings: [HeadingSpan(0..<9, level: 1)], in: 5..<12) == [SyntaxRun(5..<9, level: 1), SyntaxRun(9..<12)])
        #expect(SyntaxRun.runs(of: [], headings: [HeadingSpan(0..<9, level: 4)], in: 0..<9) == [SyntaxRun(0..<9)])
        #expect((0...6).map(SyntaxRun.scale(ofLevel:)) == [1, 1.5, 1.3, 1.15, 1, 1, 1])
    }

    @Test func charactersFollowAnEdit() {
        func after(_ old: Range<Int>, _ newLength: Int) -> IndexSet {
            var set = IndexSet(integersIn: 0..<10)
            set.insert(integersIn: 20..<30)
            set.follow(old: old, newLength: newLength)
            return set
        }
        // Typed in between, inside and at the start of what is in it.
        #expect(after(15..<15, 2) == IndexSet(integersIn: 0..<10).union(IndexSet(integersIn: 22..<32)))
        #expect(after(5..<5, 1) == IndexSet(integersIn: 0..<5).union(IndexSet(integersIn: 6..<11)).union(IndexSet(integersIn: 21..<31)))
        #expect(after(0..<0, 3) == IndexSet(integersIn: 3..<13).union(IndexSet(integersIn: 23..<33)))
        // Deleted, and replaced by less and by more.
        #expect(after(5..<25, 0) == IndexSet(integersIn: 0..<10))
        #expect(after(8..<22, 1) == IndexSet(integersIn: 0..<8).union(IndexSet(integersIn: 9..<17)))
        #expect(after(28..<30, 5) == IndexSet(integersIn: 0..<10).union(IndexSet(integersIn: 20..<28)))
    }
}
