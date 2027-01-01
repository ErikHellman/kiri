import Foundation
import KiriKit

/// A calendar file as the preview shows it: a card for each event, in the
/// order of their dates, then the to-dos. Times are the Mac's, with the
/// event's own beside them when it is somewhere else.
public enum CalendarPage {
    /// More than this isn't shown: the page would take long to draw.
    static let limit = 2000

    public static func html(_ text: String, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        Writer(text, timeZone: timeZone, locale: locale).html
    }

    private struct Entry {
        var item: CalendarFile.Component
        var start: CalendarMoment?
        var end: CalendarMoment?
    }

    private struct Writer {
        let calendars: [CalendarFile.Component]
        let zones: CalendarZones
        let timeZone: TimeZone
        let locale: Locale

        init(_ text: String, timeZone: TimeZone, locale: Locale) {
            let root = CalendarFile(text).root
            // (An event on its own is no calendar, but it can be read.)
            calendars = root.children.contains { $0.name == "VCALENDAR" } ? root.children.filter { $0.name == "VCALENDAR" } : [root]
            zones = CalendarZones(calendars)
            self.timeZone = timeZone
            self.locale = locale
        }

        var html: String {
            let items = calendars.flatMap(\.children)
            let events = items.filter { $0.name == "VEVENT" }.map(entry).enumerated()
                .sorted { a, b in
                    let (x, y) = (a.element.start?.date ?? .distantFuture, b.element.start?.date ?? .distantFuture)
                    return x == y ? a.offset < b.offset : x < y
                }.map(\.element)
            let tasks = items.filter { $0.name == "VTODO" }
            var out = head(events: events.count, tasks: tasks.count)
            if events.isEmpty, tasks.isEmpty { return out + "<p class=\"quiet\">There are no events in this calendar.</p>" }
            for event in events.prefix(CalendarPage.limit) { out += card(event) }
            if events.count > CalendarPage.limit {
                out += "<p class=\"quiet\">And \((events.count - CalendarPage.limit).formatted(.number.locale(locale))) more events, which only the text has.</p>"
            }
            if !tasks.isEmpty {
                out += "<h2>To do</h2><ul class=\"tasks cal-tasks\">"
                for task in tasks.prefix(CalendarPage.limit) { out += row(task) }
                out += "</ul>"
            }
            return out
        }

        private func head(events: Int, tasks: Int) -> String {
            let name = calendars.lazy.compactMap { $0.text("X-WR-CALNAME") ?? $0.text("NAME") }.first
            let kind: String? = switch calendars.first?.text("METHOD")?.uppercased() {
            case "REQUEST": "Invitation"
            case "CANCEL": "Cancellation"
            case "REPLY": "Reply to an invitation"
            case "COUNTER": "Proposal of another time"
            default: nil
            }
            guard name != nil || kind != nil || events + tasks > 1 else { return "" }
            var facts = [kind].compactMap(\.self)
            if events > 0 { facts.append(events == 1 ? "1 event" : "\(events.formatted(.number.locale(locale))) events") }
            if tasks > 0 { facts.append(tasks == 1 ? "1 to-do" : "\(tasks.formatted(.number.locale(locale))) to-dos") }
            return "<header class=\"file-head\"><h1\(PreviewDirection.attribute(name ?? ""))>\(escape(name ?? kind ?? "Calendar"))</h1><p class=\"quiet\">\(escape((name == nil && kind != nil ? Array(facts.dropFirst()) : facts).joined(separator: " · ")))</p></header>"
        }

        private func entry(_ item: CalendarFile.Component) -> Entry {
            let start = item.first("DTSTART").flatMap { CalendarDates.moment($0, zones: zones) }
            var end = item.first("DTEND").flatMap { CalendarDates.moment($0, zones: zones) }
            if end == nil, var from = start, let length = item.first("DURATION").flatMap({ CalendarDates.duration($0.value) }), length > 0 {
                from.date.addTimeInterval(Double(length))
                end = from
            }
            return Entry(item: item, start: start, end: end)
        }

        // MARK: Dates

