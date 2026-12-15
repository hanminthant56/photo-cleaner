import XCTest
@testable import PhotoCleanerPolicies

final class AlbumSwipeReviewTests: XCTestCase {
    func testNewAlbumMembersAreAvailableAndHistoryIsIndependent() {
        let history: [String: Set<String>] = ["a": ["shared-photo"]]
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "shared-photo", albumID: "a",
            memberIDs: ["shared-photo"], removed: false, history: history))
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "shared-photo", albumID: "b",
            memberIDs: ["shared-photo"], removed: false, history: history))
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "new-photo", albumID: "a",
            memberIDs: ["new-photo"], removed: false, history: history))
    }
    func testStagedRemovalsAreExcludedEvenWhenAlbumHasNotReviewedThem() {
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: "a",
            memberIDs: ["photo"], removed: true, history: [:]))
    }
    func testRestoreOrUndoCannotInsertPhotosOutsideTheSourceAlbum() {
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "outside", albumID: "a",
            memberIDs: ["inside"], removed: false, history: [:]))
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: "deleted-album",
            memberIDs: [], removed: false, history: [:]))
    }
    func testRemovingAReviewMarkAllowsThatMemberAgain() {
        var history: [String: Set<String>] = ["a": ["photo"], "b": ["photo"]]
        history["a"]?.remove("photo")
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: "a",
            memberIDs: ["photo"], removed: false, history: history))
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: "b",
            memberIDs: ["photo"], removed: false, history: history))
    }
}
