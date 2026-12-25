import Foundation
import Testing
@testable import KiriKit

@Suite struct FeedbackAskTests {
    private let stockholm = TimeZone(secondsFromGMT: 3600)!
    private let tokyo = TimeZone(secondsFromGMT: 9 * 3600)!
    private let losAngeles = TimeZone(secondsFromGMT: -8 * 3600)!

    /// `hour` o'clock on day `day` in `zone`.
    private func time(_ day: Int, _ hour: Double, _ zone: TimeZone) -> Date {
        Date(timeIntervalSince1970: Double(day) * 86_400 + hour * 3600 - Double(zone.secondsFromGMT()))
    }

    private func plan(openedOn days: [Int]) -> FeedbackAskPlan {
        var plan = FeedbackAskPlan()
        for day in days { plan.fileOpened(at: time(day, 12, stockholm), in: stockholm) }
        return plan
    }

    @Test func aDayStartsAtMidnightWhereThePersonIs() {
        #expect(FeedbackAskPlan.day(of: time(100, 0, stockholm), in: stockholm) == 100)
        #expect(FeedbackAskPlan.day(of: time(100, 23.99, stockholm), in: stockholm) == 100)
        #expect(FeedbackAskPlan.day(of: time(101, 0, stockholm), in: stockholm) == 101)
        #expect(FeedbackAskPlan.day(of: time(100, 1, losAngeles), in: losAngeles) == 100)
        #expect(FeedbackAskPlan.day(of: time(-1, 12, stockholm), in: stockholm) == -1)
    }

    @Test func theSameDayCountsOnce() {
        var plan = FeedbackAskPlan()
        for hour in [0, 9, 9.5, 23.9] { plan.fileOpened(at: time(100, hour, stockholm), in: stockholm) }
        #expect(plan.days == 1)
        #expect(plan.lastDay == 100)
        #expect(!plan.isDue)
    }

    @Test func theThirdDayIsDueAlsoWithDaysBetween() {
        #expect(!plan(openedOn: [100, 101]).isDue)
        #expect(plan(openedOn: [100, 101, 102]).isDue)
        #expect(plan(openedOn: [100, 130, 400]).isDue)
        #expect(plan(openedOn: [100, 130, 400, 401]).isDue)
    }

    @Test func aChangeOfTimeZoneDoesNotCountADayAgain() {
        // From Tokyo to Los Angeles: the day before starts over.
        var plan = FeedbackAskPlan()
        plan.fileOpened(at: time(100, 9, tokyo), in: tokyo)
        plan.fileOpened(at: time(100, 9, tokyo).addingTimeInterval(3600), in: losAngeles)
        #expect(plan.lastDay == 100)
        #expect(plan.days == 1)
        plan.fileOpened(at: time(100, 12, losAngeles), in: losAngeles)
        #expect(plan.days == 1)
        plan.fileOpened(at: time(101, 12, losAngeles), in: losAngeles)
        #expect(plan.days == 2)
    }

    @Test func aClockThatGoesBackCountsNothing() {
        var plan = plan(openedOn: [100, 101])
        plan.fileOpened(at: time(100, 12, stockholm), in: stockholm)
        #expect(plan.days == 2)
        #expect(plan.lastDay == 101)
    }

    @Test func aClockThatWasFarAheadDoesNotStopTheCount() {
        var plan = plan(openedOn: [100, 9000])
        #expect(plan.days == 2)
        plan.fileOpened(at: time(101, 12, stockholm), in: stockholm)
        #expect(plan.days == 2)
        plan.fileOpened(at: time(102, 12, stockholm), in: stockholm)
        #expect(plan.days == 3)
    }

    @Test func itAsksAtAQuietMoment() {
        #expect(plan(openedOn: [1, 2, 3]).asks(at: .init()))
        #expect(!plan(openedOn: [1, 2]).asks(at: .init()))
    }

    @Test func eachReasonNotToAsk() {
        let due = plan(openedOn: [1, 2, 3])
        let reasons: [WritableKeyPath<FeedbackAskPlan.Moment, Bool>] = [
            \.showedWhatsNew, \.askedAboutCrash, \.hasUnsavedChanges, \.isBusy, \.isWaitedFor,
        ]
        for reason in reasons {
            var moment = FeedbackAskPlan.Moment()
            moment[keyPath: reason] = true
            #expect(!due.asks(at: moment))
        }
        var behind = FeedbackAskPlan.Moment()
        behind.isInFront = false
        #expect(!due.asks(at: behind))
    }

    @Test func onlyBothPrivacySwitchesOffAreANo() {
        let due = plan(openedOn: [1, 2, 3])
        var moment = FeedbackAskPlan.Moment()
        moment.sendsAnalytics = false
        #expect(due.asks(at: moment))
        moment.sendsCrashReports = false
        #expect(!due.asks(at: moment))
        moment.sendsAnalytics = true
        #expect(due.asks(at: moment))
    }

    @Test func neverTwoTimes() {
        var plan = plan(openedOn: [1, 2, 3])
        plan.end()
        #expect(!plan.isDue)
        #expect(!plan.asks(at: .init()))
        plan.fileOpened(at: time(4, 12, stockholm), in: stockholm)
        #expect(plan == FeedbackAskPlan(days: 3, lastDay: 3, isOver: true))
        #expect(!plan.asks(at: .init()))
    }

    @Test func theDaysInWords() {
        #expect(plan(openedOn: [1, 2, 3]).daysInWords == "three days")
        #expect(FeedbackAskPlan(days: 10).daysInWords == "ten days")
        #expect(FeedbackAskPlan(days: 14).daysInWords == "14 days")
    }

    @Test func anEmailAddressIsOptionalAndCheckedForSlips() {
        #expect(FeedbackEmail.trimmed("  \n") == nil)
        #expect(FeedbackEmail.trimmed(" me@example.com ") == "me@example.com")
        for good in ["me@example.com", "first.last+kiri@mail.example.co.uk", "åsa@exempel.se"] {
            #expect(FeedbackEmail.isPlausible(good), "\(good)")
        }
        for bad in ["me", "me@", "@example.com", "me@example", "me@example.", "me@.com", "me @example.com"] {
            #expect(!FeedbackEmail.isPlausible(bad), "\(bad)")
        }
        #expect(FeedbackEmail.isPlausible(String(repeating: "a", count: 242) + "@example.com"))
        #expect(!FeedbackEmail.isPlausible(String(repeating: "a", count: 243) + "@example.com"))
    }
}
