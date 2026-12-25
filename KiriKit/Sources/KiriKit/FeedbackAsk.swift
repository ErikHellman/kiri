import Foundation

/// When Kiri asks "What is missing in Kiri?": one time, on the third day
/// that a file opens in it. The app keeps the three values in the
/// preferences and shows the question (`FeedbackAsk` in the app); the rules
/// are here.
public struct FeedbackAskPlan: Equatable, Sendable {
    /// The days of use before the question.
    public static let daysNeeded = 3
    /// The seconds between the file that opens and the question, so it
    /// never comes together with the file.
    public static let pause = 20.0

    /// On how many different days a file opened.
    public private(set) var days: Int
    /// The last of them, as `day(of:in:)` numbers it.
    public private(set) var lastDay: Int?
    /// There is nothing left to ask: the question showed, or feedback was sent.
    public private(set) var isOver: Bool

    public init(days: Int = 0, lastDay: Int? = nil, isOver: Bool = false) {
        self.days = max(0, days)
        self.lastDay = lastDay
        self.isOver = isOver
    }

    /// The day on the calendar at `date` in `zone`, as a number that grows
    /// by one each midnight.
    public static func day(of date: Date, in zone: TimeZone) -> Int {
        Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400).rounded(.down))
    }

    /// A file opened. The first of a day counts the day.
    ///
    /// A day before the last one never counts: it is the same day again
    /// after a flight to the west, or a clock that was put back. If the
    /// last day is more than a day ahead, the clock was wrong then, and
    /// the count goes on from today.
    public mutating func fileOpened(at date: Date, in zone: TimeZone) {
        guard !isOver else { return }
        let today = Self.day(of: date, in: zone)
        if let lastDay, today <= lastDay {
            if lastDay > today + 1 { self.lastDay = today }
            return
        }
        days += 1
        lastDay = today
    }

    /// The question shows, or the person sent feedback without it.
    public mutating func end() { isOver = true }

    /// It is time to ask, at the next moment that suits.
    public var isDue: Bool { !isOver && days >= Self.daysNeeded }

    /// What Kiri is doing when it could ask.
    public struct Moment: Equatable, Sendable {
        public var sendsCrashReports = true
        public var sendsAnalytics = true
        /// What's new showed since Kiri started.
        public var showedWhatsNew = false
        /// Kiri asked about a crash since it started.
        public var askedAboutCrash = false
        /// The document in front has unsaved changes.
        public var hasUnsavedChanges = false
        /// Find, the palette, another bar, a sheet or the feedback window is open.
        public var isBusy = false
        /// A `kiri -w` request waits for the document in front.
        public var isWaitedFor = false
        /// A document window is in front, and Kiri is the front app.
        public var isInFront = true

        public init() {}
    }

    /// Whether to ask now. With both switches of the privacy settings off
    /// the person has said no to this kind of thing; the other reasons pass.
    public func asks(at moment: Moment) -> Bool {
        isDue && (moment.sendsCrashReports || moment.sendsAnalytics)
            && !moment.showedWhatsNew && !moment.askedAboutCrash
            && !moment.hasUnsavedChanges && !moment.isBusy && !moment.isWaitedFor && moment.isInFront
    }

    /// "three days", "12 days".
    public var daysInWords: String {
        let words = [3: "three", 4: "four", 5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine", 10: "ten"]
        return "\(words[days] ?? String(days)) days"
    }
}

/// The optional address in the feedback form.
public enum FeedbackEmail {
    /// What was typed, without the space around it; nil when that is nothing.
    public static func trimmed(_ text: String) -> String? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return address.isEmpty ? nil : address
    }

    /// An answer could reach it: something, an @, and a domain with a dot.
    /// Enough to notice a slip, and never a refusal of a real address. (Nor
    /// is there a real one of more than 254 bytes: Vaka refuses those.)
    public static func isPlausible(_ address: String) -> Bool {
        guard address.utf8.count <= 254, !address.contains(where: \.isWhitespace), let at = address.lastIndex(of: "@"), at != address.startIndex else { return false }
        let labels = address[address.index(after: at)...].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count > 1 && !labels.contains { $0.isEmpty }
    }
}
