import XCTest
@testable import PhotoCleanerPolicies

final class UtilityScanScheduleTests: XCTestCase {
    func testUnplugAndReconnectRestoresCompletedAndPendingWork() {
        var quick = UtilityResumePlan(checks: [])
        var plugged = UtilityResumePlan(checks: .all)
        for index in 0..<3600 {
            // 200 completed, 8 waiting only on OCR, and 92 quick-only photos.
            let completed: AdvancedChecks = index < 208 ? .all : []
            plugged.include(index, smartReady: index < 300, cameraReady: index < 300,
                            completed: completed, pendingText: (200..<208).contains(index))
            quick.include(index, smartReady: index < 300, cameraReady: index < 300,
                          completed: completed, pendingText: (200..<208).contains(index))
        }
        XCTAssertEqual(3600 - quick.schedule().outstanding, 300)
        XCTAssertTrue(quick.advancedRemaining)
        XCTAssertTrue(quick.details.isEmpty)
        var queue = plugged.schedule()
        XCTAssertEqual(3600 - queue.outstanding, 200)
        XCTAssertEqual(plugged.previews.first, 208)
        XCTAssertEqual(plugged.details, Array(200..<208))
        XCTAssertEqual(queue.next(focus: .receipts), .preview(0))
        queue.deferDetail(plugged.previews[0])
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

    func testIdleChargingBringsTextForward() {
        var queue = UtilityScanSchedule(count: 12)
        XCTAssertEqual(queue.next(focus: nil), .preview(0))
        queue.deferDetail(0)
        XCTAssertEqual(queue.next(focus: nil), .preview(1))
        XCTAssertEqual(queue.next(focus: nil), .preview(2))
        var charging = queue
        XCTAssertEqual(charging.next(focus: nil, charging: true), .detail(0))
        XCTAssertEqual(queue.next(focus: nil), .preview(3))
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
