# First App Store upload

This packet prepares the repository for a release. No archive has been compiled, signed, uploaded, or submitted from this Linux environment. The shipping build still needs a successful Xcode Archive and device testing, especially Similar Shots and rotation. Use the Xcode/SDK version currently accepted by App Store Connect; check Apple's upload requirements rather than relying on an old minimum-Xcode recommendation.

## 1. Update and sign on your Mac

Run `git pull origin main` inside the cloned photo-cleaner folder. If local project settings block the pull, save them with `git stash push -m 'Backup local Xcode settings before release update'`, then pull. Keep the stash; do not blindly reapply the entire older project file. After updating, reselect the intended paid developer team in Xcode if needed.

Open PhotoCleaner.xcodeproj. In Xcode → Settings → Accounts, sign in with the Apple Account enrolled in the paid program. In the PhotoCleaner target → Signing & Capabilities, enable Automatically manage signing and select that paid team. Keep the bundle identifier `com.hanminthant.photocleaner` if it belongs to that team and you want to use it for the store app. Do not switch teams or bundle identifiers after creating the store record without checking the consequences.

The current version is 1.0 and build is 1. Increase the build number for each subsequent upload of this version. The repository contains a shared PhotoCleaner scheme whose Archive action uses Release. Personal Apple Account credentials, certificates, private keys and provisioning profiles do not belong in GitHub or chat.

## 2. Test a release build

Use real, disposable test photos and videos, including favorites, Live Photos, similar images and items in multiple albums. Test full and limited Photos access, denied access, launch responsiveness with a large library, four languages, portrait/landscape, video continuity, selection, sharing and every deletion confirmation. Check that protected favorites cannot be deleted. Confirm Apple Photos edits are real and that album-only deletion preserves originals. Test Similar Shots' first background preparation, cached results after relaunch, Low Power Mode and photo edits/deletions. Run `swift test` on the Mac for the Foundation policy tests; these are separate from the Xcode app scheme.

The app has no required login, ads or in-app purchases in the current source. Do not add those capabilities just for submission. If Xcode reports compile errors, resolve those before creating a store upload. A source/parser check on Linux does not establish a successful iOS build.

## 3. Create the App Store Connect record

Open https://appstoreconnect.apple.com → Apps → + → New App. Select iOS, choose an available public name, set the primary language to English, and select the bundle ID matching the signed target. Choose a unique internal SKU (for example `photocleaner-ios-001`). The SKU is not the public app name. Confirm the name, bundle ID and team carefully.

Complete required account agreements, seller information and any tax/banking information requested for your chosen distribution/pricing. Choose the price and countries yourself; this packet does not set them.

## 4. Archive and upload

In Xcode select the PhotoCleaner scheme and a generic iOS device destination (often labelled Any iOS Device (arm64)); do not choose an iPhone simulator. Choose Product → Archive. After a successful archive, Organizer opens (Window → Organizer if needed).

Select the archive → Validate App if offered → Distribute App → App Store Connect → Upload, following the current Xcode prompts. Use automatic signing for the selected paid team. After upload, wait for Apple's processing and resolve any emailed/Organizer validation errors. The processed build appears in App Store Connect; uploading alone does not publish it.

Use TestFlight to install the uploaded build and check its actual release behavior. Internal/external testing availability and review depend on your account and Apple's current rules.

## 5. Finish the listing

Use LISTING-DRAFT.md as editable copy, not as an already-approved listing. Add real screenshots of this build in the iPhone sizes requested by App Store Connect. Demonstrate Swipe, Collection/Albums, Similar Shots and full-screen video. Use photos you own or have permission to show; hide personal data. Match actual features and do not imply the app is made by Apple.

Replace the placeholders in PRIVACY-POLICY-DRAFT.md, review its accuracy, and host a public HTTPS privacy policy page. Also provide a real Support URL/contact page. Local Markdown files and private GitHub links are not public policy/support pages. No policy or website is published by this change.

Complete App Privacy, the age-rating questionnaire, category (Photo & Video is a likely fit), content rights, copyright, support/privacy URLs, review contact details and all other required fields. The developer must review the final answers. There are no analytics/ad SDKs or developer-operated upload endpoints in this repository; similarity processing and stored review data are local. MapKit/geocoding communicate with Apple, Photos may sync/download via iCloud, and user-initiated sharing sends content to a destination they choose. Consider those actual flows and Apple's definitions before finalizing data-collection answers; do not simply mark every privacy question No without review.

The app manifest declares no tracking or developer-collected data and UserDefaults reason CA92.1, matching local app preferences/review history. It is bundled as PrivacyInfo.xcprivacy. Startup systemUptime diagnostics are DEBUG-only and are excluded from the Release archive. Re-audit the manifest if you add analytics, networking or other SDKs. Permission text is already localized in InfoPlist.xcstrings.

Answer export-compliance questions for the actual archived build. The current source uses Apple platform services and no custom encryption implementation; do not claim a classification for a future changed build automatically. Complete Apple's questions rather than uploading unverified encryption documentation.

## 6. Submit for review

Select the processed build for version 1.0. Add the reviewer notes from LISTING-DRAFT.md and your own current review contact information. Choose Manual Release if you want to control when an approved version becomes public. Resolve all outstanding required fields, then use Add for Review/Submit to App Review as shown in App Store Connect. You make the final submission and release decision. Apple decides approval; this packet does not guarantee it.

Useful official starting points:

- https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-workflow/
- https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/
- https://developer.apple.com/app-store/app-privacy-details/
- https://developer.apple.com/documentation/bundleresources/privacy_manifest_files


## Background utility preparation (current build)

App Review notes should explain that Similar Shots and automatic utility categories use Apple's on-device Photos/Vision frameworks and cached local results. First-time preparation takes time and is not triggered by opening each gallery. Recognition continues while the app is usable and may continue in iOS-granted background sessions; system scheduling, Low Power Mode, thermal conditions and unavailable cloud previews can delay completion. Recently Viewed/Shared track actions in Keepora only; Camera Photos uses locally available camera make/model metadata; it includes received photos and does not identify ownership. There is no remote recognition provider or photo upload for classification.

Before uploading, Archive with Xcode and inspect the processed Info.plist for UIBackgroundModes containing processing and BGTaskSchedulerPermittedIdentifiers matching the actual bundle identifier plus .utility-preparation. Test real-device background expiration/resumption and force-quit/reopen. Native task execution is discretionary and cannot be validated by Linux source checks.
