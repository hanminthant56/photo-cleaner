import XCTest
@testable import PhotoCleanerPolicies

final class GridSelectionTests: XCTestCase {
    private let ids = (0..<10).map(String.init)
    func testPaintingAddsOnlyTheAnchoredRangeAndPreservesOtherSelection() {
        let original: Set<String> = ["8"]
        let painted = GridSelectionPolicy.paint(current: original, baseline: original, ids: ids,
            anchor: 2, previous: nil, end: 5, adding: true)
        XCTAssertEqual(painted, ["2", "3", "4", "5", "8"])
    }
    func testReversingRestoresOriginalMixedSelection() {
        let original: Set<String> = ["4", "8"]
        let extended = GridSelectionPolicy.paint(current: original, baseline: original, ids: ids,
            anchor: 2, previous: nil, end: 6, adding: true)
        let reversed = GridSelectionPolicy.paint(current: extended, baseline: original, ids: ids,
            anchor: 2, previous: 6, end: 3, adding: true)
        XCTAssertEqual(reversed, ["2", "3", "4", "8"])
    }
    func testDeselectingAndReversingDoesNotSelectOriginallyUnselectedItems() {
        let original: Set<String> = ["2", "4", "8"]
        let removed = GridSelectionPolicy.paint(current: original, baseline: original, ids: ids,
            anchor: 2, previous: nil, end: 6, adding: false)
        XCTAssertEqual(removed, ["8"])
        let reversed = GridSelectionPolicy.paint(current: removed, baseline: original, ids: ids,
            anchor: 2, previous: 6, end: 3, adding: false)
        XCTAssertEqual(reversed, ["4", "8"])
    }
    func testCrossingTheAnchorAndAppendingPagesKeepSelectionCorrect() {
        let original: Set<String> = ["8"]
        let initial = GridSelectionPolicy.paint(current: original, baseline: original, ids: Array(ids.prefix(7)),
            anchor: 3, previous: nil, end: 6, adding: true)
        let extended = GridSelectionPolicy.paint(current: initial, baseline: original, ids: ids,
            anchor: 3, previous: 6, end: 9, adding: true)
        XCTAssertEqual(extended, ["3", "4", "5", "6", "7", "8", "9"])
        let crossed = GridSelectionPolicy.paint(current: extended, baseline: original, ids: ids,
            anchor: 3, previous: 9, end: 1, adding: true)
        XCTAssertEqual(crossed, ["1", "2", "3", "8"])
    }
    func testInvalidEndpointsLeaveSelectionUntouched() {
        let original: Set<String> = ["2"]
        XCTAssertEqual(GridSelectionPolicy.paint(current: original, baseline: original, ids: ids,
            anchor: 0, previous: nil, end: 99, adding: true), original)
    }
}
