import Foundation
import Testing
@testable import KiriKit

@Suite struct FilePositionTests {
    let text = "first\nsecond line\n\nfourth"

    @Test func aSelectionIsKeptAsLinesAndColumns() {
        let index = LineIndex(text)
        // "line" on the second line.
        let position = FilePosition(selection: 13..<17, topLine: 1, in: index)
        #expect(position.start == FilePosition.Point(line: 1, column: 7))
        #expect(position.end == FilePosition.Point(line: 1, column: 11))
        #expect(position.selection(in: index) == 13..<17)
        #expect(position.topOffset(in: index) == 6)
    }

    @Test func aCaretIsAnEmptySelection() {
        let index = LineIndex(text)
        let position = FilePosition(selection: 20..<20, topLine: 0, in: index)
        #expect(position.start == position.end)
        #expect(position.selection(in: index) == 20..<20)
    }

    @Test func aFileThatShrankKeepsThePositionInsideIt() {
        let position = FilePosition(start: .init(line: 3, column: 4), end: .init(line: 9, column: 2), topLine: 8)
        let index = LineIndex("one\ntwo")
        // Line 3 is gone: the end of the text.
        #expect(position.selection(in: index) == 7..<7)
        #expect(position.topOffset(in: index) == 4)
        // A column past its line's end is the end of that line.
        let long = FilePosition(start: .init(line: 0, column: 40), end: .init(line: 0, column: 40))
        #expect(long.selection(in: index) == 3..<3)
    }

    @Test func anEditAfterThePositionLeavesItWhereItWas() {
        let before = LineIndex(text)
        let position = FilePosition(selection: 13..<17, topLine: 1, in: before)
        let after = LineIndex(text + "\nmore\nlines")
        #expect(position.selection(in: after) == 13..<17)
    }

    @Test func theHeadOfTheFileIsTop() {
        let index = LineIndex(text)
        #expect(FilePosition(selection: 0..<0, topLine: 0, in: index).isTop)
        #expect(!FilePosition(selection: 0..<0, topLine: 0, topDelta: 3, in: index).isTop)
        #expect(FilePosition(selection: 5..<5, topLine: 0, in: index).scrolledToTop)
        #expect(!FilePosition(selection: 0..<0, topLine: 2, in: index).scrolledToTop)
    }

    @Test func theStoreKeepsAPositionPerPath() {
        var store = FilePositionStore()
        let a = FilePosition(start: .init(line: 4, column: 1), end: .init(line: 4, column: 1), topLine: 2)
        let first = store.set(a, for: "/a.txt")
        let again = store.set(a, for: "/a.txt")
        #expect(first)
        #expect(!again)
        #expect(store.position(for: "/a.txt") == a)
        #expect(store.position(for: "/b.txt") == nil)
        // The head of the file needs no keeping.
        let forgot = store.set(.top, for: "/a.txt")
        #expect(forgot)
        #expect(store.position(for: "/a.txt") == nil)
        #expect(store.count == 0)
    }

    @Test func theStoreForgetsThePositionsUsedLongestAgo() {
        var store = FilePositionStore(limit: 3)
        func at(_ line: Int) -> FilePosition { FilePosition(start: .init(line: line, column: 0), end: .init(line: line, column: 0)) }
        store.set(at(1), for: "/1")
        store.set(at(2), for: "/2")
        store.set(at(3), for: "/3")
        // Used again: the newest now.
        store.set(at(1), for: "/1")
        store.set(at(4), for: "/4")
        #expect(store.count == 3)
        #expect(store.position(for: "/2") == nil)
        #expect(store.position(for: "/1") == at(1))
        #expect(store.position(for: "/4") == at(4))
    }

    @Test func theStoreComesBackAsSaved() {
        var store = FilePositionStore()
        let a = FilePosition(start: .init(line: 4, column: 1), end: .init(line: 6, column: 0), topLine: 2, topDelta: 7.5,
                             scrollX: 30)
        store.set(a, for: "/a.txt")
        let back = FilePositionStore.decoded(store.encoded())
        #expect(back.position(for: "/a.txt") == a)
        #expect(FilePositionStore.decoded(Data("nonsense".utf8)).count == 0)
        #expect(FilePositionStore.decoded(nil).count == 0)
    }