        /// The zone that a time is read in: the Mac's, but a day, or a time
        /// that is the same everywhere, stays as it is.
        private func shownZone(_ moment: CalendarMoment) -> TimeZone {
            moment.isDay || moment.isFloating ? CalendarDates.utc.timeZone : timeZone
        }

        private func format(_ date: Date, _ zone: TimeZone, day: DateFormatter.Style = .none, time: DateFormatter.Style = .none, pattern: String? = nil) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = zone
            formatter.dateStyle = day
            formatter.timeStyle = time
            if let pattern { formatter.setLocalizedDateFormatFromTemplate(pattern) }
            return formatter.string(from: date)
        }

        private func when(_ entry: Entry) -> String? {
            guard let start = entry.start else { return nil }
            let zone = shownZone(start)
            if start.isDay {
                // The end is the day after the last.
                let last = entry.end.map { $0.date.addingTimeInterval(-86400) } ?? start.date
                let first = format(start.date, zone, day: .full)
                return last > start.date ? "\(first) – \(format(last, zone, day: .full))" : "\(first), all day"
            }
            return span(start.date, entry.end?.date, zone)
        }

        private func span(_ start: Date, _ end: Date?, _ zone: TimeZone) -> String {
            let from = "\(format(start, zone, day: .full)), \(format(start, zone, time: .short))"
            guard let end, end > start else { return from }
            var calendar = CalendarDates.utc
            calendar.timeZone = zone
            let sameDay = calendar.isDate(start, inSameDayAs: end)
            return "\(from) – \(sameDay ? "" : format(end, zone, day: .full) + ", ")\(format(end, zone, time: .short))"
        }

        /// "15:00 – 16:00 in New York", when the event is somewhere else.
        private func elsewhere(_ entry: Entry) -> String? {
            guard let start = entry.start else { return nil }
            guard let zone = start.zone, zone.secondsFromGMT(for: start.date) != timeZone.secondsFromGMT(for: start.date) else {
                // A zone that nothing here knows.
                return start.isFloating ? start.zoneName.map { "In the time zone “\($0)”, which the file doesn’t describe" } : nil
            }
            let name = start.zoneName ?? zone.identifier
            let place = name.contains("/") ? name.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? name : name
            var calendar = CalendarDates.utc
            calendar.timeZone = zone
            var here = CalendarDates.utc
            here.timeZone = timeZone
            let sameDay = calendar.dateComponents([.day, .month], from: start.date) == here.dateComponents([.day, .month], from: start.date)
            let time = sameDay ? format(start.date, zone, time: .short) + (entry.end.map { $0.date > start.date ? " – " + format($0.date, zone, time: .short) : "" } ?? "")
                : span(start.date, entry.end?.date, zone)
            return "\(time) in \(place)"
        }

        // MARK: An event

        private func card(_ entry: Entry) -> String {
            let item = entry.item
            let cancelled = item.text("STATUS")?.uppercased() == "CANCELLED"
            var out = "<article class=\"cal-event\(cancelled ? " cancelled" : "")\" data-line=\"\(item.line)\">"
            if let start = entry.start {
                let zone = shownZone(start)
                out += "<div class=\"cal-day\" aria-hidden=\"true\"><span>\(escape(format(start.date, zone, pattern: "MMM")))</span>"
                    + "<b>\(escape(format(start.date, zone, pattern: "d").filter(\.isNumber)))</b><span>\(escape(format(start.date, zone, pattern: "EEE")))</span></div>"
            }
            out += "<div class=\"cal-body\"><h2\(PreviewDirection.attribute(item.text("SUMMARY") ?? ""))>\(escape(item.text("SUMMARY") ?? "Untitled event"))"
            if cancelled { out += " <span class=\"badge\">Cancelled</span>" }
            if item.text("STATUS")?.uppercased() == "TENTATIVE" { out += " <span class=\"badge\">Tentative</span>" }
            if item.has("RECURRENCE-ID") { out += " <span class=\"badge\">Changed date</span>" }
            out += "</h2>"
            if let when = when(entry) { out += "<p class=\"cal-when\"\(PreviewDirection.attribute(when))>\(escape(when))</p>" }
            if let elsewhere = elsewhere(entry) { out += "<p class=\"quiet\">\(escape(elsewhere))</p>" }
            var facts = Facts()
            facts.add("Repeats", recurrence(entry).map(escape))
            facts.add("Place", item.text("LOCATION").map(PreviewText.linked))
            facts.add("Link", item.first("URL").map { PreviewText.linked($0.value) })
            for name in ["X-GOOGLE-CONFERENCE", "X-MICROSOFT-SKYPETEAMSMEETINGURL"] {
                facts.add("Call", item.first(name).map { PreviewText.linked($0.value) })
            }
            facts.add("Organizer", item.first("ORGANIZER").map(person))
            facts.add("Attendees", people(item.all("ATTENDEE")))
            facts.add("Reminder", reminders(item))
            facts.add("Categories", item.text("CATEGORIES").map(escape))
            facts.add("Notes", item.text("DESCRIPTION").map(PreviewText.notes))
            return out + facts.html + "</div></article>\n"
        }

