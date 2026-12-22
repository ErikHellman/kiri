import Foundation

/// A place in the text of a file made of pages (a PDF): the page, and a
/// UTF-16 offset in that page's text, as one number. So places are in order
/// through the whole file, and what works on ranges of a text (`TextSearch`'s
/// next and previous) works on them too.
public enum PageOffset {
    /// Room for the offset: no page has four billion characters.
    private static let bits = 32

    public static func pack(page: Int, offset: Int) -> Int { page << bits | offset }
    public static func page(of place: Int) -> Int { place >> bits }
    public static func offset(of place: Int) -> Int { place & (1 << bits - 1) }

    public static func pack(page: Int, range: Range<Int>) -> Range<Int> {
        pack(page: page, offset: range.lowerBound)..<pack(page: page, offset: range.upperBound)
    }
}

/// Finds a query in a file of pages, one page's text at a time.
///
/// A PDF has no paragraphs: each printed line ends in a line break. So plain
/// text is found across them, as if they were spaces ("the quick" also where
/// "quick" starts the next line). A regular expression sees the text as it is.
public struct PageSearch: Sendable {
    public let query: String
    public let options: SearchOptions
    private let search: TextSearch

    public init(_ query: String, options: SearchOptions = SearchOptions()) throws(TextSearch.InvalidPattern) {
        self.query = query
        self.options = options
        search = try TextSearch(options.regularExpression ? query : Self.oneLine(query), options: options)
    }

    /// The matches in the text of `page` (0-based), as places in the file,
    /// at most `limit`; nil if cancelled.
    public func matches(onPage page: Int, in text: String, limit: Int = TextSearch.defaultLimit,
                        isCancelled: (() -> Bool)? = nil) -> TextSearch.Matches? {
        guard var found = search.matches(in: options.regularExpression ? text : Self.oneLine(text), limit: limit,
                                         isCancelled: isCancelled) else { return nil }
        found.ranges = found.ranges.map { PageOffset.pack(page: page, range: $0) }
        return found
    }

    /// Every line break as a space, one for one, so offsets stay as they are.
    static func oneLine(_ text: String) -> String {
        let breaks: Set<UInt16> = [0x0A, 0x0D, 0x2028, 0x2029]
        guard text.utf16.contains(where: breaks.contains) else { return text }
        return String(decoding: text.utf16.map { breaks.contains($0) ? 0x20 : $0 }, as: UTF16.self)
    }

    /// The order to search `count` pages in: from the one that shows on,
    /// then those before it, so what is found first is what is wanted first.
    public static func order(from page: Int, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let start = min(max(0, page), count - 1)
        return Array(start..<count) + Array(0..<start)
    }
}
