import XCTest
@testable import PhotoCleanerPolicies

final class OnThisDayTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func december2026() -> OnThisDayScope {
        OnThisDayScope(now: date("2026-12-10T12:00:00Z"), timeZone: utc)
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
}