    @Test func theStoreKeepsAPDFsPage() throws {
        var store = FilePositionStore(limit: 2)
        let page = PagePosition(page: 11, x: -4, y: 320.5, zoom: 1.5)
        let first = store.set(page: page, for: "/a.pdf")
        let again = store.set(page: page, for: "/a.pdf")
        #expect(first && !again)
        #expect(store.page(for: "/a.pdf") == page)
        #expect(FilePositionStore.decoded(store.encoded()).page(for: "/a.pdf") == page)
        // How a PDF opens by itself needs no keeping; another zoom of the first page does.
        #expect(PagePosition(page: 0, y: -12).isStart && !PagePosition(page: 0, zoom: 1).isStart)
        let forgot = store.set(page: PagePosition(page: 0), for: "/a.pdf")
        #expect(forgot && store.count == 0)
        // It counts among the others, and a file that is text now has a text's position.
        store.set(page: page, for: "/a.pdf")
        let text = FilePosition(start: .init(line: 4, column: 1), end: .init(line: 4, column: 1))
        store.set(text, for: "/a.pdf")
        #expect(store.page(for: "/a.pdf") == nil && store.position(for: "/a.pdf") == text)
        store.set(page: page, for: "/b.pdf")
        store.set(page: page, for: "/c.pdf")
        #expect(store.count == 2 && store.position(for: "/a.pdf") == nil)
        // What an earlier Kiri saved, without pages, still reads.
        let old = #"{"entries":{"/x":{"position":{"start":{"line":1,"column":0},"end":{"line":1,"column":0},"topLine":0,"topDelta":0,"scrollX":0},"stamp":1}},"clock":1,"limit":500}"#
        let read = FilePositionStore.decoded(Data(old.utf8))
        #expect(read.position(for: "/x")?.start.line == 1 && read.page(for: "/x") == nil)
    }

    // MARK: The direction of the text

    @Test func aChosenDirectionIsKeptAlsoAtTheHeadOfTheFile() {
        var store = FilePositionStore()
        var position = FilePosition.top
        position.direction = .rightToLeft
        #expect(!position.isTop)
        #expect(position.scrolledToTop)
        let changed = store.set(position, for: "/a.txt")
        #expect(changed)
        #expect(FilePositionStore.decoded(store.encoded()).position(for: "/a.txt")?.direction == .rightToLeft)
        // Automatic again: nothing to keep.
        position.direction = .automatic
        #expect(position.isTop)
        store.set(position, for: "/a.txt")
        #expect(store.count == 0)
    }

    /// Automatic leaves the data as an older Kiri writes it.
    @Test func automaticIsNotWritten() throws {
        let json = String(decoding: try JSONEncoder().encode(FilePosition(start: .init(line: 1, column: 0), end: .init(line: 1, column: 0))), as: UTF8.self)
        #expect(!json.contains("direction"))
    }

    @Test func dataOfAnOlderKiriIsRead() throws {
        let old = Data(#"{"entries":{"/a":{"position":{"start":{"line":4,"column":1},"end":{"line":4,"column":1},"topLine":2,"topDelta":0,"scrollX":0},"stamp":1}},"clock":1,"limit":500}"#.utf8)
        let position = try #require(FilePositionStore.decoded(old).position(for: "/a"))
        #expect(position.start.line == 4)
        #expect(position.direction == .automatic)
    }

    /// One unknown word must not lose the places of all files.
    @Test func aDirectionOfANewerKiriIsAutomatic() throws {
        let new = Data(#"{"entries":{"/a":{"position":{"start":{"line":4,"column":1},"end":{"line":4,"column":1},"topLine":2,"topDelta":0,"scrollX":0,"directionName":"topToBottom"},"stamp":1}},"clock":1,"limit":500}"#.utf8)
        let position = try #require(FilePositionStore.decoded(new).position(for: "/a"))
        #expect(position.direction == .automatic)
        #expect(position.topLine == 2)
    }

    /// What an older Kiri knows of a position reads the new data.
    @Test func anOlderKiriReadsTheNewData() throws {
        struct OldPosition: Codable { var start, end: FilePosition.Point, topLine: Int, topDelta, scrollX: Double }
        var position = FilePosition(start: .init(line: 4, column: 1), end: .init(line: 4, column: 1), topLine: 2)
        position.direction = .rightToLeft
        #expect(try JSONDecoder().decode(OldPosition.self, from: JSONEncoder().encode(position)).topLine == 2)
    }
}
