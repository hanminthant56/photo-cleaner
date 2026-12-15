import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class RewindReminderTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    func testOpeningTodaySkipsTodayAndKeepsAtMostOnePerDay() {
        let plans = RewindReminderPolicy.plans(now: date("2026-12-10T10:00:00Z"),
            lastOpened: date("2026-12-10T09:00:00Z"), hour: 19, minute: 0,
            includeWeek: true, weekday: 1, calendar: calendar)
        XCTAssertEqual(plans.count, 60)
        XCTAssertEqual(plans.first?.id, "keepora.rewind.v1.2026-12-11")
        XCTAssertEqual(Set(plans.map(\.id)).count, plans.count)
        XCTAssertFalse(plans.contains { calendar.isDate($0.fireDate, inSameDayAs: date("2026-12-10T12:00:00Z")) })
    }
    func testMissedVisitCanRemindTodayButNeverSchedulesPastTime() {
        let now = date("2026-12-10T10:00:00Z")
        let plans = RewindReminderPolicy.plans(now: now, lastOpened: date("2026-12-09T20:00:00Z"),
            hour: 19, minute: 0, includeWeek: false, weekday: 1, calendar: calendar, limit: 2)
        XCTAssertEqual(plans.first?.fireDate, date("2026-12-10T19:00:00Z"))
        let late = RewindReminderPolicy.plans(now: date("2026-12-10T21:00:00Z"), lastOpened: nil,
            hour: 19, minute: 0, includeWeek: false, weekday: 1, calendar: calendar, limit: 2)
        XCTAssertEqual(late.first?.fireDate, date("2026-12-11T19:00:00Z"))
    }
    func testWeekReplacesTheChosenDayRatherThanAddingAnotherReminder() {
        let plans = RewindReminderPolicy.plans(now: date("2026-12-10T10:00:00Z"), lastOpened: nil,
            hour: 19, minute: 0, includeWeek: true, weekday: 1, calendar: calendar, limit: 14)
        for plan in plans {
            XCTAssertEqual(plan.route, calendar.component(.weekday, from: plan.fireDate) == 1 ? .week : .date)
        }
        XCTAssertEqual(Set(plans.map(\.id)).count, 14)
        XCTAssertEqual(RewindReminderRoute.date.mode, .onThisDay)
        XCTAssertEqual(RewindReminderRoute.week.mode, .weekAgo)
        let dailyOnly = RewindReminderPolicy.plans(now: date("2026-12-10T10:00:00Z"), lastOpened: nil,
            hour: 19, minute: 0, includeWeek: false, weekday: 1, calendar: calendar, limit: 14)
        XCTAssertTrue(dailyOnly.allSatisfy { $0.route == .date })
    }
    func testYearBoundaryAndSchedulingCap() {
        let plans = RewindReminderPolicy.plans(now: date("2026-12-31T20:00:00Z"), lastOpened: nil,
            hour: 19, minute: 0, includeWeek: true, weekday: 1, calendar: calendar, limit: 100)
        XCTAssertEqual(plans.count, 60)
        XCTAssertEqual(plans.first?.id, "keepora.rewind.v1.2027-01-01")
        let none = RewindReminderPolicy.plans(now: date("2026-12-10T10:00:00Z"), lastOpened: nil,
            hour: 19, minute: 0, includeWeek: false, weekday: 1, calendar: calendar, limit: 0)
        XCTAssertTrue(none.isEmpty)
    }
    func testDSTStillHasOneReminderPerCalendarDay() {
        var ny = calendar; ny.timeZone = TimeZone(identifier: "America/New_York")!
        let now = date("2026-03-07T23:00:00Z")
        let plans = RewindReminderPolicy.plans(now: now, lastOpened: nil, hour: 2, minute: 30,
            includeWeek: true, weekday: 1, calendar: ny, limit: 4)
        XCTAssertEqual(plans.count, 4)
        XCTAssertEqual(Set(plans.map { RewindReminderPolicy.dayID($0.fireDate, calendar: ny) }).count, 4)
        XCTAssertTrue(plans.allSatisfy { $0.fireDate > now })
        let fall = RewindReminderPolicy.plans(now: date("2026-10-31T23:00:00Z"), lastOpened: nil,
            hour: 1, minute: 30, includeWeek: false, weekday: 1, calendar: ny, limit: 2)
        XCTAssertEqual(fall.first?.fireDate, date("2026-11-01T05:30:00Z"))
    }
    func testInvalidSavedTimeValuesAreClamped() {
        let plans = RewindReminderPolicy.plans(now: date("2026-12-10T10:00:00Z"), lastOpened: nil,
            hour: 99, minute: -1, includeWeek: false, weekday: 99, calendar: calendar, limit: 1)
        XCTAssertEqual(plans.first?.fireDate, date("2026-12-10T23:00:00Z"))
    }
}
