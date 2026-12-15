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
    func testCompletedAlbumStaysCompleteUntilNewPhotoOrExplicitReturn() {
        var history: [String: Set<String>] = ["album": ["one", "two"]]
        let members: Set<String> = ["one", "two", "new"]
        for _ in 0..<3 {
            for id in ["one", "two"] {
                XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: id, albumID: "album",
                    memberIDs: members, removed: false, history: history))
            }
        }
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "new", albumID: "album",
            memberIDs: members, removed: false, history: history))
        AlbumSwipeReviewPolicy.restore(["one", "two"], in: &history)
        for id in ["one", "two"] {
            XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: id, albumID: "album",
                memberIDs: members, removed: false, history: history))
        }
    }

    func testQueueReturnResetsAllAlbumsForOnlyReturnedPhotos() {
        var history: [String: Set<String>] = ["a": ["photo", "other"], "b": ["photo"], "c": ["untouched"]]
        AlbumSwipeReviewPolicy.restore(["photo"], in: &history)
        XCTAssertEqual(history, ["a": ["other"], "c": ["untouched"]])
        AlbumSwipeReviewPolicy.restore([], in: &history)
        XCTAssertEqual(history, ["a": ["other"], "c": ["untouched"]])
    }

    func testUtilitiesHaveIndependentStableReviewKeys() {
        let sources = SwipeUtilitySource.all
        XCTAssertEqual(sources.count, PhotoUtility.allCases.count + 1)
        XCTAssertEqual(Set(sources.map(\.id)).count, sources.count)
        XCTAssertTrue(sources.allSatisfy { $0.id.hasPrefix("keepora-utility/") })
        let receipt = SwipeUtilitySource.category(.receipts).id
        let document = SwipeUtilitySource.category(.documents).id
        var history: [String: Set<String>] = [receipt: ["photo"], "photos-album": ["photo"]]
        XCTAssertFalse(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: receipt,
            memberIDs: ["photo"], removed: false, history: history))
        XCTAssertTrue(AlbumSwipeReviewPolicy.needsReview(id: "photo", albumID: document,
            memberIDs: ["photo"], removed: false, history: history))
        AlbumSwipeReviewPolicy.restore(["photo"], in: &history)
        XCTAssertTrue(history.isEmpty)
    }

    func testSimilarShotsSourceDeduplicatesCardsWithoutChangingOrder() {
        XCTAssertEqual(SwipeUtilitySource.uniqueIDs(["a", "b", "a", "c", "b"]), ["a", "b", "c"])
        XCTAssertEqual(SwipeUtilitySource.uniqueIDs([]), [])
    }

}
