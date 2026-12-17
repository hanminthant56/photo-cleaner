import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class PhotoPreparationTests: XCTestCase {
    func testAutomaticRecognitionYieldsToEveryVisibleUtilityAndThermalPressure() {
        XCTAssertTrue(ScanPacing.normal.allowsIdleRecognition(foreground: true, source: nil))
        XCTAssertFalse(ScanPacing.normal.allowsIdleRecognition(foreground: false, source: nil))
        for state in [ScanPacing.reduced, .lowPower, .cooling] {
            XCTAssertFalse(state.allowsIdleRecognition(foreground: true, source: nil))
        }
        for source in SwipeUtilitySource.all {
            XCTAssertFalse(ScanPacing.normal.allowsIdleRecognition(foreground: true, source: source))
        }
    }

    func testPacingUsesThermalStateAndLowPowerMode() {
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
            XCTAssertFalse(ScanPacing.current(lowPower: true, thermal: state).canRun)
        }
        for state in [ProcessInfo.ThermalState.serious, .critical] {
            XCTAssertFalse(ScanPacing.current(lowPower: false, thermal: state).canRun)
        }
        let cool = ScanPacing.current(lowPower: false, thermal: .nominal)
        let warm = ScanPacing.current(lowPower: false, thermal: .fair)
        XCTAssertTrue(cool.canRun && warm.canRun)
        XCTAssertEqual(cool.capacity(metadata: false), 2)
        XCTAssertEqual(warm.capacity(metadata: false), 1)
        XCTAssertGreaterThan(warm.delayMilliseconds, cool.delayMilliseconds)
    }

    func testFirstPageBoundedAndRemainingPagesCoverEveryAssetOnce() {
        for total in [0, 1, 63, 64, 65, 576, 577, 100_000] {
            var start = 0
            XCTAssertEqual(UtilityResumePlan.pageEnd(start: 0, total: total), min(total, 64))
            while start < total {
                let end = UtilityResumePlan.pageEnd(start: start, total: total)
                guard end > start else { return XCTFail("Page did not advance") }
                XCTAssertLessThanOrEqual(end - start, 512)
                start = end
            }
            XCTAssertEqual(start, total)
        }
    }

    func testBackgroundCoordinatorStartsUnfinishedWorkWithoutDuplicateWorkers() {
        XCTAssertTrue(PhotoPreparationPolicy.shouldStart(running: false, finished: false,
            unavailable: 0, allowRetry: true, lastFinished: nil, now: Date()))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: true, finished: false,
            unavailable: 0, allowRetry: true, lastFinished: nil, now: Date()))
    }
    func testInterruptedPassResumesBeforeTheUnavailablePreviewRetryCooldown() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(PhotoPreparationPolicy.shouldStart(running: false, finished: false,
            unavailable: 2, allowRetry: false, lastFinished: now, now: now))
    }
    func testUnavailablePreviewsCanRetryOnLifecycleResumeAfterCooldown() {
        let completed = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, allowRetry: true, lastFinished: completed, now: completed.addingTimeInterval(29)))
        XCTAssertTrue(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, allowRetry: true, lastFinished: completed, now: completed.addingTimeInterval(30)))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 2, allowRetry: false, lastFinished: completed, now: completed.addingTimeInterval(60)))
        XCTAssertFalse(PhotoPreparationPolicy.shouldStart(running: false, finished: true,
            unavailable: 0, allowRetry: true, lastFinished: completed, now: completed.addingTimeInterval(60)))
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
