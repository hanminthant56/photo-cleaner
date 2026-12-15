import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class PhotoPreparationTests: XCTestCase {
    func testOpeningAnUnfinishedCollectionStartsWithoutTheLaunchDelay() {
        XCTAssertTrue(PhotoPreparationPolicy.shouldStart(running: false, finished: false,
            unavailable: 0, onDemand: true, lastFinished: nil, now: Date()))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: true, finished: false,
            unavailable: 0, onDemand: true, lastFinished: nil, now: Date()))
    }
    func testUnavailablePreviewsCanRetryOnReopenAfterCooldown() {
        let completed = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, onDemand: true, lastFinished: completed, now: completed.addingTimeInterval(29)))
        XCTAssertTrue(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, onDemand: true, lastFinished: completed, now: completed.addingTimeInterval(30)))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, onDemand: false, lastFinished: completed, now: completed.addingTimeInterval(60)))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 0, onDemand: true, lastFinished: completed, now: completed.addingTimeInterval(60)))
    }
    func testLateScanCannotEraseNewerActivityButCanUpdateOtherCategories() {
        var versions = PhotoUtilitySnapshotVersions()
        XCTAssertEqual(versions.accept(5, for: [.recentlyViewed]), [.recentlyViewed])
        let accepted = versions.accept(4, for: PhotoUtility.allCases)
        XCTAssertFalse(accepted.contains(.recentlyViewed))
        XCTAssertTrue(accepted.contains(.receipts))
        XCTAssertTrue(accepted.contains(.recentlyShared))
        XCTAssertEqual(versions.accept(6, for: [.recentlyViewed]), [.recentlyViewed])
    }
    func testManualCorrectionsAndClearedHistoryRejectOlderSnapshots() {
        var versions = PhotoUtilitySnapshotVersions()
        _ = versions.accept(10, for: [.documents, .recentlyShared])
        XCTAssertTrue(versions.accept(9, for: [.documents, .recentlyShared]).isEmpty)
        XCTAssertEqual(versions.accept(11, for: [.documents]), [.documents])
        XCTAssertEqual(versions.accept(8, for: [.qrCodes]), [.qrCodes])
    }
}