        private func recurrence(_ entry: Entry) -> String? {
            let item = entry.item
            var parts = item.all("RRULE").map { property -> String in
                let rule = CalendarRule(property.value)
                let until = rule.until.flatMap { CalendarDates.moment(.init(name: "UNTIL", parameters: [:], value: $0), zones: zones) }
                    .map { format($0.date, shownZone($0), day: .long) }
                return rule.words(until: until) ?? "By a rule that Kiri doesn’t know: \(property.value)"
            }
            let dates = { (name: String) in item.all(name).reduce(0) { $0 + $1.value.split(separator: ",").count } }
            let added = dates("RDATE"), removed = dates("EXDATE")
            if added > 0 { parts.append(added == 1 ? "on 1 more date" : "on \(added) more dates") }
            if removed > 0 { parts.append(removed == 1 ? "except on 1 date" : "except on \(removed) dates") }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }

        private func person(_ property: CalendarFile.Property) -> String {
            let address = property.value.lowercased().hasPrefix("mailto:") ? String(property.value.dropFirst(7)) : property.value
            return PreviewText.person(name: property.parameters["CN"], address: address)
        }

        private func people(_ attendees: [CalendarFile.Property]) -> String? {
            guard !attendees.isEmpty else { return nil }
            let answers = ["ACCEPTED": ("yes", "accepted"), "DECLINED": ("no", "declined"), "TENTATIVE": ("maybe", "maybe"), "DELEGATED": ("maybe", "sent someone else")]
            var out = "<ul class=\"people\">"
            for attendee in attendees.prefix(100) {
                out += "<li>" + person(attendee)
                if let (kind, answer) = attendee.parameters["PARTSTAT"].flatMap({ answers[$0.uppercased()] }) { out += " <span class=\"answer \(kind)\">\(answer)</span>" }
                if attendee.parameters["ROLE"]?.uppercased() == "OPT-PARTICIPANT" { out += " <span class=\"quiet\">(optional)</span>" }
                out += "</li>"
            }
            if attendees.count > 100 { out += "<li class=\"quiet\">and \(attendees.count - 100) more</li>" }
            return out + "</ul>"
        }

        private func reminders(_ item: CalendarFile.Component) -> String? {
            let texts = item.children.filter { $0.name == "VALARM" }.compactMap { alarm -> String? in
                guard let trigger = alarm.first("TRIGGER") else { return nil }
                if let moment = CalendarDates.moment(trigger, zones: zones) { return span(moment.date, nil, shownZone(moment)) }
                guard let seconds = CalendarDates.duration(trigger.value) else { return nil }
                let end = trigger.parameters["RELATED"]?.uppercased() == "END"
                if seconds == 0 { return end ? "at the end" : "at the start" }
                return "\(PreviewText.length(abs(seconds))) \(seconds < 0 ? "before" : "after")\(end ? " the end" : "")"
            }
            return texts.isEmpty ? nil : escape(CalendarRule.list(texts))
        }

        // MARK: A to-do

