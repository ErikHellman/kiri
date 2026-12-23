import Foundation

/// A calendar file (`.ics`, RFC 5545) as it is written: components (an
/// event, a to-do, a time zone) with their properties and components in them.
struct CalendarFile {
    struct Property {
        var name: String
        var parameters: [String: String]
        var value: String

        /// The value of a text property: `\n`, `\,` and `\;` are what they stand for.
        var text: String {
            var out = "", escaped = false
            for c in value {
                if escaped {
                    out.append(c == "n" || c == "N" ? "\n" : c)
                    escaped = false
                } else if c == "\\" { escaped = true } else { out.append(c) }
            }
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Component {
        var name: String
        /// The line of the file that it starts at (1-based).
        var line: Int
        var properties: [Property] = []
        var children: [Component] = []

        func all(_ name: String) -> [Property] { properties.filter { $0.name == name } }
        func first(_ name: String) -> Property? { properties.first { $0.name == name } }
        func has(_ name: String) -> Bool { properties.contains { $0.name == name } }
        /// A text property's value, nil when it is empty.
        func text(_ name: String) -> String? { first(name).map(\.text).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Everything outside of any component, and the calendars.
    private(set) var root = Component(name: "", line: 1)

    init(_ text: String) {
        var open = [root]
        var pending = "", start = 1

        func close() {
            let done = open.removeLast()
            open[open.count - 1].children.append(done)
        }
        func finish() {
            defer { pending = "" }
            guard let property = Self.property(pending) else { return }
            let name = property.value.uppercased()
            if property.name == "BEGIN" {
                // (Deeper than any calendar goes is no calendar.)
                if open.count < 16 { open.append(Component(name: name, line: start)) }
            } else if property.name == "END" {
                // What was left open in it ends with it.
                if open.dropFirst().contains(where: { $0.name == name }) {
                    while open.count > 1, open[open.count - 1].name != name { close() }
                    close()
                }
            } else {
                open[open.count - 1].properties.append(property)
            }
        }

        var number = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            number += 1
            // A line that starts with a space goes on from the one before.
            if let first = line.first, first == " " || first == "\t" {
                pending += line.dropFirst()
                continue
            }
            finish()
            pending = String(line)
            start = number
        }
        finish()
        while open.count > 1 { close() }
        root = open[0]
    }

    /// `NAME;PARAMETER=value;OTHER="a:b":the value`
    static func property(_ line: String) -> Property? {
        var quoted = false
        guard let colon = line.firstIndex(where: { c in
            if c == "\"" { quoted.toggle() }
            return c == ":" && !quoted
        }) else { return nil }
        var parts: [String] = [""]
        quoted = false
        for c in line[..<colon] {
            if c == "\"" { quoted.toggle() } else if c == ";", !quoted { parts.append("") } else { parts[parts.count - 1].append(c) }
        }
        let name = parts[0].trimmingCharacters(in: .whitespaces).uppercased()
        guard !name.isEmpty else { return nil }
        var parameters: [String: String] = [:]
        for part in parts.dropFirst() {
            guard let equals = part.firstIndex(of: "=") else { continue }
            parameters[part[..<equals].uppercased()] = String(part[part.index(after: equals)...])
        }
        // (Some programs put a group before the name: `item1.URL`.)
        return Property(name: name.split(separator: ".").last.map(String.init) ?? name, parameters: parameters,
                        value: String(line[line.index(after: colon)...]))
    }
}

/// A date of a calendar, with or without a time.
struct CalendarMoment {
    /// (For a day, or a time that is the same everywhere, in UTC.)
    var date: Date
    var isDay = false
    /// The same time wherever it is read ("floating").
    var isFloating = false
    /// Where the event says it is.
    var zone: TimeZone?
    /// What the file calls that place.
    var zoneName: String?
}

/// The time zones that a calendar speaks of: the Mac's own by their name,
/// and the ones that only the file knows by the rules in it.
struct CalendarZones {
    private struct Change {
        var parts: DateComponents
        var offset: Int
        var before: Int
        /// The month, weekday (1 is Sunday) and which one of the month.
        var yearly: (month: Int, weekday: Int, place: Int)?
        var lastYear: Int?
    }

    private var changes: [String: [Change]] = [:]

    init(_ calendars: [CalendarFile.Component]) {
        for zone in calendars.flatMap(\.children) where zone.name == "VTIMEZONE" {
            guard let id = zone.text("TZID") else { continue }
            changes[id] = zone.children.compactMap(Self.change)
        }
    }

    private static func change(_ part: CalendarFile.Component) -> Change? {
        guard let start = part.first("DTSTART").flatMap({ CalendarDates.parts($0.value) }),
              let to = part.first("TZOFFSETTO").flatMap({ offset($0.value) }) else { return nil }
        var change = Change(parts: start.parts, offset: to, before: part.first("TZOFFSETFROM").flatMap { offset($0.value) } ?? to)
        if let rule = part.first("RRULE").map({ CalendarRule($0.value) }), rule.frequency == "YEARLY", let day = rule.days.first {
            change.yearly = (rule.months.first ?? start.parts.month ?? 1, day.weekday, day.place ?? 1)
            change.lastYear = rule.until.flatMap { CalendarDates.parts($0)?.parts.year }
        }
        return change
    }

    /// "+0100", "-053000", in seconds.
    static func offset(_ text: String) -> Int? {
        let digits = text.compactMap(\.wholeNumberValue)
        guard digits.count >= 4, let sign = text.first else { return nil }
        var seconds = (digits[0] * 10 + digits[1]) * 3600 + (digits[2] * 10 + digits[3]) * 60
        if digits.count >= 6 { seconds += digits[4] * 10 + digits[5] }
        guard seconds <= 18 * 3600 else { return nil }
        return sign == "-" ? -seconds : seconds
    }

    /// The zone called `id`, for the time `parts` there.
    func zone(_ id: String, at parts: DateComponents) -> TimeZone? {
        if let known = Self.known(id) { return known }
        guard let changes = changes[id], !changes.isEmpty, let time = CalendarDates.utc.date(from: parts) else { return nil }
        // The last change before that time.
        let year = parts.year ?? 2000
        var last: (date: Date, change: Change)?
        for change in changes {
            for date in [year - 1, year].compactMap({ Self.date(of: change, in: $0) }) where date <= time {
                if last.map({ $0.date < date }) ?? true { last = (date, change) }
            }
        }
        return TimeZone(secondsFromGMT: last?.change.offset ?? changes[0].before)
    }

    private static func date(of change: Change, in year: Int) -> Date? {
        guard let yearly = change.yearly else { return CalendarDates.utc.date(from: change.parts) }
        if year < change.parts.year ?? 0 || change.lastYear.map({ year > $0 }) ?? false { return nil }
        var parts = change.parts
        parts.year = year
        parts.month = yearly.month
        parts.day = 1
        guard let first = CalendarDates.utc.date(from: parts), let days = CalendarDates.utc.range(of: .day, in: .month, for: first) else { return nil }
        let start = CalendarDates.utc.component(.weekday, from: first)
        let days1 = Array(stride(from: 1 + (yearly.weekday - start + 7) % 7, through: days.count, by: 7))
        let index = yearly.place > 0 ? yearly.place - 1 : days1.count + yearly.place
        guard days1.indices.contains(index) else { return nil }
        parts.day = days1[index]
        return CalendarDates.utc.date(from: parts)
    }

    /// `Europe/Stockholm`, also at the end of a longer name.
    private static func known(_ id: String) -> TimeZone? {
        if ["UTC", "GMT", "Etc/UTC"].contains(id) { return TimeZone(secondsFromGMT: 0) }
        let parts = id.split(separator: "/")
        for count in [parts.count, 3, 2] where count >= 2 && count <= parts.count {
            if let zone = TimeZone(identifier: parts.suffix(count).joined(separator: "/")) { return zone }
        }
        return nil
    }
}

enum CalendarDates {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    /// `20261224`, `20261224T090000` and `20261224T090000Z`.
    static func parts(_ text: String) -> (parts: DateComponents, isDay: Bool, isUTC: Bool)? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let halves = text.uppercased().split(separator: "T", maxSplits: 1)
        guard let day = halves.first, day.count == 8, let number = Int(day) else { return nil }
        var parts = DateComponents(year: number / 10000, month: number / 100 % 100, day: number % 100)
        guard (1...12).contains(parts.month ?? 0), (1...31).contains(parts.day ?? 0) else { return nil }
        guard halves.count == 2 else { return (parts, true, false) }
        let isUTC = halves[1].hasSuffix("Z")
        let clock = halves[1].filter(\.isNumber)
        guard clock.count == 6 || clock.count == 4, let time = Int(clock.count == 4 ? clock + "00" : clock) else { return nil }
        parts.hour = time / 10000
        parts.minute = time / 100 % 100
        parts.second = time % 100
        return (parts, false, isUTC)
    }

    static func moment(_ property: CalendarFile.Property, zones: CalendarZones) -> CalendarMoment? {
        guard let (parts, isDay, isUTC) = parts(property.value) else { return nil }
        if isDay { return utc.date(from: parts).map { CalendarMoment(date: $0, isDay: true) } }
        if !isUTC, let name = property.parameters["TZID"], let zone = zones.zone(name, at: parts) {
            var calendar = utc
            calendar.timeZone = zone
            return calendar.date(from: parts).map { CalendarMoment(date: $0, zone: zone, zoneName: name) }
        }
        return utc.date(from: parts).map { CalendarMoment(date: $0, isFloating: !isUTC, zoneName: isUTC ? nil : property.parameters["TZID"]) }
    }

    /// `-P1DT2H30M`, in seconds.
    static func duration(_ text: String) -> Int? {
        var seconds = 0, number = 0, digits = false, isTime = false, any = false
        for c in text.uppercased() {
            if let digit = c.wholeNumberValue {
                number = min(number, 1 << 40) * 10 + digit
                digits = true
                continue
            }
            let unit: Int? = switch c {
            case "W": 7 * 86400
            case "D": 86400
            case "H": 3600
            case "M": isTime ? 60 : nil
            case "S": 1
            default: nil
            }
            if c == "T" { isTime = true }
            if let unit, digits {
                seconds += min(number, 1 << 32) * unit
                any = true
            }
            number = 0
            digits = false
        }
        guard any else { return nil }
        return text.hasPrefix("-") ? -seconds : seconds
    }
}

/// How an event comes back (`RRULE`), told in words.
struct CalendarRule {
    var frequency = ""
    var interval = 1
    var count: Int?
    var until: String?
    /// 1 is Sunday; `place` is which one of the month, from the end if negative.
    var days: [(weekday: Int, place: Int?)] = []
    var monthDays: [Int] = []
    var months: [Int] = []
    var place: Int?
    /// It says more than the words here do.
    var hasMore = false

