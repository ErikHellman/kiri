import Foundation

/// Where the person was in a file when they last had it open: the
/// selection (or the caret, an empty one) and the line at the top of the
/// editor. A file that opens again comes back there.
///
/// Kept as lines and columns (UTF-16 units into the line), not offsets
/// into the text: a file changed elsewhere in the meantime keeps its
/// place at least up to the change. And the scroll is the line at the top,
/// with how far into it, not points: the same place whatever the font,
/// the window's width and line wrapping.
public struct FilePosition: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        /// 0-based.
        public var line: Int
        /// UTF-16 units from the start of the line.
        public var column: Int

        public init(line: Int, column: Int) {
            self.line = line
            self.column = column
        }
    }

    /// The selection: where it starts and where it ends (the same for a caret).
    public var start: Point
    public var end: Point
    /// The line at the top of the editor (0-based) and how far it is
    /// scrolled into it, in points. Line 0 and 0 points is the head of the
    /// file, with the room above its first line.
    public var topLine: Int
    public var topDelta: Double
    /// How far the editor is scrolled sideways (only without wrapping), from
    /// the side where the lines start.
    public var scrollX: Double
    /// The direction that the person chose for the file, by its name. Nil
    /// for automatic, so an older Kiri reads the same as it writes. A name
    /// and no `TextDirection`: one that this Kiri doesn't know would lose
    /// the places of all files.
    private var directionName: String?

    /// The direction that the person chose for the file's text.
    public var direction: TextDirection {
        get { directionName.flatMap(TextDirection.init(rawValue:)) ?? .automatic }
        set { directionName = newValue == .automatic ? nil : newValue.rawValue }
    }

    public init(start: Point, end: Point, topLine: Int = 0, topDelta: Double = 0, scrollX: Double = 0,
                direction: TextDirection = .automatic) {
        self.start = start
        self.end = end
        self.topLine = topLine
        self.topDelta = topDelta
        self.scrollX = scrollX
        self.direction = direction
    }

    /// The position of `selection` (UTF-16 offsets) with `topLine` at the top.
    public init(selection: Range<Int>, topLine: Int, topDelta: Double = 0, scrollX: Double = 0,
                direction: TextDirection = .automatic, in index: LineIndex) {
        func point(_ offset: Int) -> Point {
            let offset = min(max(offset, 0), index.length)
            let line = index.line(at: offset)
            return Point(line: line, column: offset - index.starts[line])
        }
        self.init(start: point(selection.lowerBound), end: point(selection.upperBound),
                  topLine: min(max(topLine, 0), index.lineCount - 1), topDelta: topDelta, scrollX: scrollX, direction: direction)
    }

    /// The head of the file: the caret before the first character, nothing
    /// scrolled, and no direction chosen.
    public static let top = FilePosition(start: Point(line: 0, column: 0), end: Point(line: 0, column: 0))

    public var isTop: Bool { self == .top }

    /// The head of the file shows: nothing scrolled down or sideways.
    public var scrolledToTop: Bool { topLine == 0 && topDelta <= 0 && scrollX <= 0 }

    /// The UTF-16 offset of `point` in the text `index` is of, kept inside
    /// it: past the last line is the end of the text, past a line's end the
    /// end of that line.
    public static func offset(of point: Point, in index: LineIndex) -> Int {
        let line = min(max(point.line, 0), index.lineCount - 1)
        let range = index.range(ofLine: line)
        if point.line >= index.lineCount { return index.length }
        return min(range.lowerBound + max(0, point.column), range.upperBound)
    }

    /// The selection in the text `index` is of.
    public func selection(in index: LineIndex) -> Range<Int> {
        let a = Self.offset(of: start, in: index)
        let b = Self.offset(of: end, in: index)
        return min(a, b)..<max(a, b)
    }

    /// Where the line at the top starts in the text `index` is of.
    public func topOffset(in index: LineIndex) -> Int {
        index.starts[min(max(topLine, 0), index.lineCount - 1)]
    }
}

/// Where the person was in a PDF: what is at the top left of the viewer,
/// and how large the pages are shown. In the page's own points, so it is
/// the same place at any size of the window.
public struct PagePosition: Codable, Equatable, Sendable {
    /// 0-based.
    public var page: Int
    /// From the page's top left corner, down and to the right. (Negative
    /// in the room above and beside the page.)
    public var x: Double
    public var y: Double
    /// 1 is the actual size; nil is fitted to the width.
    public var zoom: Double?

    public init(page: Int, x: Double = 0, y: Double = 0, zoom: Double? = nil) {
        self.page = page
        self.x = x
        self.y = y
        self.zoom = zoom
    }

    /// How a PDF opens the first time: its first page, fitted to the width.
    public var isStart: Bool { page <= 0 && y <= 0 && zoom == nil }
}

/// The positions of the files opened lately, by a key for each file (the
/// app uses a hash of its path), for the next time
/// each opens (also after a relaunch). Only so many are kept: the ones
/// used longest ago go first.
public struct FilePositionStore: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var position: FilePosition
        /// A PDF's, whose `position` is the head of the file. (Beside it,
        /// so a Kiri that knows no PDF still reads what is saved.)
        var page: PagePosition?
        /// When it was last set, as a count that only goes up.
        var stamp: Int
    }

    public static let defaultLimit = 500

    private var entries: [String: Entry] = [:]
    private var clock = 0
    public var limit: Int

    public init(limit: Int = FilePositionStore.defaultLimit) {
        self.limit = limit
    }

    public var count: Int { entries.count }

    public func position(for key: String) -> FilePosition? { entries[key]?.position }

    /// Keeps `position` for `key`, as the latest used; the head of the
    /// file needs no keeping, so that forgets it. True if what is kept for
    /// `key` changed.
    @discardableResult
    public mutating func set(_ position: FilePosition, for key: String) -> Bool {
        keep(position.isTop ? nil : (position, nil), for: key)
    }

    /// Where a PDF was, by the same keys.
    public func page(for key: String) -> PagePosition? { entries[key]?.page }

    /// Keeps `page` for `key`, as `set(_:for:)` does a position; how a PDF
    /// opens by itself needs no keeping.
    @discardableResult
    public mutating func set(page: PagePosition, for key: String) -> Bool {
        keep(page.isStart ? nil : (.top, page), for: key)
    }

    private mutating func keep(_ new: (position: FilePosition, page: PagePosition?)?, for key: String) -> Bool {
        let old = entries[key]
        guard let new else {
            entries[key] = nil
            return old != nil
        }
        clock += 1
        entries[key] = Entry(position: new.position, page: new.page, stamp: clock)
        if entries.count > limit {
            let oldest = entries.sorted { $0.value.stamp < $1.value.stamp }.prefix(entries.count - limit)
            for (key, _) in oldest { entries[key] = nil }
        }
        return old?.position != new.position || old?.page != new.page
    }

    /// As saved between launches.
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// What `encoded` saved; empty if it can't be read.
    public static func decoded(_ data: Data?, limit: Int = FilePositionStore.defaultLimit) -> FilePositionStore {
        guard let data, var store = try? JSONDecoder().decode(FilePositionStore.self, from: data) else {
            return FilePositionStore(limit: limit)
        }
        store.limit = limit
        return store
    }
}
