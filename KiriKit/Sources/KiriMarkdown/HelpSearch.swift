import Foundation

/// Finds help articles by what a person wants to do: "how do I save as
/// root", "multiple cursors", "tail -f".
///
/// A search by words (BM25) over one text per article, where a word of the
/// title counts more than one of the text. It is fast because it knows
/// little: there is no language model. The phrases in each article's front
/// matter do that work, and in our test they found more than the language
/// models of macOS did.
public struct HelpSearch: Sendable {
    public struct Hit: Equatable, Sendable {
        public let article: HelpArticle
        public let score: Double
        /// How much of what was typed the article has, 0 to 1: rare words
        /// count more than common ones.
        public let coverage: Double

        /// It is likely what the person looks for.
        public var isGood: Bool { coverage >= 0.6 }
    }

    /// How much a word counts by where it is.
    enum Weight {
        static let title = 3.0, question = 2.0, phrase = 2.0, answer = 1.0
        /// A word that only starts with what was typed ("anim").
        static let prefix = 0.5
        /// A word that is one letter away from what was typed ("algin").
        static let typo = 0.5
        /// What was typed is a whole title, question or phrase.
        static let whole = 20.0
    }

    private static let k1 = 1.2, b = 0.75

    private let articles: [HelpArticle]
    /// For each word, the articles that have it and how much.
    private let index: [String: [Int: Double]]
    /// For the words of each title, question and phrase, the articles that
    /// have it.
    private let whole: [Set<String>: Set<Int>]
    private let lengths: [Double]
    private let averageLength: Double

    public init(_ articles: [HelpArticle]) {
        self.articles = articles
        var index: [String: [Int: Double]] = [:]
        var whole: [Set<String>: Set<Int>] = [:]
        var lengths: [Double] = []
        for (number, article) in articles.enumerated() {
            var length = 0.0
            func add(_ text: String, _ weight: Double) {
                let words = Self.words(text)
                for word in words {
                    index[word, default: [:]][number, default: 0] += weight
                    length += weight
                }
                if weight > Weight.answer { whole[Set(words), default: []].insert(number) }
            }
            add(article.title, Weight.title)
            article.questions.forEach { add($0, Weight.question) }
            article.phrases.forEach { add($0, Weight.phrase) }
            add(article.answer.replacing(/\{[A-Za-z]+\}/, with: ""), Weight.answer)
            lengths.append(length)
        }
        self.index = index
        self.whole = whole
        self.lengths = lengths
        averageLength = max(lengths.reduce(0, +) / Double(max(lengths.count, 1)), 1)
    }

    /// The articles that `query` finds, best first. Equal ones stay in the
    /// order of the index. `commands` are those of a key that was typed
    /// ("cmd+w"): the articles about them come first.
    public func search(_ query: String, commands: [String] = [], limit: Int = 20) -> [Hit] {
        var scores: [Int: Double] = [:], covered: [Int: Double] = [:]
        var total = 0.0
        let words = Set(Self.words(query))
        for word in words.sorted() {
            let found = matches(for: word)
            var best: [Int: (score: Double, share: Double)] = [:]
            var rarity = 0.0
            for (posting, share) in found {
                let idf = log(1 + (Double(articles.count - posting.count) + 0.5) / (Double(posting.count) + 0.5))
                rarity = max(rarity, idf)
                for (number, weight) in posting {
                    let length = Self.k1 * (1 - Self.b + Self.b * lengths[number] / averageLength)
                    let score = share * idf * weight * (Self.k1 + 1) / (weight + length)
                    if score > best[number]?.score ?? 0 { best[number] = (score, share) }
                }
            }
            // (A word that no article has counts as the rarest there is.)
            if found.isEmpty { rarity = log(1 + (Double(articles.count) + 0.5) / 0.5) }
            total += rarity
            for (number, match) in best {
                scores[number, default: 0] += match.score
                covered[number, default: 0] += rarity * (match.share == 1 ? 1 : 0.75)
            }
        }
        for number in words.isEmpty ? [] : whole[words] ?? [] { scores[number, default: 0] += Weight.whole }
        for (number, article) in articles.enumerated() where !commands.isEmpty {
            let isAbout = article.command.map(commands.contains) == true
            guard isAbout || !article.namedCommands.filter(commands.contains).isEmpty else { continue }
            scores[number, default: 0] += isAbout ? 2 * Weight.whole : Weight.whole
            covered[number] = total
        }
        return scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map {
            Hit(article: articles[$0.key], score: $0.value, coverage: total > 0 ? (covered[$0.key] ?? 0) / total : 0)
        }
    }

    /// The indexed words that a typed one stands for, each with how much it
    /// counts: itself, the words that it starts, and, when there are none
    /// of these, the words that are one typing mistake away.
    private func matches(for word: String) -> [(posting: [Int: Double], share: Double)] {
        var found: [(posting: [Int: Double], share: Double)] = []
        if let exact = index[word] { found.append((exact, 1)) }
        if word.count >= 3 {
            for (other, posting) in index where other.count > word.count && other.hasPrefix(word) {
                found.append((posting, Weight.prefix))
            }
        }
        if found.isEmpty, word.count >= 5 {
            for (other, posting) in index where Self.isOneMistake(word, other) { found.append((posting, Weight.typo)) }
        }
        return found
    }

