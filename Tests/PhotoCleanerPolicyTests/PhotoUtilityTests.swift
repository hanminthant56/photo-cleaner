import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class PhotoUtilityTests: XCTestCase {
    func testQRNeedsAnActualBarcodeObservation() {
        XCTAssertEqual(UtilityClassificationPolicy.categories(lines: ["scan QR here"], textRegions: 1,
            coverage: 0.01, pageRectangle: false, labels: [:], hasQR: false), [])
        XCTAssertEqual(UtilityClassificationPolicy.categories(lines: [], textRegions: 0,
            coverage: 0, pageRectangle: false, labels: [:], hasQR: true), [.qrCodes])
    }
    func testReceiptRequiresCommercialEvidenceAndAmounts() {
        let labels = UtilityClassificationPolicy.categories(lines: ["Receipt", "$12.50", "Tax $1.00", "Total $13.50"],
            textRegions: 4, coverage: 0.2, pageRectangle: true, labels: [:], hasQR: false)
        XCTAssertTrue(labels.contains(.receipts))
        XCTAssertTrue(labels.contains(.documents))
        XCTAssertFalse(labels.contains(.handwriting))
        let ordinary = UtilityClassificationPolicy.categories(lines: ["Total happiness", "A day to remember"],
            textRegions: 2, coverage: 0.1, pageRectangle: false, labels: [:], hasQR: false)
        XCTAssertFalse(ordinary.contains(.receipts))
    }
    func testJapaneseAndChineseReceiptMarkers() {
        for lines in [["領収書", "合計 ￥1200"], ["收据", "合计 ￥300"]] {
            XCTAssertTrue(UtilityClassificationPolicy.categories(lines: lines, textRegions: 2,
                coverage: 0.1, pageRectangle: false, labels: [:], hasQR: false).contains(.receipts))
        }
    }
    func testTextOnAPageCanSuggestADocumentWithoutInventingHandwriting() {
        let result = UtilityClassificationPolicy.categories(lines: ["hello", "world", "sample"], textRegions: 4,
            coverage: 0.2, pageRectangle: true, labels: [:], hasQR: false)
        XCTAssertTrue(result.contains(.documents))
        XCTAssertFalse(result.contains(.handwriting))
    }
    func testHandwritingNeedsPositiveClassifierEvidence() {
        let result = UtilityClassificationPolicy.categories(lines: [], textRegions: 0,
            coverage: 0, pageRectangle: false, labels: ["handwriting": 0.8], hasQR: false)
        XCTAssertEqual(result, [.handwriting])
        XCTAssertFalse(UtilityClassificationPolicy.categories(lines: [], textRegions: 0,
            coverage: 0, pageRectangle: false, labels: ["handwriting": 0.1], hasQR: false).contains(.handwriting))
    }
    func testHistoryAndOwnershipAreNeverInferredFromImageLabels() {
        let labels = UtilityClassificationPolicy.categories(lines: [], textRegions: 0, coverage: 0,
            pageRectangle: false, labels: ["camera": 1, "photo": 1], hasQR: false)
        XCTAssertFalse(labels.contains(.capturedByMe))
        XCTAssertFalse(labels.contains(.recentlyViewed))
        XCTAssertFalse(labels.contains(.recentlyShared))
        XCTAssertFalse(PhotoUtility.capturedByMe.analyzesPhotos)
        XCTAssertTrue(PhotoUtility.receipts.analyzesPhotos)
        XCTAssertEqual(Set(PhotoUtility.allCases.map(\.rawValue)).count, 7)
    }
    func testHistoryRevisitsMoveToTheFrontWithoutDuplicates() {
        let result = UtilityHistoryPolicy.record(["a": 1, "b": 2], ids: ["a", "a", "c"], at: 3, limit: 2)
        XCTAssertEqual(result, ["a": 3, "c": 3])
        XCTAssertEqual(UtilityHistoryPolicy.record(result, ids: [], at: 4, limit: 0), [:])
    }
    func testBatchHistoryLimitIsDeterministic() {
        let ids = (0..<250).map { String(format: "%03d", $0) }
        let result = UtilityHistoryPolicy.record([:], ids: Array(ids.reversed()), at: 1)
        XCTAssertEqual(result.count, 200)
        XCTAssertEqual(Set(result.keys), Set(ids.prefix(200)))
    }

    func testReceiptKeywordsDoNotMatchInsideUnrelatedWords() {
        let labels = UtilityClassificationPolicy.categories(lines: ["Totally lovely", "Taxi 12.50", "Another 10.00"],
            textRegions: 3, coverage: 0.1, pageRectangle: false, labels: [:], hasQR: false)
        XCTAssertFalse(labels.contains(.receipts))
    }

}
