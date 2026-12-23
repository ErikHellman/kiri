import Foundation
import Testing
@testable import KiriMarkdown

@Suite struct CalendarPageTests {
    private let stockholm = TimeZone(identifier: "Europe/Stockholm")!
    private let locale = Locale(identifier: "en_GB")

    private func page(_ lines: String, zone: TimeZone? = nil) -> String {
        CalendarPage.html("BEGIN:VCALENDAR\r\n" + lines.replacingOccurrences(of: "\n", with: "\r\n") + "\r\nEND:VCALENDAR\r\n",
                          timeZone: zone ?? stockholm, locale: locale)
    }

    @Test func showsAnEvent() {
        let html = page("""
        METHOD:REQUEST
        BEGIN:VEVENT
        SUMMARY:Planning\\, part 2 <b>
        DTSTART;TZID=America/New_York:20260310T090000
        DTEND;TZID=America/New_York:20260310T103000
        LOCATION:Room 4
        ORGANIZER;CN="Ada: L":mailto:ada@example.com
        ATTENDEE;CN=Bo;PARTSTAT=ACCEPTED:mailto:bo@example.com
        DESCRIPTION:First line\\nSee https://example.com/a?b=1&c=2. Then
          more
        BEGIN:VALARM
        TRIGGER:-PT1H30M
        END:VALARM
        END:VEVENT
        """)
        #expect(html.contains("<h1>Invitation</h1>") && html.contains("data-line=\"3\""))
        #expect(html.contains("Planning, part 2 &lt;b&gt;"))
        // New York has summer time then, Stockholm not yet.
        #expect(html.contains("Tuesday 10 March 2026, 14:00 – 15:30") || html.contains("Tuesday, 10 March 2026, 14:00 – 15:30"))
        #expect(html.contains("09:00 – 10:30 in New York"))
        #expect(html.contains("<b>Ada: L</b>") && html.contains("accepted") && html.contains("Room 4"))
        #expect(html.contains("1 hour and 30 minutes before"))
        #expect(html.contains("<a href=\"https://example.com/a?b=1&amp;c=2\">https://example.com/a?b=1&amp;c=2</a>. Then more"))
    }

    @Test func showsDays() {
        #expect(page("BEGIN:VEVENT\nDTSTART;VALUE=DATE:20261224\nDTEND;VALUE=DATE:20261225\nEND:VEVENT").contains("24 December 2026, all day"))
        let trip = page("BEGIN:VEVENT\nDTSTART;VALUE=DATE:20261224\nDTEND;VALUE=DATE:20261227\nEND:VEVENT", zone: TimeZone(identifier: "America/Los_Angeles"))
        #expect(trip.contains("24 December 2026 – ") && trip.contains("26 December 2026"))
    }

    @Test func putsEventsInOrder() throws {
        let html = page("BEGIN:VEVENT\nSUMMARY:Later\nDTSTART:20270101T100000Z\nEND:VEVENT\nBEGIN:VEVENT\nSUMMARY:Sooner\nDTSTART:20260101T100000Z\nEND:VEVENT")
        let sooner = try #require(html.range(of: "Sooner")), later = try #require(html.range(of: "Later"))
        #expect(sooner.lowerBound < later.lowerBound && html.contains("2 events"))
    }

    /// A zone that only the file knows.
    @Test func readsTheRulesOfAZone() {
        let zone = """
        BEGIN:VTIMEZONE
        TZID:Our Office
        BEGIN:STANDARD
        DTSTART:16010101T030000
        TZOFFSETFROM:+0200
        TZOFFSETTO:+0100
        RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10
        END:STANDARD
        BEGIN:DAYLIGHT
        DTSTART:16010101T020000
        TZOFFSETFROM:+0100
        TZOFFSETTO:+0200
        RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=3
        END:DAYLIGHT
        END:VTIMEZONE
        """
        func time(_ start: String) -> String { page(zone + "\nBEGIN:VEVENT\nDTSTART;TZID=Our Office:\(start)\nEND:VEVENT", zone: TimeZone(secondsFromGMT: 0)) }
        #expect(time("20260701T120000").contains(", 10:00"))
        #expect(time("20261224T120000").contains(", 11:00") && time("20260201T120000").contains(", 11:00"))
        #expect(time("20260329T013000").contains(", 00:30") && time("20260329T033000").contains(", 01:30"))
        #expect(time("20261224T120000").contains("12:00 in Our Office"))
        #expect(page("BEGIN:VEVENT\nDTSTART;TZID=Nowhere:20261224T120000\nEND:VEVENT").contains("“Nowhere”"))
    }

    @Test(arguments: [
        ("FREQ=DAILY", "Every day"),
        ("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR", "Every 2 weeks on Monday and Friday"),
        ("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "Every weekday"),
        ("FREQ=MONTHLY;BYDAY=2TU;COUNT=10", "Every month on the second Tuesday, 10 times"),
        ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", "Every month on the last weekday"),
        ("FREQ=MONTHLY;BYMONTHDAY=15", "Every month on day 15"),
        ("FREQ=MONTHLY;BYMONTHDAY=-1", "Every month on the last day"),
        ("FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=24", "Every year on 24 December"),
        ("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH", "Every year on the fourth Thursday in November"),
        ("FREQ=DAILY;BYHOUR=9", "Every day (the file has more rules)"),
    ])
    func tellsHowItRepeats(rule: String, words: String) { #expect(CalendarRule(rule).words(until: nil) == words) }

    @Test func tellsUntilWhen() {
        let html = page("BEGIN:VEVENT\nDTSTART:20260101T100000Z\nRRULE:FREQ=WEEKLY;UNTIL=20270305T000000Z\nEXDATE:20260108T100000Z,20260115T100000Z\nEND:VEVENT")
        #expect(html.contains("Every week, until 5 March 2027, except on 2 dates"))
    }

    @Test func listsWhatIsToDo() {
        let html = page("BEGIN:VTODO\nSUMMARY:Buy milk\nDUE;VALUE=DATE:20261224\nEND:VTODO\nBEGIN:VTODO\nSUMMARY:Done\nSTATUS:COMPLETED\nEND:VTODO")
        #expect(html.contains("Buy milk") && html.contains("Due Thursday") && html.contains("cal-task done") && html.contains("2 to-dos"))
    }

    @Test func survivesWhatIsNoCalendar() {
        #expect(CalendarPage.html("", timeZone: stockholm, locale: locale).contains("no events"))
        #expect(CalendarPage.html("hello\nEND:VEVENT\nBEGIN:VEVENT\nDTSTART:20261399", timeZone: stockholm, locale: locale).contains("Untitled event"))
        _ = CalendarPage.html(String(repeating: "BEGIN:X\n", count: 5000), timeZone: stockholm, locale: locale)
        #expect(page("BEGIN:VEVENT\nDESCRIPTION:<b onclick=x()>hi</b><script>bad()</script>\nEND:VEVENT").contains("<b>hi</b></div>"))
    }

    @Test func readsLengths() {
        #expect(CalendarDates.duration("-P1DT2H") == -93600 && CalendarDates.duration("P2W") == 1_209_600 && CalendarDates.duration("X") == nil)
        #expect(PreviewText.length(864_000) == "10 days" && PreviewText.length(604_800) == "1 week")
    }
}
