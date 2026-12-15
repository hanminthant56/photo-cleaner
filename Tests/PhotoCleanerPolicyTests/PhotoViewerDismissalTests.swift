import XCTest
@testable import PhotoCleanerPolicies

final class PhotoViewerDismissalTests: XCTestCase {
    func testSmallSlowDragsStayOpenAcrossPhoneSizes() {
        for height in [390.0, 800.0, 1000.0] {
            for distance in [8.0, 30.0, 72.0, 100.0] {
                XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0,
                    vertical: distance, predictedVertical: distance, viewportHeight: height))
            }
        }
    }
    func testDeliberatePullAndSubstantialFlickClose() {
        XCTAssertTrue(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 20, vertical: 210,
            predictedVertical: 210, viewportHeight: 800))
        XCTAssertTrue(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 10, vertical: 90,
            predictedVertical: 450, viewportHeight: 800))
    }
    func testTinyFlickHorizontalUpwardAndReversedDragsStayOpen() {
        XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0, vertical: 25,
            predictedVertical: 700, viewportHeight: 800))
        XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 250, vertical: 210,
            predictedVertical: 500, viewportHeight: 800))
        XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0, vertical: -100,
            predictedVertical: -300, viewportHeight: 800))
        XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0, vertical: 220,
            predictedVertical: 80, viewportHeight: 800))
    }
    func testUnknownViewportUsesConservativeFallback() {
        XCTAssertFalse(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0, vertical: 100,
            predictedVertical: 100, viewportHeight: 0))
        XCTAssertTrue(PhotoViewerDismissalPolicy.shouldDismiss(horizontal: 0, vertical: 160,
            predictedVertical: 160, viewportHeight: 0))
    }
}
