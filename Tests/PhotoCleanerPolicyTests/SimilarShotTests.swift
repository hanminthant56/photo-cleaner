import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class SimilarShotTests: XCTestCase {
    func testOnlyCompletedUnchangedComparisonsCanBeReused() {
        let saved = Data([1, 2])
        XCTAssertTrue(SimilarShotCandidatePolicy.canReuse(previous: saved, current: saved, groupIntact: true))
        XCTAssertFalse(SimilarShotCandidatePolicy.canReuse(previous: saved, current: Data([1, 3]), groupIntact: true))
        XCTAssertFalse(SimilarShotCandidatePolicy.canReuse(previous: saved, current: saved, groupIntact: false))
        XCTAssertFalse(SimilarShotCandidatePolicy.canReuse(previous: nil, current: saved, groupIntact: true))
        XCTAssertFalse(SimilarShotCandidatePolicy.canReuse(previous: nil, current: nil, groupIntact: true))
    }

    func testRestoredPairMustStillExistAfterLibraryChanges() {
        var clusters = SimilarShotClusters([["a", "b"], ["c", "d"]])
        XCTAssertTrue(clusters.containsPair("a", "b"))
        XCTAssertFalse(clusters.containsPair("a", "c"))
        XCTAssertFalse(clusters.containsPair("missing", "other"))
        clusters.link("b", "c")
        XCTAssertTrue(clusters.containsPair("a", "d"))
    }

    func testCandidateFilterRequiresComparableContentAndGeometry() {
        XCTAssertTrue(SimilarShotCandidatePolicy.accepts(hash: 0, ratio: 0.75, screenshot: false,
            otherHash: 0xFFFF, otherRatio: 0.76, otherScreenshot: false))
        XCTAssertFalse(SimilarShotCandidatePolicy.accepts(hash: 0, ratio: 0.75, screenshot: false,
            otherHash: 0x1FFFF, otherRatio: 0.75, otherScreenshot: false))
        XCTAssertFalse(SimilarShotCandidatePolicy.accepts(hash: 1, ratio: 0.75, screenshot: false,
            otherHash: 1, otherRatio: 0.75, otherScreenshot: true))
        XCTAssertFalse(SimilarShotCandidatePolicy.accepts(hash: 1, ratio: 0.75, screenshot: false,
            otherHash: 1, otherRatio: 1.5, otherScreenshot: false))
        XCTAssertFalse(SimilarShotCandidatePolicy.accepts(hash: 1, ratio: .nan, screenshot: false,
            otherHash: 1, otherRatio: 0.75, otherScreenshot: false))
    }
    func testHashBandsDoNotCollideAcrossPositions() {
        XCTAssertEqual(SimilarShotCandidatePolicy.bandKeys(0), (0..<8).map { UInt64($0 * 256) })
        XCTAssertEqual(Set(SimilarShotCandidatePolicy.bandKeys(.max)).count, 8)
    }
    func testConnectingGroupsNeverDuplicatesAPhoto() {
        var clusters = SimilarShotClusters([["a", "b"], ["c", "d"]])
        XCTAssertTrue(clusters.link("b", "c"))
        XCTAssertFalse(clusters.link("a", "d"))
        XCTAssertFalse(clusters.link("a", "a"))
        XCTAssertEqual(clusters.groups.filter { !$0.isEmpty }, [Set(["a", "b", "c", "d"])])
    }
    func testOverlappingSavedGroupsAreMergedAndNewMatchesExtendThem() {
        var clusters = SimilarShotClusters([["a", "b"], ["b", "c"], [], ["d"]])
        XCTAssertTrue(clusters.link("c", "e"))
        let members = clusters.groups.flatMap { $0 }
        XCTAssertEqual(Set(members), Set(["a", "b", "c", "e"]))
        XCTAssertEqual(members.count, Set(members).count)
    }
}
