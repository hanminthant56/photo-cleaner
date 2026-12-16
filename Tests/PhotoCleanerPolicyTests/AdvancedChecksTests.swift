import XCTest
@testable import PhotoCleanerPolicies

final class AdvancedChecksTests: XCTestCase {
    func testQuickPassDoesNotScheduleAdvancedRecognition() {
        XCTAssertTrue(AdvancedChecks.requested(foreground: true, source: nil).isEmpty)
        for source in SwipeUtilitySource.all {
            XCTAssertTrue(AdvancedChecks.requested(foreground: false, source: source).isEmpty)
        }
        for kind in PhotoUtility.smart + [.cameraPhotos, .recentlyViewed, .recentlyShared] {
            XCTAssertTrue(AdvancedChecks.requested(foreground: true, source: .category(kind)).isEmpty)
        }
        XCTAssertTrue(AdvancedChecks.requested(foreground: true, source: .similarShots).isEmpty)
    }

    func testOnDemandWorkIsIsolatedAndTextIsShared() {
        let documents = AdvancedChecks.requested(foreground: true, source: .category(.documents))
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

    func testBackgroundGrantsAndLaunchAreAlwaysMetadataOnly() {
        for source in SwipeUtilitySource.all {
            XCTAssertEqual(ScanDemand.current(foreground: false, source: source), .metadata)
        }
        XCTAssertEqual(ScanDemand.current(foreground: true, source: nil), .metadata)
        XCTAssertEqual(ScanDemand.current(foreground: true, source: .category(.cameraPhotos)), .metadata)
    }

    func testRecognitionRequiresItsVisibleAlbum() {
        for kind in PhotoUtility.smart {
            XCTAssertEqual(ScanDemand.current(foreground: true, source: .category(kind)), .smart)
        }
        XCTAssertEqual(ScanDemand.current(foreground: true, source: .similarShots), .similar)
        for kind in [PhotoUtility.documents, .receipts] {
            XCTAssertEqual(ScanDemand.current(foreground: true, source: .category(kind)), .advanced(.text))
        }
        XCTAssertEqual(ScanDemand.current(foreground: true, source: .category(.qrCodes)), .advanced(.qr))
        XCTAssertEqual(ScanDemand.current(foreground: true, source: .category(.handwriting)), .advanced(.handwriting))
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