        private func row(_ task: CalendarFile.Component) -> String {
            let done = task.text("STATUS")?.uppercased() == "COMPLETED" || task.has("COMPLETED")
            var out = "<li class=\"cal-task\(done ? " done" : "")\" data-line=\"\(task.line)\"><span class=\"mark\" role=\"img\" aria-label=\"\(done ? "Done" : "Not done")\"></span><div>"
            out += "<b\(PreviewDirection.attribute(task.text("SUMMARY") ?? ""))>\(escape(task.text("SUMMARY") ?? "Untitled to-do"))</b>"
            if let due = task.first("DUE").flatMap({ CalendarDates.moment($0, zones: zones) }) {
                let zone = shownZone(due)
                out += "<p class=\"quiet\">Due \(escape(due.isDay ? format(due.date, zone, day: .full) : span(due.date, nil, zone)))</p>"
            }
            if let notes = task.text("DESCRIPTION") { out += PreviewText.notes(notes) }
            return out + "</div></li>"
        }

        private func escape(_ text: String) -> String { MarkdownHTML.escape(text) }
    }

    /// Names and values, one below the other.
    struct Facts {
        private(set) var html = ""

        /// `value` is HTML.
        mutating func add(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            if html.isEmpty { html = "<dl class=\"facts\"></dl>" }
            html = html.dropLast(5) + "<dt>\(name)</dt><dd\(PreviewDirection.attribute(ofHTML: value))>\(value)</dd></dl>"
        }
    }
}

/// Text of a file as HTML.
enum PreviewText {
    /// Escaped, with the addresses of pages and people as links.
    static func linked(_ text: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: "https?://[^\\s<>\"]+|[A-Z0-9._%+-]+@[A-Z0-9-]+(\\.[A-Z0-9-]+)+", options: .caseInsensitive) else {
            return MarkdownHTML.escape(text)
        }
        let all = text as NSString
        var out = "", at = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: all.length)) {
            var found = all.substring(with: match.range)
            // What ends a sentence is no part of it, nor a bracket that
            // opened before it.
            while let last = found.last, ".,;:!?'*_".contains(last) || (last == ")" && !found.contains("(")) || last == "]" { found.removeLast() }
            let length = (found as NSString).length
            out += MarkdownHTML.escape(all.substring(with: NSRange(location: at, length: match.range.location - at)))
            let target = found.lowercased().hasPrefix("http") ? found : "mailto:" + found
            out += "<a href=\"\(MarkdownHTML.escape(target))\">\(MarkdownHTML.escape(found))</a>"
            at = match.range.location + length
        }
        return out + MarkdownHTML.escape(all.substring(from: at))
    }

    /// Notes: as they are written, or as HTML, which some calendars put in them.
    static func notes(_ text: String) -> String {
        let isHTML = text.range(of: "</?(br|p|a|b|i|u|ul|ol|li|div|span|strong|em)(\\s[^<>]*)?/?>", options: [.regularExpression, .caseInsensitive]) != nil
        if isHTML { return "<div class=\"notes\">\(RawHTML.sanitize(text))</div>" }
        return "<div class=\"notes plain\">\(linked(text))</div>"
    }

    static func person(name: String?, address: String) -> String {
        let link = address.contains("@") ? "<a href=\"mailto:\(MarkdownHTML.escape(address))\">\(MarkdownHTML.escape(address))</a>" : MarkdownHTML.escape(address)
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name.lowercased() != address.lowercased() else { return link }
        return "<b>\(MarkdownHTML.escape(name))</b>" + (address.isEmpty ? "" : " \(link)")
    }

    /// "1 hour and 30 minutes".
    static func length(_ seconds: Int) -> String {
        var left = seconds, parts: [String] = []
        for (unit, size) in [("week", 604_800), ("day", 86400), ("hour", 3600), ("minute", 60), ("second", 1)] {
            let count = left / size
            // (Ten days are ten days, not a week and three.)
            if unit == "week", left % size != 0 { continue }
            if count > 0 { parts.append(count == 1 ? "1 \(unit)" : "\(count) \(unit)s") }
            left -= count * size
        }
        return CalendarRule.list(parts)
    }
}
