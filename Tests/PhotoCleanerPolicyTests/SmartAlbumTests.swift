import XCTest
@testable import PhotoCleanerPolicies

final class SmartAlbumTests: XCTestCase {
    func testTopicOrderAndMultiLabelInput() {
        XCTAssertEqual(PhotoUtility.smart, [.food, .pets, .nature, .vehicles, .buildings, .people, .flowers, .beaches])
        let values = SmartTopics.evidence(["cat": 0.85, "kitten": 0.41, "pet": 0.35, "beach": 0.8, "unknown": 1])
        XCTAssertEqual(values, [0, 0, 0.85, 0.41, 0.8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.8, 0])
        XCTAssertEqual(SmartTopics.evidence([:]), Array(repeating: 0, count: 16))
    }

    func testSmartSwipeSourcesDoNotCollideWithUtilities() {
        let sources = SwipeUtilitySource.all
        XCTAssertEqual(sources.filter(\.isSmart).count, 8)
        XCTAssertEqual(sources.filter { !$0.isSmart }.count, 8)
        XCTAssertEqual(Set(sources.map(\.id)).count, sources.count)
        XCTAssertTrue(PhotoUtility.smart.allSatisfy { $0.analyzesPhotos })
    }

    func testMultipleSubjectsRankBeforePartialAndRelatedMatches() {
        let query = PhotoConceptQuery("Show me my photos of cats wearing headphones")
        let related: [String: Set<String>] = ["cat": ["feline"]]
        XCTAssertEqual(query.score(PhotoConceptQuery.tokens("kitten headphones"), related: related), 6)
        XCTAssertEqual(query.score(["cat"], related: related), 3)
        XCTAssertEqual(query.score(["feline"], related: related), 1)
        XCTAssertEqual(query.score(["beach"], related: related), 0)
        XCTAssertEqual(PhotoConceptQuery("Sunsets near the beach").words, ["sunset", "beach"])
        XCTAssertTrue(PhotoConceptQuery("my photos").words.isEmpty)
    }

    func testReceiptTermsAreRestrictedToCoarseTopics() {
        XCTAssertEqual(PhotoConceptQuery.receiptConcepts(["レストラン", "Han", "Total ¥500", "123-456"]),
                       ["japanese", "restaurant"])
        XCTAssertTrue(PhotoConceptQuery.receiptConcepts(["Alice", "101 Main St", "123-456"]).isEmpty)
        XCTAssertEqual(PhotoConceptQuery("猫 ヘッドホン").words, ["cat", "headphone"])
    }

    #if canImport(CoreML)
    func testCompiledModelAcceptsAlbumEvidence() throws {
        try checkAlbumModel()
    }
    #endif
}

#if canImport(CoreML)
import CoreML
import Foundation

private func checkAlbumModel() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let temporary = try MLModel.compileModel(at: root.appendingPathComponent("PhotoCleaner/AlbumEvidence.mlmodel"))
    defer { try? FileManager.default.removeItem(at: temporary) }
    let model = try MLModel(contentsOf: temporary)
    let input = try MLMultiArray(shape: [16], dataType: .double)
    for (i, value) in SmartTopics.evidence(["dog": 0.91, "face": 1]).enumerated() {
        input[i] = NSNumber(value: value)
    }
    let provider = try MLDictionaryFeatureProvider(dictionary: ["evidence": MLFeatureValue(multiArray: input)])
    let output = try model.prediction(from: provider)
    let scores = try XCTUnwrap(output.featureValue(for: "scores")?.multiArrayValue)
    XCTAssertEqual(scores.count, 8)
    XCTAssertEqual((0..<scores.count).filter { scores[$0].doubleValue > 0.5 }, [1, 5])
}
#endif
