import Foundation

/// Stable codes are stored independently of translated labels and review data.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", myanmar = "my", japanese = "ja", chinese = "zh-Hans"
    static let preferenceKey = "PhotoCleaner.language.v1"
    var id: String { rawValue }
    var nativeName: String {
        switch self {
        case .system: return L10n.text("System Language")
        case .english: return "English"
        case .myanmar: return "မြန်မာ"
        case .japanese: return "日本語"
        case .chinese: return "简体中文"
        }
    }
    static func resolve(_ stored: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        let choice = stored.flatMap(Self.init(rawValue:)) ?? .system
        guard choice == .system else { return choice }
        // Follow the first system language. Unsupported languages use English,
        // rather than selecting a lower-priority language from the device list.
        switch preferredLanguages.first?.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").first {
        case "my": return .myanmar
        case "ja": return .japanese
        case "zh": return .chinese
        default: return .english
        }
    }
    var locale: Locale { Locale(identifier: self == .system ? "en" : rawValue) }
}

/// A literal keeps its translation key separate from user data. Interpolated
/// album names, filenames and errors are inserted only after translation.
enum L10n {
    struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        let key: String
        let arguments: [String]
        init(stringLiteral value: String) { key = value; arguments = [] }
        init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key; arguments = stringInterpolation.arguments
        }
        struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []
            init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity)
                arguments.reserveCapacity(interpolationCount)
            }
            mutating func appendLiteral(_ literal: String) { key += literal }
            mutating func appendInterpolation<T>(_ value: T) {
                key += "%@"; arguments.append(String(describing: value))
            }
        }
    }

    static var language: AppLanguage {
        AppLanguage.resolve(UserDefaults.standard.string(forKey: AppLanguage.preferenceKey))
    }
    static var locale: Locale { language.locale }
    private static let bundles: [AppLanguage: Bundle] = {
        var result: [AppLanguage: Bundle] = [:]
        for language in AppLanguage.allCases where language != .system {
            if let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
               let bundle = Bundle(path: path) { result[language] = bundle }
        }
        return result
    }()
    static func key(_ key: String) -> String {
        let bundle = bundles[language] ?? bundles[.english] ?? Bundle.main
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }
    static func text(_ message: Message) -> String {
        guard !message.arguments.isEmpty else { return key(message.key) }
        let translated = key(message.key)
        // Component assembly avoids interpreting percent signs in user data.
        var parts = translated.components(separatedBy: "%@")
        if parts.count != message.arguments.count + 1 {
            parts = message.key.components(separatedBy: "%@")
        }
        var result = parts[0]
        for (index, argument) in message.arguments.enumerated() {
            result += argument + parts[index + 1]
        }
        return result
    }
}
