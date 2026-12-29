import Foundation

/// The parts of a text that are folded away, as UTF-16 offsets that follow
/// its edits. Each is whole lines: it starts after the newline of the line
/// that stays in sight (its header).
public struct FoldedText: Equatable, Sendable {
    public struct Fold: Hashable, Sendable {
        /// What doesn't show.
        public internal(set) var hidden: Range<Int>
        /// The last hidden line has no newline: the text ends there.
        var isUnfinished: Bool

        /// In the header: the place of its newline.
        public var anchor: Int { hidden.lowerBound - 1 }
    }

    /// All folds from top to bottom, also those inside another one, which
    /// are still folded when that one opens.
    public private(set) var folds: [Fold] = []
    /// What doesn't show, from top to bottom and without overlap.
    public private(set) var hidden: [Range<Int>] = []

    public init() {}

    public var isEmpty: Bool { folds.isEmpty }

    // MARK: Folding

    public mutating func fold(_ region: FoldRegion, in lines: LineIndex) { fold([region], in: lines) }

    /// Folds `regions` of the text that `lines` is of. What is folded
    /// already stays so.
    public mutating func fold(_ regions: some Sequence<FoldRegion>, in lines: LineIndex) {
        var all = folds
        for region in regions where region.last > region.line && region.last < lines.lineCount {
            all.append(Self.fold(of: region, in: lines))
        }
        all.sort { ($0.hidden.lowerBound, $1.hidden.upperBound) < ($1.hidden.lowerBound, $0.hidden.upperBound) }
        folds.removeAll(keepingCapacity: true)
        // (One for a header: the longest.)
        for fold in all where folds.last?.hidden.lowerBound != fold.hidden.lowerBound { folds.append(fold) }
        merge()
    }

    /// What of the text a region hides.
    public static func hidden(by region: FoldRegion, in lines: LineIndex) -> Range<Int> { fold(of: region, in: lines).hidden }

    private static func fold(of region: FoldRegion, in lines: LineIndex) -> Fold {
        let isLast = region.last + 1 >= lines.lineCount
        return Fold(hidden: lines.starts[region.line + 1]..<(isLast ? lines.length : lines.starts[region.last + 1]), isUnfinished: isLast)
    }

    public mutating func unfold(_ fold: Fold) {
        folds.removeAll { $0 == fold }
        merge()
    }

    public mutating func unfoldAll() {
        folds = []
        hidden = []
    }

    /// Opens every fold that hides some of `range` (for an empty one: that
    /// hides a caret there). False when none does.
    @discardableResult
    public mutating func reveal(_ range: Range<Int>) -> Bool {
        guard hides(range) else { return false }
        folds.removeAll { Self.overlaps($0.hidden, range) }
        merge()
        return true
    }

    /// Whether some of `range` doesn't show.
    public func hides(_ range: Range<Int>) -> Bool {
        let next = index(after: range.lowerBound)
        return next < hidden.count && Self.overlaps(hidden[next], range)
    }

    private static func overlaps(_ hidden: Range<Int>, _ range: Range<Int>) -> Bool {
        range.isEmpty ? hidden.contains(range.lowerBound) : hidden.overlaps(range)
    }

    // MARK: Looking

    /// The first of `hidden` that ends after `offset`.
    private func index(after offset: Int) -> Int {
        var low = 0, high = hidden.count
        while low < high {
            let middle = (low + high) / 2
            if hidden[middle].upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The hidden part that `offset` is in: the outermost fold's.
    public func hiddenPart(at offset: Int) -> Range<Int>? {
        let next = index(after: offset)
        return next < hidden.count && hidden[next].contains(offset) ? hidden[next] : nil
    }

    /// The first hidden part that ends after `offset`: the one it is in, or
    /// the next one below it.
    public func nextHiddenPart(from offset: Int) -> Range<Int>? {
        let next = index(after: offset)
        return next < hidden.count ? hidden[next] : nil
    }

    /// The last hidden part that starts before `offset`: the one it is in,
    /// or the next one above it.
    public func previousHiddenPart(from offset: Int) -> Range<Int>? {
        var low = 0, high = hidden.count
        while low < high {
            let middle = (low + high) / 2
            if hidden[middle].lowerBound < offset { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? hidden[low - 1] : nil
    }

    /// The fold whose header is the line `line` (its range without the newline).
    public func fold(under line: Range<Int>) -> Fold? {
        var low = 0, high = folds.count
        while low < high {
            let middle = (low + high) / 2
            if folds[middle].anchor < line.upperBound { low = middle + 1 } else { high = middle }
        }
        return low < folds.count && folds[low].anchor == line.upperBound ? folds[low] : nil
    }

    /// The parts of `range` that show.
    public func visibleParts(of range: Range<Int>) -> [Range<Int>] {
        var parts: [Range<Int>] = [], start = range.lowerBound, next = index(after: range.lowerBound)
        while next < hidden.count, hidden[next].lowerBound < range.upperBound {
            if hidden[next].lowerBound > start { parts.append(start..<hidden[next].lowerBound) }
            start = hidden[next].upperBound
            next += 1
        }
        if start < range.upperBound { parts.append(start..<range.upperBound) }
        return parts
    }

    // MARK: Edits

    /// The text changed: `old` (of the text before) was replaced by
    /// `newLength` units. The folds below move along. A fold opens when the
    /// edit is in what it hides, or parts it from its header.
    /// - Parameter addsLine: the new text has a newline.
    /// - Returns: whether a fold opened.
    @discardableResult
    public mutating func textEdited(old: Range<Int>, newLength: Int, addsLine: Bool) -> Bool {
        guard !folds.isEmpty else { return false }
        let delta = newLength - old.count, count = folds.count
        folds.removeAll { fold in
            if old.upperBound <= fold.anchor { return addsLine && old.upperBound == fold.anchor }
            return old.lowerBound < fold.hidden.upperBound || fold.isUnfinished
        }
        if delta != 0 {
            for i in folds.indices where folds[i].anchor >= old.upperBound {
                folds[i].hidden = (folds[i].hidden.lowerBound + delta)..<(folds[i].hidden.upperBound + delta)
            }
        }
        let opened = folds.count != count
        // (Without a change of the folds or of where they are, nothing to do.)
        if opened || delta != 0 { merge() }
        return opened
    }

    private mutating func merge() {
        hidden.removeAll(keepingCapacity: true)
        for fold in folds {
            if let last = hidden.last, fold.hidden.lowerBound < last.upperBound {
                if fold.hidden.upperBound > last.upperBound { hidden[hidden.count - 1] = last.lowerBound..<fold.hidden.upperBound }
            } else {
                hidden.append(fold.hidden)
            }
        }
    }
}
