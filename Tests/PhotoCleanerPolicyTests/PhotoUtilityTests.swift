import XCTest
import Foundation
@testable import PhotoCleanerPolicies

final class PhotoUtilityTests: XCTestCase {
    func testReadAheadBoundsAndResumeWithCacheHits() async {
        var window = ScanReadAhead<Int>(capacity: 3)
        var started: [Int] = []
        for index in 4..<12 {
            window.fill(from: index, count: 12) { position in
                started.append(position)
                if position.isMultiple(of: 3) { return nil }
                return Task { position }
            }
            XCTAssertEqual(started.last, min(11, index + 2))
            let value = await window.take(index)?.value
            XCTAssertEqual(value, index.isMultiple(of: 3) ? nil : index)
        }
        XCTAssertEqual(started, Array(4..<12))
    }

    func testReadAheadCancelsOutstandingJobs() async {
        var window = ScanReadAhead<Bool>(capacity: 2)
        window.fill(from: 0, count: 100) { _ in
            Task {
                try? await Task.sleep(for: .seconds(2))
                return Task.isCancelled
            }
        }
        window.cancel()
        for index in 0..<2 {
            let cancelled = await window.take(index)?.value
            XCTAssertEqual(cancelled, true)
        }
        XCTAssertNil(window.take(2))
    }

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
    func testReceiptPricesWithSuffixesAndSpacedCharacters() {
        for lines in [["小 計", "消費税", "合 計", "１，２８０ 円"], ["領 収 証", "350円"],
                      ["收據", "108元"], ["Receipt", "15,000 MMK"], ["VAT", "Total", "€ 9,50"]] {
            let result = UtilityClassificationPolicy.categories(lines: lines, textRegions: 1,
                coverage: 0.01, pageRectangle: false, labels: [:], hasQR: false)
            XCTAssertTrue(result.contains(.receipts), "\(lines)")
            XCTAssertTrue(result.contains(.documents))
            XCTAssertFalse(result.contains(.qrCodes))
        }
    }

    func testReceiptNeedsMoreThanOneGenericPriceOrAnInvoiceReference() {
        for lines in [["Total", "¥ 500"], ["Invoice #1234"], ["Totally", "Taxi", "1,000円", "2,000円"]] {
            XCTAssertFalse(UtilityClassificationPolicy.categories(lines: lines, textRegions: 1,
                coverage: 0, pageRectangle: false, labels: [:], hasQR: false).contains(.receipts))
        }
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
    func testCameraCaptureAndHistoryAreNeverInferredFromImageLabels() {
        let labels = UtilityClassificationPolicy.categories(lines: [], textRegions: 0, coverage: 0,
            pageRectangle: false, labels: ["camera": 1, "photo": 1], hasQR: false)
        XCTAssertFalse(labels.contains(.cameraPhotos))
        XCTAssertFalse(labels.contains(.recentlyViewed))
        XCTAssertFalse(labels.contains(.recentlyShared))
        XCTAssertTrue(PhotoUtility.cameraPhotos.analyzesPhotos)
        XCTAssertTrue(PhotoUtility.receipts.analyzesPhotos)
        XCTAssertEqual(Set(PhotoUtility.allCases.map(\.rawValue)).count, 15)
    }
    func testCameraPhotosUseCaptureMetadataWithoutClaimingOwnership() {
        XCTAssertTrue(CameraPhotoPolicy.matches(make: "Apple", model: "iPhone 15", isScreenshot: false))
        XCTAssertTrue(CameraPhotoPolicy.matches(make: "Canon", model: nil, isScreenshot: false))
        XCTAssertTrue(CameraPhotoPolicy.matches(make: nil, model: "ILCE-7M4", isScreenshot: false))
        XCTAssertFalse(CameraPhotoPolicy.matches(make: "Apple", model: "iPhone 15", isScreenshot: true))
        XCTAssertFalse(CameraPhotoPolicy.matches(make: nil, model: nil, isScreenshot: false))
        XCTAssertFalse(CameraPhotoPolicy.matches(make: "  ", model: "\n", isScreenshot: false))
        XCTAssertFalse(CameraPhotoPolicy.matches(make: "Unknown", model: "N/A", isScreenshot: false))
        XCTAssertEqual(PhotoUtility.cameraPhotos.rawValue, "cameraPhotos")
        XCTAssertEqual(PhotoUtility.cameraPhotos.title, "Camera Photos")
        XCTAssertNil(PhotoUtility(rawValue: "capturedByMe"))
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