    static let dayNames = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    init(_ text: String) {
        for part in text.uppercased().split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            let numbers = pair[1].split(separator: ",").compactMap { Int($0) }
            switch pair[0] {
            case "FREQ": frequency = pair[1]
            case "INTERVAL": interval = max(1, numbers.first ?? 1)
            case "COUNT": count = numbers.first
            case "UNTIL": until = pair[1]
            case "BYDAY":
                days = pair[1].split(separator: ",").compactMap { day in
                    guard let index = Self.dayNames.firstIndex(of: String(day.suffix(2))) else { return nil }
                    return (index + 1, Int(day.dropLast(2)))
                }
            case "BYMONTHDAY": monthDays = numbers
            case "BYMONTH": months = numbers.filter { (1...12).contains($0) }
            case "BYSETPOS": place = numbers.first
            case "WKST": break
            default: hasMore = true
            }
        }
    }

    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                                     "November", "December"]

    static func ordinal(_ n: Int) -> String {
        switch n {
        case -1: return "last"
        case ..<(-1): return "\(ordinal(-n)) last"
        case 1...5: return ["first", "second", "third", "fourth", "fifth"][n - 1]
        default:
            let end = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
            return "\(n)\(end)"
        }
    }

    static func list(_ words: [String]) -> String {
        guard let last = words.last, words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "Every 2 weeks on Monday and Friday, until 5 March 2027".
    func words(until end: String?) -> String? {
        let units = ["SECONDLY": "second", "MINUTELY": "minute", "HOURLY": "hour", "DAILY": "day", "WEEKLY": "week", "MONTHLY": "month",
                     "YEARLY": "year"]
        guard let unit = units[frequency] else { return nil }
        let weekdays = Set(days.map(\.weekday)), isWorkWeek = weekdays == [2, 3, 4, 5, 6] && days.allSatisfy { $0.place == nil }
        var text = interval == 1 ? "Every \(unit)" : "Every \(interval) \(unit)s"
        if isWorkWeek, interval == 1, place == nil, frequency == "WEEKLY" || frequency == "DAILY" {
            text = "Every weekday"
        } else if !days.isEmpty {
            // (The ordinal is said once for a place among several days.)
            let placed = days.enumerated().map { index, day in
                let n = day.place ?? (index == 0 ? place : nil)
                return (n.map { Self.ordinal($0) + " " } ?? "") + (isWorkWeek ? "weekday" : Self.weekdays[day.weekday - 1])
            }
            let shown = isWorkWeek ? Array(placed.prefix(1)) : placed
            text += " on " + (place != nil || days.contains { $0.place != nil } ? "the " : "")
                + (place != nil && !isWorkWeek && days.count > 1 ? shown.joined(separator: " or ") : Self.list(shown))
        }
        if !monthDays.isEmpty {
            text += " on " + Self.list(monthDays.map { $0 < 0 ? "the \(Self.ordinal($0)) day" : frequency == "YEARLY" && months.count == 1 ? "\($0)" : "day \($0)" })
            if frequency == "YEARLY", months.count == 1 { text += " " + Self.monthNames[months[0] - 1] }
        }
        if !months.isEmpty, !(frequency == "YEARLY" && months.count == 1 && !monthDays.isEmpty) {
            text += " in " + Self.list(months.map { Self.monthNames[$0 - 1] })
        }
        if let count { text += count == 1 ? ", once" : ", \(count) times" }
        if let end { text += ", until \(end)" }
        return hasMore ? text + " (the file has more rules)" : text
    }
}
