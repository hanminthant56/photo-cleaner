import XCTest
@testable import PhotoCleanerPolicies

final class SwipeMediaModeTests: XCTestCase {
    func testAllPhotosIncludesPhotosAndVideosOnly() {
        XCTAssertTrue(SwipeReviewMode.all.includes(media: .photo))
        XCTAssertTrue(SwipeReviewMode.all.includes(media: .video))
        XCTAssertFalse(SwipeReviewMode.all.includes(media: .other))
    }

    func testPhotosIncludesStillAndLivePhotoMediaAsWellAsScreenshots() {
        // PhotoKit classifies Live Photos as images with a Live subtype.
        XCTAssertTrue(SwipeReviewMode.photos.includes(media: .photo))
        XCTAssertTrue(SwipeReviewMode.photos.includes(media: .photo, isScreenshot: true))
        XCTAssertFalse(SwipeReviewMode.photos.includes(media: .video))
        XCTAssertFalse(SwipeReviewMode.photos.includes(media: .other))
    }

    func testVideosIncludesScreenRecordings() {
        XCTAssertTrue(SwipeReviewMode.videos.includes(media: .video))
        XCTAssertTrue(SwipeReviewMode.videos.includes(media: .video, isScreenRecording: true))
        XCTAssertFalse(SwipeReviewMode.videos.includes(media: .photo))
    }

    func testScreenCapturesIncludesScreenshotsAndRecordingsButNotOrdinaryMedia() {
        let mode = SwipeReviewMode.screenCaptures
        XCTAssertTrue(mode.includes(media: .photo, isScreenshot: true))
        XCTAssertTrue(mode.includes(media: .video, isScreenRecording: true))
        XCTAssertFalse(mode.includes(media: .photo))
        XCTAssertFalse(mode.includes(media: .video))
        XCTAssertFalse(mode.includes(media: .photo, isScreenRecording: true))
        XCTAssertFalse(mode.includes(media: .video, isScreenshot: true))
        XCTAssertFalse(mode.includes(media: .other, isScreenshot: true, isScreenRecording: true))
    }

    func testBrowseModesDoNotCreateIndependentDateReviewHistory() {
        let today = OnThisDayScope()
        for mode in [SwipeReviewMode.all, .photos, .videos, .screenCaptures] {
            XCTAssertFalse(mode.usesDateScope)
            XCTAssertNil(mode.reviewKey(for: today, captureDate: Date()))
        }
        XCTAssertTrue(SwipeReviewMode.onThisDay.usesDateScope)
        XCTAssertTrue(SwipeReviewMode.weekAgo.usesDateScope)
    }
}
