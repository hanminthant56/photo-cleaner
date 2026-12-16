import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class PhotoMonthTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testLeapMonthHasCorrectExclusiveEnd() throws {
        let month = try XCTUnwrap(PhotoMonth(year: 2024, month: 2))
        let range = month.interval(timeZone: utc)
        XCTAssertEqual(range.start, date("2024-02-01T00:00:00Z"))
        XCTAssertEqual(range.end, date("2024-03-01T00:00:00Z"))
        XCTAssertEqual(range.duration, 29 * 24 * 60 * 60)
        XCTAssertEqual(PhotoMonth(containing: range.end, timeZone: utc), PhotoMonth(year: 2024, month: 3))
    }
    func testYearBoundaryAndInvalidMonths() throws {
        let month = try XCTUnwrap(PhotoMonth(year: 2026, month: 12))
        XCTAssertEqual(month.id, "keepora-month/2026-12")
        XCTAssertEqual(month.interval(timeZone: utc).end, date("2027-01-01T00:00:00Z"))
        XCTAssertNil(PhotoMonth(year: 2026, month: 0))
        XCTAssertNil(PhotoMonth(year: 2026, month: 13))
        XCTAssertNil(PhotoMonth(year: 0, month: 1))
    }
    func testLocalTimezoneChangesMonthAtItsOwnMidnight() throws {
        let captured = date("2026-03-01T00:30:00Z")
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertEqual(PhotoMonth(containing: captured, timeZone: la), PhotoMonth(year: 2026, month: 2))
        XCTAssertEqual(PhotoMonth(containing: captured, timeZone: tokyo), PhotoMonth(year: 2026, month: 3))
    }
    func testDSTMonthUsesCalendarBoundariesNotThirtyDayArithmetic() throws {
        let ny = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let range = try XCTUnwrap(PhotoMonth(year: 2026, month: 3)).interval(timeZone: ny)
        XCTAssertEqual(range.start, date("2026-03-01T05:00:00Z"))
        XCTAssertEqual(range.end, date("2026-04-01T04:00:00Z"))
        XCTAssertEqual(range.duration, 31 * 24 * 60 * 60 - 60 * 60)
    }
    func testMonthProgressAndCategoryOrder() throws {
        let january = try XCTUnwrap(PhotoMonth(year: 2026, month: 1))
        let february = try XCTUnwrap(PhotoMonth(year: 2026, month: 2))
        let history: [String: Set<String>] = [january.id: ["photo"]]
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: january.id,
            memberIDs: ["photo"], removed: false, history: history))
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: february.id,
            memberIDs: ["photo"], removed: false, history: history))
        XCTAssertEqual(SwipeAlbumCategory.allCases, [.albums, .fromPhotos, .utilities, .months, .smart])
    }
}
