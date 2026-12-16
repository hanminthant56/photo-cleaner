// swift-tools-version: 5.9
import PackageDescription

// Foundation-only policies can be tested without an iOS SDK or code signing.
let package = Package(
    name: "PhotoCleanerPolicies",
    products: [.library(name: "PhotoCleanerPolicies", targets: ["PhotoCleanerPolicies"])],
    targets: [
        .target(name: "PhotoCleanerPolicies", path: "PhotoCleaner",
                exclude: ["AlbumEvidence.mlmodel", "ContentView.swift", "PhotoCleanerApp.swift", "Assets.xcassets", "Localizable.xcstrings", "InfoPlist.xcstrings", "PrivacyInfo.xcprivacy", "BackgroundInfo.plist"],
                sources: ["OnThisDay.swift", "Localization.swift"]),
        .testTarget(name: "PhotoCleanerPolicyTests", dependencies: ["PhotoCleanerPolicies"],
                    path: "Tests/PhotoCleanerPolicyTests")
    ]
)