    // MARK: Words

    private static let stopWords: Set<String> = [
        "a", "the", "to", "of", "in", "on", "my", "i", "is", "do", "how", "what", "why", "can", "does", "it", "this", "and",
        "or", "with", "for", "me",
    ]

    /// The words of `text` to find or to find by: small letters, no
    /// accents, no words that say nothing, and without their endings.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !stopWords.contains($0) }
            .map(stem)
    }

    /// `word` without its ending: "files" and "file" are the same word, and
    /// so are "wrapping", "wrapped" and "wrap".
    static func stem(_ word: String) -> String {
        guard word.count > 3 else { return word }
        var stem = word
        if word.hasSuffix("ing"), word.count > 5 {
            stem = String(word.dropLast(3))
        } else if word.hasSuffix("ies"), word.count > 4 {
            stem = String(word.dropLast(3)) + "y"
        } else if word.hasSuffix("ed"), word.count > 4 {
            stem = String(word.dropLast(2))
        } else if word.hasSuffix("s"), !word.hasSuffix("ss") {
            stem = String(word.dropLast())
        }
        // "wrapp" is "wrap"; "file" and "fil" (of "filing") are one.
        if stem != word, stem.count > 3, let last = stem.last, stem.dropLast().last == last, !"lsz".contains(last) {
            stem.removeLast()
        }
        if stem.count > 3, stem.hasSuffix("e") { stem.removeLast() }
        return stem
    }

    /// One letter too many, too few or wrong, or two next to each other in
    /// the wrong order.
    static func isOneMistake(_ a: String, _ b: String) -> Bool {
        let a = Array(a.unicodeScalars), b = Array(b.unicodeScalars)
        guard abs(a.count - b.count) <= 1, a != b else { return false }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let restA = a[start...], restB = b[start...]
        if a.count > b.count { return restA.dropFirst().elementsEqual(restB) }
        if a.count < b.count { return restB.dropFirst().elementsEqual(restA) }
        if restA.dropFirst().elementsEqual(restB.dropFirst()) { return true }
        return restA.count > 1 && restA.first == restB.dropFirst().first && restA.dropFirst().first == restB.first
            && restA.dropFirst(2).elementsEqual(restB.dropFirst(2))
    }

    // MARK: What is sent

    /// The most characters of a search that Kiri sends.
    public static let longestReport = 100

    /// `query` as the usage analytics may have it: nil when it is not a
    /// question about Kiri but may be something of the person's own, such
    /// as an email address, a web address, a path, or a long code or key
    /// that was pasted.
    public static func report(_ query: String) -> String? {
        let words = query.split(whereSeparator: \.isWhitespace)
        let text = words.joined(separator: " ")
        guard text.count >= 2, text.count <= longestReport else { return nil }
        for word in words {
            if word.contains("@"), word.count > 1 { return nil }
            if word.contains("://") || word.lowercased().hasPrefix("www.") { return nil }
            // A path has two slashes, or starts at the root or the home folder.
            if word.count > 1, word.hasPrefix("/") || word.hasPrefix("~") || word.filter({ $0 == "/" || $0 == "\\" }).count > 1 { return nil }
            if word.count > 24 { return nil }
            // A number of an account or a phone, or a mix of letters and digits as in a key.
            let digits = word.filter(\.isNumber).count
            if digits > 5 || (word.count > 10 && digits > 2) { return nil }
        }
        // A phone or card number in groups.
        return text.filter(\.isNumber).count > 6 ? nil : text
    }
}

/// When a search of the help is over, so that it is counted one time and
/// not once per letter: an article was opened, the text was taken away, or
/// the help was closed.
public struct HelpSearchLog: Sendable {
    /// The longest text since the last search ended.
    private var typed = ""
    /// An article was opened for it: it is counted.
    private var isCounted = false

    public init() {}

    /// The field has `query` now. The result is a search that was given up
    /// for it: the text is gone, or another one took its place.
    public mutating func changed(to query: String) -> String? {
        if query.hasPrefix(typed) {
            // Longer: the same search, or a new one after it was counted.
            if query != typed { isCounted = false }
            typed = query
            return nil
        }
        if !query.isEmpty, typed.hasPrefix(query) { return nil }
        defer { typed = query }
        return end()
    }

    /// An article was opened with `query` in the field. The result is the
    /// search to count: nil when it was counted before.
    public mutating func opened(for query: String) -> String? {
        guard !query.isEmpty, !isCounted || query != typed else { return nil }
        typed = query
        isCounted = true
        return query
    }

    /// The help closes. The result is a search that found nothing to open.
    public mutating func end() -> String? {
        defer { typed = ""; isCounted = false }
        return typed.isEmpty || isCounted ? nil : typed
    }
}
