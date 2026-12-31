#if os(macOS)
import Foundation
import KiriKit
import SwiftTreeSitter

/// (`Node` alone says too little outside of Tree-sitter's own code.)
typealias SyntaxNode = SwiftTreeSitter.Node

/// A part of the syntax tree that Expand Selection can select.
public struct SyntaxStep: Sendable, Equatable {
    public enum Kind: Sendable {
        /// An expression, a statement, a list, a section, …
        case node
        /// What is between the brackets or the quotes of a node.
        case inside
        /// A string, with its quotes if the grammar counts them to it.
        case string
        /// Text of sentences: a comment, or a line of text in Markdown.
        case prose
    }

    /// In UTF-16 units.
    public let range: Range<Int>
    public let kind: Kind
    /// The parser could not read some of it.
    let isBroken: Bool

    /// Whether the parser failed around `line`: what it could not read is no
    /// step, so the next one can be all of the text. Then the line is a step.
    /// `steps` go from small to large.
    public static func needsLine(_ line: Range<Int>, in steps: [SyntaxStep]) -> Bool {
        steps.first { $0.range.lowerBound <= line.lowerBound && $0.range.upperBound >= line.upperBound }?.isBroken ?? true
    }
}

extension SyntaxSnapshot {
    /// The parts of the tree that contain `selection`, from small to large,
    /// each range once, without white space at the ends.
    ///
    /// The rules are the same for all grammars. It goes down the tree with a
    /// cursor, because `Node.parent` starts from the root each time: in a
    /// file with 20,000 lists in lists, that takes seconds.
    public func steps(around selection: Range<Int>) -> [SyntaxStep] {
        guard selection.lowerBound >= 0, selection.upperBound <= text.length else { return [] }
        guard let root = tree.rootNode else { return [] }
        let nodes = nodes(under: root, at: selection.lowerBound, around: selection)
        let words = grammar.inline == nil ? prose(around: selection, in: nodes) : nil
        var steps: [SyntaxStep] = []
        for (node, range) in nodes { add(node, range, selection: selection, words: words, to: &steps) }
        // A caret at the end of a part, such as an argument before its `)`:
        // the way down went to what is after the caret.
        let caret = selection.lowerBound
        if selection.isEmpty, caret > 0, !isSpace(caret - 1), let shared = nodes.last(where: { $0.range.lowerBound < caret }) {
            var ending: [SyntaxStep] = []
            for (node, range) in self.nodes(under: shared.node, at: caret - 1, around: selection) where range.upperBound == caret {
                add(node, range, selection: selection, words: words, to: &ending)
            }
            // (Both go from large to small.)
            var merged: [SyntaxStep] = []
            merged.reserveCapacity(steps.count + ending.count)
            var i = 0
            for step in ending {
                while i < steps.count, steps[i].range.count >= step.range.count { merged.append(steps[i]); i += 1 }
                if merged.last?.range != step.range { merged.append(step) }
            }
            steps = merged + steps[i...]
        }
        steps.reverse()
        return steps
    }

    /// The nodes that contain `selection`, from `top` down to the one at the
    /// unit at `offset`.
    private func nodes(under top: SyntaxNode, at offset: Int, around selection: Range<Int>) -> [(node: SyntaxNode, range: Range<Int>)] {
        var nodes: [(node: SyntaxNode, range: Range<Int>)] = []
        let cursor = top.treeCursor
        repeat {
            guard let node = cursor.currentNode else { break }
            let range = Self.units(node)
            guard range.lowerBound <= selection.lowerBound, range.upperBound >= selection.upperBound else { break }
            nodes.append((node, range))
        } while cursor.goToFirstChild(for: UInt32(offset * 2))
        return nodes
    }

