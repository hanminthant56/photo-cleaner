import XCTest
@testable import PhotoCleanerPolicies

final class AdvancedChecksTests: XCTestCase {
    func testUnpluggedQuickPassDoesNotScheduleAdvancedRecognition() {
        XCTAssertTrue(AdvancedChecks.requested(charging: false, foreground: true, source: nil).isEmpty)
        for source in SwipeUtilitySource.all {
            XCTAssertTrue(AdvancedChecks.requested(charging: false, foreground: false, source: source).isEmpty)
        }
        for kind in PhotoUtility.smart + [.cameraPhotos, .recentlyViewed, .recentlyShared] {
            XCTAssertTrue(AdvancedChecks.requested(charging: false, foreground: true, source: .category(kind)).isEmpty)
        }
        XCTAssertTrue(AdvancedChecks.requested(charging: false, foreground: true, source: .similarShots).isEmpty)
    }

    func testOnDemandWorkIsIsolatedAndTextIsShared() {
        let documents = AdvancedChecks.requested(charging: false, foreground: true, source: .category(.documents))
        XCTAssertEqual(documents, .text)
        XCTAssertEqual(documents, AdvancedChecks.required(for: .receipts))
        XCTAssertTrue(documents.covers(.documents))
        XCTAssertTrue(documents.covers(.receipts))
        XCTAssertFalse(documents.covers(.qrCodes))
        XCTAssertFalse(documents.covers(.handwriting))
        XCTAssertEqual(AdvancedChecks.required(for: .qrCodes), .qr)
        XCTAssertEqual(AdvancedChecks.required(for: .handwriting), .handwriting)
        XCTAssertEqual(Set(PhotoUtility.allCases.filter { AdvancedChecks.all.covers($0) }),
                       [.receipts, .documents, .qrCodes, .handwriting])
    }

    func testUnpluggingKeepsOnlyTheVisibleAlbumEligible() {
        let source = SwipeUtilitySource.category(.qrCodes)
        XCTAssertEqual(AdvancedChecks.requested(charging: true, foreground: false, source: nil), .all)
        XCTAssertEqual(AdvancedChecks.requested(charging: true, foreground: true, source: source), .all)
        XCTAssertEqual(AdvancedChecks.requested(charging: false, foreground: true, source: source), .qr)
        XCTAssertTrue(AdvancedChecks.requested(charging: false, foreground: false, source: source).isEmpty)
    }

    func testPartialCacheAndMigration() {
        XCTAssertEqual(AdvancedChecks.cached(currentVersion: true, mask: nil), .all)
        XCTAssertTrue(AdvancedChecks.cached(currentVersion: false, mask: nil).isEmpty)
        XCTAssertTrue(AdvancedChecks.cached(currentVersion: false, mask: AdvancedChecks.all.rawValue).isEmpty)
        let cached = AdvancedChecks.cached(currentVersion: true, mask: AdvancedChecks.qr.rawValue)
        XCTAssertTrue(AdvancedChecks.qr.subtracting(cached).isEmpty)
        XCTAssertEqual(AdvancedChecks.all.subtracting(cached), [.text, .handwriting])
        XCTAssertEqual(cached.union(.text).union(.handwriting), .all)
    }
}
