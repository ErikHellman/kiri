import Foundation
import Testing
@testable import KiriKit

/// `PageSearch`: finding text in a PDF, page by page.
@Suite struct PageSearchTests {
    @Test func placesAreInOrderThroughTheFile() {
        let place = PageOffset.pack(page: 8999, offset: 12_345)
        #expect(PageOffset.page(of: place) == 8999 && PageOffset.offset(of: place) == 12_345)
        #expect(PageOffset.pack(page: 1, offset: 4_000_000) < PageOffset.pack(page: 2, offset: 0))
        let range = PageOffset.pack(page: 3, range: 5..<9)
        #expect(range.count == 4 && PageOffset.page(of: range.upperBound) == 3)
    }

    @Test func matchesArePlacesInTheFile() throws {
        let search = try PageSearch("pear")
        let found = try #require(search.matches(onPage: 2, in: "A pear and a Pear."))
        #expect(found.ranges == [PageOffset.pack(page: 2, range: 2..<6), PageOffset.pack(page: 2, range: 13..<17)])
        // The next match is the next page's, and around the end the first.
        let all = found.ranges + (search.matches(onPage: 5, in: "pear")?.ranges ?? [])
        let next = TextSearch.step(from: 1, selection: all[1], forward: true, in: all)
        #expect(next == 2)
        #expect(TextSearch.step(from: 2, selection: all[2], forward: true, in: all) == 0)
        #expect(search.matches(onPage: 0, in: "pear", isCancelled: { true }) == nil)
        #expect(search.matches(onPage: 0, in: "pear pear pear", limit: 2)?.truncated == true)
    }

    @Test func plainTextGoesOnOverALineBreak() throws {
        let text = "the quick\nbrown fox\r\njumps 🦊\nover"
        #expect(try PageSearch("quick brown").matches(onPage: 0, in: text)?.ranges == [4..<15])
        // A selection over two lines finds itself.
        #expect(try PageSearch("quick\nbrown").matches(onPage: 0, in: text)?.ranges == [4..<15])
        // Offsets stay as they are after an emoji and a two-unit line break.
        let over = (text as NSString).range(of: "over").location
        #expect(try PageSearch("over").matches(onPage: 0, in: text)?.ranges == [over..<over + 4])
        // A regular expression sees the lines.
        let lines = SearchOptions(regularExpression: true)
        #expect(try PageSearch("^brown", options: lines).matches(onPage: 0, in: text)?.ranges == [10..<15])
        #expect(try PageSearch("quick brown", options: lines).matches(onPage: 0, in: text)?.ranges.isEmpty == true)
    }

    @Test func thePageThatShowsIsSearchedFirst() {
        #expect(PageSearch.order(from: 2, count: 5) == [2, 3, 4, 0, 1])
        #expect(PageSearch.order(from: 9, count: 3) == [2, 0, 1])
        #expect(PageSearch.order(from: 0, count: 0).isEmpty)
    }
}
