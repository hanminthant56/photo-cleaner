import XCTest
@testable import PhotoCleanerPolicies

final class UtilityScanScheduleTests: XCTestCase {
    func testEarlyCoverageWithoutDroppingPhotosOrReorderingCachedOCR() {
        var smart = UtilityResumePlan(checks: [], smart: true)
        var text = UtilityResumePlan(checks: .text)
        for i in 0..<64 {
            smart.include(i, smartReady: false, cameraReady: true, completed: [], pendingText: false)
            text.include(i, smartReady: false, cameraReady: true, completed: i < 5 ? .text : [], pendingText: i == 4)
        }
        smart.interleaveBursts { $0 < 50 ? 1000 : 500 }
        text.interleaveBursts { $0 < 50 ? 1000 : 500 }
        XCTAssertEqual(Array(smart.previews.prefix(6)), [0, 1, 2, 50, 51, 52])
        XCTAssertEqual(smart.previews.sorted(), Array(0..<64))
        XCTAssertEqual(Array(text.previews.prefix(6)), [5, 6, 7, 50, 51, 52])
        XCTAssertEqual(text.details, [4])
        XCTAssertEqual(text.previews.sorted(), Array(5..<64))
    }

    func testOrdinaryChronologyAndUndatedImagesRemainStable() {
        for size in [0, 1, 4, 64, 512] {
            var plan = UtilityResumePlan(checks: .qr)
            for i in 0..<size {
                plan.include(i, smartReady: false, cameraReady: true, completed: [], pendingText: false)
            }
            plan.interleaveBursts { _ in nil }
            XCTAssertEqual(plan.previews, Array(0..<size))
            plan.interleaveBursts { -Double($0 * 10) }
            XCTAssertEqual(plan.previews, Array(0..<size))
        }
    }

    func testFirstRowsPublishPerAlbumThenBatch() {
        var policy = MatchPublication()
        for _ in 1...3 {
            XCTAssertTrue(policy.record([.nature]))
            policy.published()
        }
        for _ in 4...12 {
            XCTAssertFalse(policy.record([.nature]))
            XCTAssertLessThan(policy.interval, 0.2)
            policy.published()
        }
        XCTAssertFalse(policy.record([.nature]))
        XCTAssertEqual(policy.interval, 1)
        XCTAssertTrue(policy.record([.pets]))
        XCTAssertFalse(policy.record([]))
    }

    func testCloseAndReopenRestoresCompletedAndPendingWork() {
        var quick = UtilityResumePlan(checks: [])
        var focused = UtilityResumePlan(checks: .text)
        for index in 0..<3600 {
            // 200 completed, 8 waiting only on OCR, and 92 quick-only photos.
            let completed: AdvancedChecks = index < 208 ? .all : []
            focused.include(index, smartReady: index < 300, cameraReady: index < 300,
                            completed: completed, pendingText: (200..<208).contains(index))
            quick.include(index, smartReady: index < 300, cameraReady: index < 300,
                          completed: completed, pendingText: (200..<208).contains(index))
        }
        XCTAssertEqual(3600 - quick.schedule().outstanding, 300)
        XCTAssertTrue(quick.details.isEmpty)
        var queue = focused.schedule()
        XCTAssertEqual(3600 - queue.outstanding, 200)
        XCTAssertEqual(focused.previews.first, 208)
        XCTAssertEqual(focused.details, Array(200..<208))
        XCTAssertEqual(queue.next(focus: .receipts), .preview(0))
        queue.deferDetail(focused.previews[0])
        XCTAssertEqual(3600 - queue.outstanding, 200)
        XCTAssertEqual(queue.next(focus: .receipts), .detail(200))
        XCTAssertEqual(3600 - queue.outstanding, 201)
    }

    func testPendingTextOnlyDoesNotRequestAnotherPreview() {
        var plan = UtilityResumePlan(checks: .text)
        plan.include(0, smartReady: true, cameraReady: true, completed: .all, pendingText: false)
        plan.include(1, smartReady: true, cameraReady: true, completed: .text, pendingText: true)
        var queue = plan.schedule()
        XCTAssertEqual(queue.next(focus: nil), .detail(1))
        XCTAssertEqual(queue.outstanding, 0)
        XCTAssertNil(queue.next(focus: nil))
    }

    func testFocusChangesWithoutRestarting() {
        var queue = UtilityScanSchedule(count: 4)
        XCTAssertEqual(queue.next(focus: .pets), .preview(0))
        queue.deferDetail(0)
        XCTAssertEqual(queue.next(focus: .pets), .preview(1))
        queue.deferDetail(1)
        XCTAssertEqual(queue.next(focus: .receipts), .detail(0))
        XCTAssertEqual(queue.next(focus: .receipts), .preview(2))
        XCTAssertEqual(queue.next(focus: .documents), .detail(1))
        XCTAssertEqual(queue.next(focus: nil), .preview(3))
        XCTAssertNil(queue.next(focus: nil))
    }

    func testMissingSmartCacheOnlyRetriesInSmartAlbums() {
        var quick = UtilityResumePlan(checks: [])
        var smart = UtilityResumePlan(checks: [], smart: true)
        var text = UtilityResumePlan(checks: .text)
        for i in 0..<6 {
            quick.include(i, smartReady: false, cameraReady: true, completed: [], pendingText: true)
            smart.include(i, smartReady: i < 2, cameraReady: true, completed: [], pendingText: false)
            text.include(i, smartReady: false, cameraReady: true, completed: .text, pendingText: i == 3)
        }
        XCTAssertEqual(quick.schedule().outstanding, 0)
        XCTAssertEqual(smart.previews, [2, 3, 4, 5])
        XCTAssertTrue(text.previews.isEmpty)
        XCTAssertEqual(text.details, [3])
    }

    func testResumedPendingFlagsDrainOnceWithMonotonicCounts() {
        for count in [0, 1, 5, 101, 2000] {
            var queue = UtilityScanSchedule(count: count)
            let pending = Set((0..<count).filter { $0 % 3 != 0 })
            var completed = Set<Int>()
            var previews: [Int] = []
            while let job = queue.next(focus: .qrCodes) {
                switch job {
                case .preview(let index):
                    previews.append(index)
                    if pending.contains(index) { queue.deferDetail(index) }
                    else { XCTAssertTrue(completed.insert(index).inserted) }
                case .detail(let index):
                    XCTAssertTrue(pending.contains(index))
                    XCTAssertTrue(completed.insert(index).inserted)
                }
                XCTAssertEqual(queue.visited - queue.remainingDetails, completed.count)
            }
            XCTAssertEqual(previews, Array(0..<count))
            XCTAssertEqual(completed.count, count)
            XCTAssertEqual(queue.remainingDetails, 0)
        }
    }

    func testLiveOrderPreservesLoadedItemsAndDropsMissingIDs() {
        XCTAssertEqual(UtilityScanSchedule.stableOrder(visible: ["b", "removed", "a"], incoming: ["new", "a", "b", "c"]),
                       ["b", "a", "new", "c"])
    }

    func testIncrementalMergeMatchesCaptureOrder() {
        let dates: [String: Double] = ["a": 5, "b": 5, "c": 6, "d": 3, "e": 7]
        let merged = UtilityAlbumOrder.merging(["a", "removed", "d", "e"], changed: ["removed", "c", "b", "e"]) { dates[$0] }
        XCTAssertEqual(merged, ["e", "c", "a", "b", "d"])
    }
}