    /// Adds the steps of a node, which is in the nodes added before.
    private func add(_ node: SyntaxNode, _ range: Range<Int>, selection: Range<Int>, words: SyntaxStep?,
                     to steps: inout [SyntaxStep]) {
        // A mark such as `(` is no part, and what Tree-sitter could not read
        // can end anywhere.
        guard node.isNamed, node.symbol != Self.errorSymbol, !range.isEmpty else { return }
        let isWords = words?.range == range
        guard !isMark(node, range) || isQuoted(range) else { return }
        var kind = SyntaxStep.Kind.node
        if let words, words.range == range {
            kind = words.kind
        } else if grammar.inline != nil, node.nodeType == "inline" {
            kind = .prose
        }
        append(range, kind, isBroken: node.hasError, selection: selection, to: &steps)
        let inner = inside(node, range) ?? (isWords && kind == .string ? insideQuotes(range) : nil)
        if let inner, inner.lowerBound <= selection.lowerBound, inner.upperBound >= selection.upperBound {
            append(inner, .inside, isBroken: node.hasError, selection: selection, to: &steps)
        }
    }

    /// Some grammars have names for their marks: the quotes of a string, the
    /// `#` of a heading.
    private func isMark(_ node: SyntaxNode, _ range: Range<Int>) -> Bool {
        range.count <= 8 && node.childCount <= 1 && range.allSatisfy { offset in
            let unit = text.character(at: offset)
            return unit < 0x80 && unit != 0x5F && !(unit >= 0x30 && unit <= 0x39) && !((unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x7A)
        }
    }

    private func append(_ range: Range<Int>, _ kind: SyntaxStep.Kind, isBroken: Bool, selection: Range<Int>, to steps: inout [SyntaxStep]) {
        var range = SelectionSteps.trimmed(range, in: text, keeping: selection)
        if grammar.inline != nil { range = withoutEmptyQuoteLines(range, keeping: selection) }
        let step = SyntaxStep(range: range, kind: kind, isBroken: isBroken)
        guard let last = steps.last else { return steps.append(step) }
        // (A node can have the range of the string around it, whose text is a step already.)
        guard last.range.count >= range.count else { return }
        guard last.range == range else { return steps.append(step) }
        if kind.rank > last.kind.rank { steps[steps.count - 1] = step }
    }

    /// In a quote of Markdown, a paragraph goes on to the `>` of the empty
    /// line after it.
    private func withoutEmptyQuoteLines(_ range: Range<Int>, keeping selection: Range<Int>) -> Range<Int> {
        var end = range.upperBound
        while end > range.lowerBound, text.character(at: end - 1) == 0x3E {
            var start = end
            // (An empty line of a quote is short.)
            while start > range.lowerBound, end - start < 1000, [0x3E, 0x20, 0x09].contains(text.character(at: start - 1)) { start -= 1 }
            guard start > range.lowerBound, text.character(at: start - 1) == 0x0A else { break }
            end = SelectionSteps.trimmed(range.lowerBound..<start, in: text, keeping: range.lowerBound..<range.lowerBound).upperBound
        }
        return end >= selection.upperBound ? range.lowerBound..<end : range
    }

    /// `ts_builtin_sym_error`.
    private static let errorSymbol = 0xFFFF

    private func isSpace(_ offset: Int) -> Bool {
        let unit = text.character(at: offset)
        return unit == 0x20 || (unit >= 0x09 && unit <= 0x0D)
    }

    // MARK: Between brackets and quotes

    /// The part of a node between its first and its last child, if those are
    /// a pair of brackets or quotes; nil if there is nothing between them.
    private func inside(_ node: SyntaxNode, _ range: Range<Int>) -> Range<Int>? {
        // (Most nodes end with something else, and need no more than this.)
        guard range.count > 2, let opening = Self.opening(of: text.character(at: range.upperBound - 1)) else { return nil }
        let count = node.childCount
        let first: Range<Int>, last: Range<Int>
        if count == 0 {
            // A string that the grammar has no parts for.
            guard Self.isQuote(opening), text.character(at: range.lowerBound) == opening else { return nil }
            first = range.lowerBound..<range.lowerBound + 1
            last = range.upperBound - 1..<range.upperBound
        } else {
            guard count > 1, let firstChild = node.child(at: 0), let lastChild = node.child(at: count - 1) else { return nil }
            first = Self.units(firstChild)
            last = Self.units(lastChild)
        }
        // One bracket or quote, or the three of `"""`. A letter can be before
        // the first of them: `f"`.
        guard last.count == 1 || last.count == 3 && Self.isQuote(opening), last.upperBound == range.upperBound,
              first.lowerBound == range.lowerBound, first.count >= last.count, first.count <= last.count + 2,
              first.upperBound < last.lowerBound else { return nil }
        for i in 1...last.count {
            guard text.character(at: first.upperBound - i) == opening,
                  Self.opening(of: text.character(at: last.upperBound - i)) == opening else { return nil }
        }
        return first.upperBound..<last.lowerBound
    }

    /// Whether `range` is a whole string, such as `','`, and not `\"\"\"`.
    private func isQuoted(_ range: Range<Int>) -> Bool {
        let first = text.character(at: range.lowerBound)
        guard range.count > 1, Self.isQuote(first), text.character(at: range.upperBound - 1) == first else { return false }
        return range.count == 2 || !range.allSatisfy { text.character(at: $0) == first }
    }

    /// The text in the quotes of a string, for a grammar that gives them no
    /// nodes. There can be marks around the quotes: `$"`, `@"`, `r#"`.
    private func insideQuotes(_ range: Range<Int>) -> Range<Int>? {
        var start = range.lowerBound, end = range.upperBound
        while start < end, start - range.lowerBound < 5, !Self.isQuote(text.character(at: start)) { start += 1 }
        while end > start, text.character(at: end - 1) == 0x23 { end -= 1 } // #
        guard end - start > 2 else { return nil }
        let quote = text.character(at: start)
        guard Self.isQuote(quote), text.character(at: end - 1) == quote else { return nil }
        let isTriple = end - start > 6 && [start + 1, start + 2, end - 2, end - 3].allSatisfy { text.character(at: $0) == quote }
        return isTriple ? start + 3..<end - 3 : start + 1..<end - 1
    }

    private static func units(_ node: SyntaxNode) -> Range<Int> {
        let bytes = node.byteRange
        return Int(bytes.lowerBound / 2)..<Int(bytes.upperBound / 2)
    }

    private static func isQuote(_ unit: unichar) -> Bool { unit == 0x22 || unit == 0x27 || unit == 0x60 }

    /// What opens a pair that ends with `unit`.
    private static func opening(of unit: unichar) -> unichar? {
        switch unit {
        case 0x29: 0x28 // ( )
        case 0x5D: 0x5B // [ ]
        case 0x7D: 0x7B // { }
        case 0x3E: 0x3C // < >
        case 0x22, 0x27, 0x60: unit // " ' `
        default: nil
        }
    }

    // MARK: Comments and strings

    /// The smallest comment or string around `selection`. The colors know
    /// them, by the highlight query of each grammar, so no list of node names
    /// is needed. `nodes` are those around the selection, from the root down.
    private func prose(around selection: Range<Int>, in nodes: [(node: SyntaxNode, range: Range<Int>)]) -> SyntaxStep? {
        // What contains the selection contains its start: with what is on each
        // side of that, and no more, as the selection can be most of a large file.
        let near = max(0, selection.lowerBound - 1)..<min(text.length, selection.lowerBound + 1)
        // A pattern of the query can name a few nodes around the string, not
        // all of them up to the root: there can be thousands.
        guard let last = nodes.lastIndex(where: { $0.range.lowerBound <= near.lowerBound && $0.range.upperBound >= near.upperBound })
            ?? nodes.indices.first else { return nil }
        return look(in: near, under: nodes[max(0, last - 4)].node).spans.last {
            ($0.kind == .comment || $0.kind == .string)
                // (The quotes of a string can have their own color.)
                && $0.range.count > 1
                && $0.range.lowerBound <= selection.lowerBound && $0.range.upperBound >= selection.upperBound
        }.map { SyntaxStep(range: $0.range, kind: $0.kind == .comment ? .prose : .string, isBroken: false) }
    }
}

extension SyntaxStep.Kind {
    /// For the same range, the kind that says more.
    fileprivate var rank: Int {
        switch self {
        case .node: 0
        case .inside: 1
        case .string: 2
        case .prose: 3
        }
    }
}
#endif
