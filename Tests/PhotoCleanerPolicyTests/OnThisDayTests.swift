import XCTest
@testable import PhotoCleanerPolicies

final class OnThisDayTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func december2026() -> OnThisDayScope {
        OnThisDayScope(now: date("2026-12-10T12:00:00Z"), timeZone: utc)
    }

    func testSwipeCaptureLabelUsesPhotoDateAndLocalYear() {
        let zone = TimeZone(secondsFromGMT: 9 * 3600)!
        let today = OnThisDayScope(now: date("2026-12-16T03:00:00Z"), timeZone: zone)
        let capture = date("2023-12-31T15:00:00Z")
        let january = OnThisDayScope(now: date("2024-01-01T00:00:00Z"), timeZone: zone)
        XCTAssertEqual(today.captureLabel(capture), "\(january.displayDate) · 2024")
        XCTAssertEqual(today.captureLabel(nil), L10n.text("Date unavailable"))
    }

    func testWeekRewindIncludesCaptureDateAndKeepsRangeStable() {
        let today = OnThisDayScope(now: date("2026-12-16T12:00:00Z"), timeZone: utc)
        let first = date("2026-12-09T00:00:00Z")
        let last = date("2026-12-15T23:59:59Z")
        XCTAssertEqual(today.previousWeek.start, first)
        XCTAssertTrue(today.matchesPreviousWeek(last))
        XCTAssertNotEqual(today.captureLabel(first), today.captureLabel(last))
        XCTAssertFalse(today.previousWeekLabel.isEmpty)
    }

    func testMatchingUsesMonthAndDayAcrossCaptureYears() {
        let scope = december2026()
        for year in [1980, 2001, 2025, 2026] {
            XCTAssertTrue(scope.matches(date("\(year)-12-10T12:00:00Z")))
        }
        for wrong in ["2025-12-09T23:59:59Z", "2025-12-11T00:00:00Z", "2025-11-10T12:00:00Z"] {
            XCTAssertFalse(scope.matches(date(wrong)))
        }
        XCTAssertFalse(scope.matches(nil))
    }

    func testReviewedPhotoStaysFinishedAndNewPhotoRemainsAvailable() {
        let scope = december2026()
        let capture = date("2020-12-10T12:00:00Z")
        let history: [String: Set<String>] = [scope.key: ["reviewed"]]
        XCTAssertFalse(scope.needsReview(id: "reviewed", captureDate: capture, history: history))
        XCTAssertTrue(scope.needsReview(id: "new-import", captureDate: capture, history: history))
    }

    func testEveryPhotoReturnsInNextYearsSession() {
        let scope = december2026()
        let capture = date("2020-12-10T12:00:00Z")
        let history: [String: Set<String>] = [scope.key: ["reviewed"]]
        let nextYear = OnThisDayScope(now: date("2027-12-10T12:00:00Z"), timeZone: utc)
        XCTAssertEqual(scope.key, "2026-12-10")
        XCTAssertEqual(nextYear.key, "2027-12-10")
        XCTAssertTrue(nextYear.needsReview(id: "reviewed", captureDate: capture, history: history))
    }

    func testNewDayShowsItsOwnPhotosAndHasIndependentHistory() {
        let scope = december2026()
        let tomorrow = OnThisDayScope(now: date("2026-12-11T12:00:00Z"), timeZone: utc)
        let history: [String: Set<String>] = [scope.key: ["same-id"]]
        XCTAssertTrue(tomorrow.needsReview(id: "same-id", captureDate: date("2020-12-11T12:00:00Z"), history: history))
        XCTAssertFalse(tomorrow.needsReview(id: "old-day", captureDate: date("2020-12-10T12:00:00Z"), history: history))
    }

    func testIntervalsUseHalfOpenLocalDays() {
        let ranges = december2026().intervals(earliest: date("2024-01-01T00:00:00Z"), latest: date("2026-12-31T00:00:00Z"))
        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(ranges.first?.start, date("2024-12-10T00:00:00Z"))
        XCTAssertEqual(ranges.first?.end, date("2024-12-11T00:00:00Z"))
        let atEnd = date("2024-12-11T00:00:00Z")
        XCTAssertFalse(ranges.contains { $0.start <= atEnd && atEnd < $0.end })
        let beforeEnd = date("2024-12-10T23:59:59Z")
        XCTAssertTrue(ranges.contains { $0.start <= beforeEnd && beforeEnd < $0.end })
    }

    func testLeapDayDoesNotNormalizeIntoMarch() {
        let scope = OnThisDayScope(now: date("2028-02-29T12:00:00Z"), timeZone: utc)
        let ranges = scope.intervals(earliest: date("2024-01-01T00:00:00Z"), latest: date("2028-12-31T00:00:00Z"))
        XCTAssertEqual(ranges.map { scope.calendar.component(.year, from: $0.start) }, [2024, 2028])
        XCTAssertTrue(scope.matches(date("2024-02-29T12:00:00Z")))
        XCTAssertFalse(scope.matches(date("2025-03-01T12:00:00Z")))
    }

    func testUsesPhoneTimeZoneInsteadOfUTCDate() {
        let capture = date("2020-12-09T15:30:00Z") // December 10 in Tokyo.
        let tokyo = OnThisDayScope(now: date("2026-12-10T12:00:00Z"), timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        XCTAssertTrue(tokyo.matches(capture))
        XCTAssertFalse(december2026().matches(capture))
        let ranges = tokyo.intervals(earliest: capture, latest: capture)
        XCTAssertEqual(ranges.first?.start, date("2020-12-09T15:00:00Z"))
    }

    func testDaylightSavingDaysAreNotForcedTo24Hours() {
        let zone = TimeZone(identifier: "America/New_York")!
        for (today, expectedHours) in [("2026-03-08T12:00:00Z", 23.0), ("2026-11-01T12:00:00Z", 25.0)] {
            let scope = OnThisDayScope(now: date(today), timeZone: zone)
            let ranges = scope.intervals(earliest: date("2026-01-01T12:00:00Z"), latest: date("2026-12-31T12:00:00Z"))
            XCTAssertEqual(ranges.count, 1)
            XCTAssertEqual(ranges[0].duration, expectedHours * 3600)
        }
    }

    func testHistorySurvivesPropertyListRoundTrip() throws {
        let scope = december2026()
        let history: [String: Set<String>] = [scope.key: ["a", "b"]]
        let data = try PropertyListSerialization.data(fromPropertyList: history.mapValues { Array($0) }, format: .binary, options: 0)
        let stored = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: [String]])
        XCTAssertFalse(scope.needsReview(id: "a", captureDate: date("2020-12-10T12:00:00Z"), history: stored.mapValues { Set($0) }))
    }

    func testWeekRewindIncludesPreviousSevenDaysButExcludesToday() {
        let today = december2026()
        let mode = SwipeReviewMode.weekAgo
        XCTAssertEqual(today.previousWeek.start, date("2026-12-03T00:00:00Z"))
        XCTAssertEqual(today.previousWeek.end, date("2026-12-10T00:00:00Z"))
        for day in 3...9 {
            for time in ["00:00:00", "23:59:59"] {
                let capture = date(String(format: "2026-12-%02dT%@Z", day, time))
                XCTAssertTrue(mode.needsReview(id: "new", captureDate: capture, today: today, history: [:]))
            }
        }
        for capture in ["2026-12-02T23:59:59Z", "2026-12-10T00:00:00Z", "2026-12-10T12:00:00Z", "2025-12-07T12:00:00Z"] {
            XCTAssertFalse(mode.needsReview(id: "new", captureDate: date(capture), today: today, history: [:]))
        }
        XCTAssertFalse(mode.needsReview(id: "new", captureDate: nil, today: today, history: [:]))
    }

    func testWeekRewindKeepsOverlappingReviewsAndIncludesNewImports() throws {
        let today = december2026()
        let capture = date("2026-12-07T12:00:00Z")
        let key = try XCTUnwrap(SwipeReviewMode.weekAgo.reviewKey(for: today, captureDate: capture))
        let history: [String: Set<String>] = [key: ["reviewed"]]
        let tomorrow = OnThisDayScope(now: date("2026-12-11T12:00:00Z"), timeZone: utc)
        for scope in [today, tomorrow] {
            XCTAssertFalse(SwipeReviewMode.weekAgo.needsReview(id: "reviewed", captureDate: capture, today: scope, history: history))
            XCTAssertTrue(SwipeReviewMode.weekAgo.needsReview(id: "new-import", captureDate: capture, today: scope, history: history))
        }
        XCTAssertFalse(SwipeReviewMode.weekAgo.needsReview(id: "today", captureDate: date("2026-12-10T12:00:00Z"), today: today, history: history))
        XCTAssertTrue(SwipeReviewMode.weekAgo.needsReview(id: "today", captureDate: date("2026-12-10T12:00:00Z"), today: tomorrow, history: history))
    }

    func testWeekRewindHistoryIsIndependentOfDateRewind() throws {
        let today = december2026()
        let legacyKey = try XCTUnwrap(SwipeReviewMode.onThisDay.reviewKey(for: today))
        let capture = date("2026-12-07T12:00:00Z")
        let weekKey = try XCTUnwrap(SwipeReviewMode.weekAgo.reviewKey(for: today, captureDate: capture))
        XCTAssertEqual(legacyKey, today.key)
        XCTAssertNotEqual(legacyKey, weekKey)
        let history: [String: Set<String>] = [legacyKey: ["id"]]
        XCTAssertTrue(SwipeReviewMode.weekAgo.needsReview(id: "id", captureDate: capture, today: today, history: history))
        XCTAssertFalse(SwipeReviewMode.onThisDay.needsReview(id: "id", captureDate: date("2020-12-10T12:00:00Z"), today: today, history: history))
    }

    func testRollingWeekRetainsDecemberProgressInJanuaryAndDropsExpiredMarks() throws {
        let today = OnThisDayScope(now: date("2027-01-03T12:00:00Z"), timeZone: utc)
        XCTAssertEqual(today.previousWeek.start, date("2026-12-27T00:00:00Z"))
        let capture = date("2026-12-30T12:00:00Z")
        let key = try XCTUnwrap(SwipeReviewMode.weekAgo.reviewKey(for: today, captureDate: capture))
        XCTAssertEqual(key, "2026-12-30/week")
        let history: [String: Set<String>] = [key: ["id"], "2026-12-20/week": ["expired"], "2026-12-30": ["old-annual"]]
        let retained = today.retainedHistory(history)
        XCTAssertNotNil(retained[key])
        XCTAssertNil(retained["2026-12-20/week"])
        XCTAssertNil(retained["2026-12-30"])
        XCTAssertFalse(SwipeReviewMode.weekAgo.needsReview(id: "id", captureDate: capture, today: today, history: retained))
    }

    func testWeekRewindUsesCalendarDaysAcrossDaylightSaving() {
        let zone = TimeZone(identifier: "America/New_York")!
        let spring = OnThisDayScope(now: date("2026-03-15T12:00:00Z"), timeZone: zone).previousWeek
        XCTAssertEqual(spring.start, date("2026-03-08T05:00:00Z"))
        XCTAssertEqual(spring.end, date("2026-03-15T04:00:00Z"))
        XCTAssertEqual(spring.duration, 167 * 3600)
        let fall = OnThisDayScope(now: date("2026-11-08T12:00:00Z"), timeZone: zone).previousWeek
        XCTAssertEqual(fall.duration, 169 * 3600)
    }

    func testWeekRewindIncludesLeapDayWhenItIsInPreviousWeek() {
        let leap = OnThisDayScope(now: date("2028-03-07T12:00:00Z"), timeZone: utc)
        XCTAssertEqual(leap.previousWeek.start, date("2028-02-29T00:00:00Z"))
        let ordinary = OnThisDayScope(now: date("2027-03-07T12:00:00Z"), timeZone: utc)
        XCTAssertEqual(ordinary.previousWeek.start, date("2027-02-28T00:00:00Z"))
    }
}
