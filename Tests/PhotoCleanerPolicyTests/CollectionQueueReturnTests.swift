import XCTest
@testable import PhotoCleanerPolicies

final class CollectionQueueReturnTests: XCTestCase {
    func testWholeCollectionReturnResetsOnlyMemberIDsAcrossAllModes() {
        var decisions = ["kept": "Kept", "staged": "Recently Removed", "outside": "Kept"]
        var dates: [String: Double] = ["kept": 1, "staged": 2, "outside": 3]
        var albums: [String: Set<String>] = ["a": ["kept", "outside"], "b": ["staged"],
            SwipeUtilitySource.similarShots.id: ["kept", "outside"]]
        var days: [String: Set<String>] = ["2026-12-10": ["kept", "outside"], "2026-12-09/week": ["staged"]]
        CollectionQueueReturnPolicy.restore(["kept", "staged"], decisions: &decisions, dates: &dates,
            albumReviews: &albums, dayReviews: &days)
        XCTAssertEqual(decisions, ["outside": "Kept"])
        XCTAssertEqual(dates, ["outside": 3])
        XCTAssertEqual(albums, ["a": ["outside"], SwipeUtilitySource.similarShots.id: ["outside"]])
        XCTAssertEqual(days, ["2026-12-10": ["outside"]])
    }
    func testAllPagesOfACollectionCanReturnAndEmptySourceDoesNothing() {
        let ids = Set((0..<400).map { "photo-\($0)" })
        var decisions = Dictionary(uniqueKeysWithValues: ids.map { ($0, "Kept") })
        var dates = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1.0) })
        var albums: [String: Set<String>] = ["album": ids]
        var days: [String: Set<String>] = [:]
        CollectionQueueReturnPolicy.restore([], decisions: &decisions, dates: &dates,
            albumReviews: &albums, dayReviews: &days)
        XCTAssertEqual(decisions.count, 400)
        CollectionQueueReturnPolicy.restore(ids, decisions: &decisions, dates: &dates,
            albumReviews: &albums, dayReviews: &days)
        XCTAssertTrue(decisions.isEmpty)
        XCTAssertTrue(dates.isEmpty)
        XCTAssertTrue(albums.isEmpty)
    }
    func testConfirmationIncludesOnlyTheSnapshotStillInTheCollection() {
        let snapshot: Set<String> = ["kept", "staged", "removed-later"]
        let current: Set<String> = ["kept", "staged", "new-after-prompt"]
        XCTAssertEqual(CollectionQueueReturnPolicy.confirmedMembers(current, snapshot: snapshot), ["kept", "staged"])
        XCTAssertEqual(CollectionQueueReturnPolicy.confirmedMembers(current, snapshot: nil), current)
        XCTAssertEqual(CollectionQueueReturnPolicy.confirmedMembers(current, snapshot: []), [])
        XCTAssertEqual(CollectionQueueReturnPolicy.confirmedMembers([], snapshot: snapshot), [])
    }

}
