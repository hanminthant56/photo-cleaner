import XCTest
@testable import PhotoCleanerPolicies

final class LocalizationTests: XCTestCase {
    func testSystemLanguageUsesFirstPreferenceAndEnglishFallback() {
        let cases: [([String], AppLanguage)] = [
            (["en-GB"], .english), (["my-MM"], .myanmar),
            (["ja-JP"], .japanese), (["zh-Hans-CN"], .chinese),
            (["zh-Hant-TW"], .chinese), (["zh_HK"], .chinese),
            (["fr-FR", "ja-JP"], .english), ([], .english)
        ]
        for (preferences, expected) in cases {
            XCTAssertEqual(AppLanguage.resolve("system", preferredLanguages: preferences), expected)
        }
    }

    func testExplicitChoiceOverridesSystemAndInvalidChoiceUsesSystem() {
        for language in AppLanguage.allCases where language != .system {
            XCTAssertEqual(AppLanguage.resolve(language.rawValue, preferredLanguages: ["fr"]), language)
        }
        XCTAssertEqual(AppLanguage.resolve(nil, preferredLanguages: ["ja"]), .japanese)
        XCTAssertEqual(AppLanguage.resolve("invalid", preferredLanguages: ["my"]), .myanmar)
        XCTAssertEqual(AppLanguage.resolve("invalid", preferredLanguages: ["de"]), .english)
    }

    func testInterpolationKeepsUserDataOutOfTranslationKeys() {
        let album = "Summer %@ / 100% 日本語"
        let message: L10n.Message = "Add to \(album) · \(4)"
        XCTAssertEqual(message.key, "Add to %@ · %@")
        XCTAssertEqual(message.arguments, [album, "4"])
        // This test key is deliberately absent from the app catalog.
        XCTAssertEqual(L10n.text(message), "Add to \(album) · 4")
    }
}
