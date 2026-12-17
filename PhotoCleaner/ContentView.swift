import SwiftUI
import Photos
import PhotosUI
import AVKit
import Combine
import CoreLocation
import MapKit
import ImageIO
import UniformTypeIdentifiers
import Vision
import CoreML
import CryptoKit
import NaturalLanguage
import BackgroundTasks

private enum LibrarySection: String, CaseIterable, Hashable {
    case all = "All Photos"
    case kept = "Kept"
    case removed = "Recently Removed"

    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .kept: return "heart"
        case .removed: return "trash"
        }
    }
}

private enum AppTab: String, CaseIterable, Hashable {
    case swipe = "Swipe", collection = "Collection"
    var symbol: String {
        switch self {
        case .swipe: return "hand.draw.fill"
        case .collection: return "rectangle.stack.fill"
        }
    }
}

private enum AppPreferences {
    static let confirmQueueReturn = "PhotoCleaner.confirmQueueReturn.v1"
    static let confirmAlbumAdd = "PhotoCleaner.confirmAlbumAdd.v1"
}

#if targetEnvironment(simulator)
private extension VNRequest {
    func useSimulatorCPU() {
        guard let stages = try? supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            for case .cpu(let cpu) in devices {
                setComputeDevice(.cpu(cpu), for: stage)
                break
            }
        }
    }
}
#endif

private enum PhotoPreparationRuntime {
    static var pacing: ScanPacing {
        let power = ProcessInfo.processInfo
        return .current(lowPower: power.isLowPowerModeEnabled, thermal: power.thermalState)
    }
    static var pauseMessage: String? {
        switch pacing {
        case .lowPower: return L10n.text("Preparation is paused in Low Power Mode.")
        case .cooling: return L10n.text("Preparation resumes when your device cools down.")
        case .normal, .reduced: return nil
        }
    }
    static var canRun: Bool { pacing.canRun }
}

/// Simulator Vision may not have a working GPU inference or image conversion context.
private enum ScanImageOptions {
    #if targetEnvironment(simulator)
    static let options: [VNImageOption: Any] = [.ciContext: CIContext(options: [.useSoftwareRenderer: true])]
    #else
    static let options: [VNImageOption: Any] = [:]
    #endif
}

/// Serializes expensive per-photo analysis across all utilities and Similar Shots.
private actor PhotoAnalysisGate {
    static let shared = PhotoAnalysisGate()
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let clock = ContinuousClock()
    private var interactionUntil: ContinuousClock.Instant?
    private var page: (owner: UUID, source: SwipeUtilitySource)?
    private var swipe: SwipeUtilitySource?
    private var viewing = Set<UUID>()
    private var focus: SwipeUtilitySource? { page?.source ?? swipe }

    func showPage(_ source: SwipeUtilitySource?, owner: UUID) {
        if let source { page = (owner, source) }
        else if page?.owner == owner { page = nil }
    }
    func setSwipe(_ source: SwipeUtilitySource?) { swipe = source }
    func setViewer(_ id: UUID, active: Bool) {
        if active { viewing.insert(id) } else { viewing.remove(id) }
        yieldToInteraction()
    }
    func focusedCategory() -> PhotoUtility? {
        if case .category(let kind) = focus, kind.analyzesPhotos { return kind }
        return nil
    }
    func waitForIdle() async throws {
        while let until = interactionUntil, clock.now < until {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
    }
    func yieldToInteraction() { interactionUntil = clock.now.advanced(by: .milliseconds(600)) }
    func perform<T>(demand: ScanDemand, _ operation: @Sendable () async throws -> T) async throws -> T {
        try await waitForIdle()
        if occupied { await withCheckedContinuation { waiters.append($0) } }
        else { occupied = true }
        defer {
            if waiters.isEmpty { occupied = false }
            else { waiters.removeFirst().resume() }
        }
        try await waitForIdle()
        // Revalidate after waiting: read-ahead tasks can outlive their parent.
        let automatic = await MainActor.run { PhotoUtilitiesModel.shared.automaticRecognition }
        let delay = max(PhotoPreparationRuntime.pacing.delayMilliseconds, viewing.isEmpty ? 0 : 90,
                        automatic ? 120 : 0)
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        try await waitForIdle()
        guard await MainActor.run(body: {
            PhotoPreparationRuntime.canRun && UIApplication.shared.applicationState == .active &&
                PhotoUtilitiesModel.shared.demand == demand
        }) else { throw CancellationError() }
        try Task.checkCancellation()
        return try await operation()
    }
}

@MainActor
private struct AnalysisPowerMonitor: ViewModifier {
    @Environment(\.scenePhase) private var scene
    func body(content: Content) -> some View {
        content.onChange(of: scene, initial: true) { _, phase in
            PhotoUtilitiesModel.shared.powerChanged(foreground: phase == .active, start: false)
        }
    }
}

@MainActor
private struct AnalysisFocus: ViewModifier {
    let source: SwipeUtilitySource?
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        content.onAppear {
            PhotoUtilitiesModel.shared.pageChanged(source, owner: owner)
            Task { await PhotoAnalysisGate.shared.showPage(source, owner: owner) }
        }.onDisappear {
            PhotoUtilitiesModel.shared.pageChanged(nil, owner: owner)
            Task { await PhotoAnalysisGate.shared.showPage(nil, owner: owner) }
        }
    }
}

/// Lets native scrolling/dragging proceed without competing with the next
/// analysis request. The current bounded request finishes before yielding.
private struct AnalysisInteractionYield: ViewModifier {
    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
            Task { await PhotoAnalysisGate.shared.yieldToInteraction() }
        })
    }
}

private extension PhotoMonth {
    var title: String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale; formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current; formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: interval().start)
    }
    var predicate: NSPredicate {
        let range = interval()
        return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", range.start as NSDate, range.end as NSDate)
    }
}

private enum CollectionQueueReturnScope {
    case library
    case album(BrowsableAlbum)
    case utility(SwipeUtilitySource)
    case month(PhotoMonth)
    var title: String {
        switch self {
        case .library: return L10n.text("All Photos")
        case .album(let album): return album.title
        case .utility(let source): return L10n.key(source.title)
        case .month(let month): return month.title
        }
    }
}

/// Only the explicit Return All action enumerates this collection. It retains
/// identifiers, not full-resolution images, and yields between bounded reads.
private actor CollectionQueueReturnWorker {
    func members(albumID: String?, assetIDs: [String]?, month: PhotoMonth? = nil) async throws -> Set<String> {
        try checkAccess()
        var ids: Set<String> = []
        if let assetIDs {
            for start in stride(from: 0, to: assetIDs.count, by: 128) {
                try Task.checkCancellation()
                let page = Array(assetIDs[start..<min(start + 128, assetIDs.count)])
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: page, options: nil)
                fetched.enumerateObjects { asset, _, _ in
                    if !asset.isHidden && (asset.mediaType == .image || asset.mediaType == .video) { ids.insert(asset.localIdentifier) }
                }
                await Task.yield()
            }
        } else {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            if let month { options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [options.predicate!, month.predicate]) }
            options.wantsIncrementalChangeDetails = false
            let fetched: PHFetchResult<PHAsset>
            if let albumID {
                guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject,
                      album.assetCollectionSubtype != .smartAlbumAllHidden else {
                    throw NSError(domain: "PhotoCleaner", code: 42, userInfo: [NSLocalizedDescriptionKey: L10n.text("Album unavailable")])
                }
                fetched = PHAsset.fetchAssets(in: album, options: options)
            } else { fetched = PHAsset.fetchAssets(with: options) }
            for start in stride(from: 0, to: fetched.count, by: 128) {
                try Task.checkCancellation()
                for index in start..<min(start + 128, fetched.count) {
                    let asset = fetched.object(at: index)
                    if !asset.isHidden { ids.insert(asset.localIdentifier) }
                }
                await Task.yield()
            }
        }
        try Task.checkCancellation()
        try checkAccess()
        return ids
    }
    private func checkAccess() throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "PhotoCleaner", code: 43, userInfo: [NSLocalizedDescriptionKey: L10n.text("Photo Access")])
        }
    }
}

/// A compact glass action with the same wording in every collection.
private struct QueueReturnLabel: View {
    @Environment(\.locale) private var appLanguageLocale
    var working = false
    var body: some View {
        let _ = appLanguageLocale
        HStack(spacing: 8) {
            if working { ProgressView().controlSize(.small) }
            else { Image(systemName: "arrow.uturn.backward") }
            Text(L10n.text("Return All")).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(.mint)
        .padding(.horizontal, 14).frame(minHeight: 44)
        .modifier(FloatingTabGlass(interactive: true))
        .contentShape(Capsule())
    }
}

private struct CollectionQueueReturnRequest: Identifiable {
    let id = UUID()
    let scope: CollectionQueueReturnScope
    let ids: Set<String>
}

private struct CollectionReturnAllButton: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    @AppStorage(AppPreferences.confirmQueueReturn) private var askBeforeQueueReturn = true
    let scope: CollectionQueueReturnScope
    var busyChanged: (Bool) -> Void = { _ in }
    @State private var request: CollectionQueueReturnRequest?
    @State private var confirmed: CollectionQueueReturnRequest?
    @State private var preparation: Task<Void, Never>?
    @State private var working = false
    @State private var returned: Int?
    @State private var error: String?

    var body: some View {
        let _ = appLanguageLocale
        VStack(alignment: .trailing, spacing: 6) {
            Button {
                if askBeforeQueueReturn { prepareConfirmation(scope) }
                else { performReturn(scope) }
            } label: { QueueReturnLabel(working: working) }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Return All to Swipe Queue"))
            .accessibilityHint(L10n.text("Review all photos in this collection again"))
            .disabled(working || !library.hasAccess || !library.hasLoadedSnapshot)
            if let returned {
                Text(L10n.text("\(returned) items returned to Swipe Queue."))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .sheet(item: $request, onDismiss: {
            guard let confirmed else { busyChanged(false); return }
            self.confirmed = nil
            performReturn(confirmed.scope, expectedIDs: confirmed.ids)
        }) { request in
            QueueReturnConfirmation(count: request.ids.count, isReturnAll: true, collectionTitle: request.scope.title) {
                confirmed = request
                self.request = nil
            }
            .environment(\.isEnabled, true)
        }
        .onDisappear { preparation?.cancel() }
        .alert(L10n.text("Couldn’t Complete Action"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { error = nil }
        } message: { Text(error ?? L10n.text("Please try again.")) }
    }

    private func prepareConfirmation(_ target: CollectionQueueReturnScope) {
        guard !working else { return }
        working = true; returned = nil; busyChanged(true)
        preparation = Task { @MainActor in
            defer {
                working = false; preparation = nil
                if request == nil { busyChanged(false) }
            }
            do {
                let ids = try await library.queueReturnIDs(in: target)
                try Task.checkCancellation()
                request = CollectionQueueReturnRequest(scope: target, ids: ids)
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private func performReturn(_ target: CollectionQueueReturnScope, expectedIDs: Set<String>? = nil) {
        guard !working else { return }
        working = true; returned = nil; busyChanged(true)
        Task { @MainActor in
            defer { working = false; busyChanged(false) }
            do { returned = try await library.returnAllToQueue(in: target, expectedIDs: expectedIDs) }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}

private enum UtilityActivity {
    static let viewed = Notification.Name("Keepora.viewedAsset")
    static let shared = Notification.Name("Keepora.sharedAssets")
    static func recordView(_ asset: PHAsset) {
        NotificationCenter.default.post(name: viewed, object: nil, userInfo: ["ids": [asset.localIdentifier]])
    }
}

// Aggregate latency only. Stage times overlap across photos and are not additive.
private final class UtilityTimings: @unchecked Sendable {
    enum Stage: String, CaseIterable { case camera, thumbnail, gate, vision, detail }
#if DEBUG
    private let started = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var totals: [Stage: (seconds: Double, count: Int)] = [:]
#endif
    func stamp() -> Double {
#if DEBUG
        ProcessInfo.processInfo.systemUptime
#else
        0
#endif
    }
    func record(_ stage: Stage, from start: Double) {
#if DEBUG
        let elapsed = stamp() - start
        lock.lock()
        let old = totals[stage] ?? (0, 0)
        totals[stage] = (old.0 + elapsed, old.1 + 1)
        lock.unlock()
#endif
    }
    func report(checked: Int) {
#if DEBUG
        lock.lock()
        let snapshot = totals
        lock.unlock()
        let summary = Stage.allCases.compactMap { stage -> String? in
            guard let value = snapshot[stage] else { return nil }
            return "\(stage.rawValue) \(Int(value.seconds * 1000 / Double(value.count)))ms avg (\(value.count))"
        }.joined(separator: ", ")
        LaunchDiagnostics.mark("Utilities \(checked) checked in \(Int(stamp() - started))s. \(summary)")
#endif
    }
}

/// Vision runs synchronously. Isolate it from the actor serving gallery pages,
/// corrections and searches, even while text recognition is in progress.
private actor UtilityRecognition {
    private lazy var albumModel: MLModel? = {
        guard let url = Bundle.main.url(forResource: "AlbumEvidence", withExtension: "mlmodelc") else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly // A 16 x 8 projection costs less than scheduling GPU work.
        return try? MLModel(contentsOf: url, configuration: config)
    }()

    private func predict(_ labels: [String: Float]) -> Set<PhotoUtility> {
        let values = SmartTopics.evidence(labels)
        guard values.contains(where: { $0 > 0 }) else { return [] }
        do {
            if let model = albumModel {
                let input = try MLMultiArray(shape: [16], dataType: .double)
                for (i, value) in values.enumerated() { input[i] = NSNumber(value: value) }
                let features = try MLDictionaryFeatureProvider(dictionary: ["evidence": MLFeatureValue(multiArray: input)])
                let output = try model.prediction(from: features)
                if let scores = output.featureValue(for: "scores")?.multiArrayValue, scores.count == PhotoUtility.smart.count {
                    return Set(PhotoUtility.smart.enumerated().compactMap { i, kind in
                        scores[i].doubleValue >= 0.5 ? kind : nil
                    })
                }
            }
        } catch { LaunchDiagnostics.mark("Album model unavailable") }
        return Set(PhotoUtility.smart.enumerated().compactMap { i, kind in
            values[2 * i] >= 0.5 ? kind : nil
        })
    }

    struct Analysis: Sendable {
        var labels: Set<PhotoUtility>
        let terms: [String]
        let smartComplete: Bool
        let utilityComplete: Bool
        var pendingText: TextCandidate? = nil
    }

    private lazy var recognitionLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        return ["ja-JP", "zh-Hans", "zh-Hant", "en-US"].filter { supported.contains($0) }
    }()

    /// A small preview can suggest a document, but accurate text recognition
    /// needs the larger local image. Persist geometry, never recognized text.
    struct TextCandidate: Codable, Sendable {
        let regions: Int
        let coverage: Double
        let page: Bool
    }

    func refine(_ asset: PHAsset, candidate: TextCandidate, firstScreen: Bool) async throws -> Analysis? {
        try await PhotoAnalysisGate.shared.waitForIdle()
        guard let sample = try await SimilarShotThumbnail().read(asset, forRecognition: true) else { return nil }
        return try await PhotoAnalysisGate.shared.perform(demand: .advanced(.text)) {
            await self.recognizeText(sample, candidate: candidate, firstScreen: firstScreen)
        }
    }

    private func recognizeText(_ sample: SimilarShotThumbnail.Sample, candidate: TextCandidate, firstScreen: Bool) -> Analysis {
        autoreleasepool {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            #if targetEnvironment(simulator)
            text.useSimulatorCPU()
            #endif
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            text.preferBackgroundProcessing = !firstScreen || PhotoPreparationRuntime.pacing != .normal
            if !recognitionLanguages.isEmpty { text.recognitionLanguages = recognitionLanguages }
            let handler = VNImageRequestHandler(cgImage: sample.pixels, orientation: sample.orientation, options: ScanImageOptions.options)
            var complete = !sample.degraded
            do { try handler.perform([text]) } catch { complete = false }
            let lines = (text.results ?? []).prefix(160).compactMap { $0.topCandidates(1).first?.string }
            let labels = UtilityClassificationPolicy.categories(lines: lines, textRegions: candidate.regions,
                coverage: candidate.coverage, pageRectangle: candidate.page, labels: [:], hasQR: false)
            let terms = labels.contains(.receipts) ? PhotoConceptQuery.receiptConcepts(lines).sorted() : []
            return Analysis(labels: labels, terms: terms, smartComplete: false, utilityComplete: complete)
        }
    }

    func analyze(_ sample: SimilarShotThumbnail.Sample, screenshot: Bool, checks: AdvancedChecks,
                 smart: Bool, timings: UtilityTimings) async throws -> Analysis {
        let waiting = timings.stamp()
        return try await PhotoAnalysisGate.shared.perform(demand: smart ? .smart : .advanced(checks)) {
            timings.record(.gate, from: waiting)
            let start = timings.stamp()
            defer { timings.record(.vision, from: start) }
            return await self.classify(sample, screenshot: screenshot, checks: checks, smart: smart)
        }
    }

    private func classify(_ sample: SimilarShotThumbnail.Sample, screenshot: Bool, checks: AdvancedChecks, smart: Bool) -> Analysis {
        autoreleasepool { () -> Analysis in
            // The common Smart Album pass only allocates subject and face requests.
            lazy var qr: VNDetectBarcodesRequest = {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr, .microQR]
                return request
            }()
            let classifier = VNClassifyImageRequest()
            let faces = VNDetectFaceRectanglesRequest()
            lazy var rectangles: VNDetectRectanglesRequest = {
                let request = VNDetectRectanglesRequest()
                request.maximumObservations = 1
                request.minimumConfidence = 0.65
                request.minimumSize = 0.3
                return request
            }()
            lazy var regions = VNDetectTextRectanglesRequest()
            var requests: [VNRequest] = []
            if smart || checks.contains(.text) || checks.contains(.handwriting) { requests.append(classifier) }
            if checks.contains(.qr) { requests.append(qr) }
            if checks.contains(.text) { requests += [rectangles, regions] }
            if smart { requests.append(faces) }
            // Allow normal Vision scheduling on a cool device for the
            // quick pass. Heavy checks keep their low-power scheduling.
            let background = !checks.isEmpty || ProcessInfo.processInfo.thermalState != .nominal
            for request in requests {
                request.preferBackgroundProcessing = background
                #if targetEnvironment(simulator)
                // Simulator may have no accelerated Vision inference context.
                request.useSimulatorCPU()
                #endif
            }
            let handler = VNImageRequestHandler(cgImage: sample.pixels, orientation: sample.orientation, options: ScanImageOptions.options)
            var failed = Set<ObjectIdentifier>()
            do { try handler.perform(requests) }
            catch {
                // Isolate failed requests so one error cannot suppress the other albums.
                for request in requests where request.results == nil {
                    do { try handler.perform([request]) }
                    catch { failed.insert(ObjectIdentifier(request)) }
                }
            }
            let classified = !failed.contains(ObjectIdentifier(classifier))
            var labels = Dictionary((classifier.results ?? []).prefix(20).map {
                ($0.identifier.lowercased().replacingOccurrences(of: " ", with: "_"), $0.confidence)
            }, uniquingKeysWith: max)
            if faces.results?.contains(where: { $0.confidence > 0.7 }) == true { labels["face"] = 1 }
            let terms = Set(labels.filter { $0.value >= 0.20 }.keys.flatMap { PhotoConceptQuery.tokens($0) })
            var result = Analysis(labels: smart ? predict(labels) : [], terms: terms.sorted(),
                                  smartComplete: classified && !sample.degraded && !failed.contains(ObjectIdentifier(faces)),
                                  utilityComplete: false)
            guard !checks.isEmpty else { return result }
            let textRegions = checks.contains(.text) ? (regions.results ?? []) : []
            let coverage = min(CGFloat(1), textRegions.reduce(CGFloat.zero) { $0 + $1.boundingBox.width * $1.boundingBox.height })
            let page = checks.contains(.text) && !(rectangles.results ?? []).isEmpty
            let needsText = !textRegions.isEmpty || screenshot || page || labels.keys.contains {
                $0.contains("text") || $0.contains("document") || $0.contains("receipt") || $0.contains("handwrit")
            }
            let matches = UtilityClassificationPolicy.categories(lines: [], textRegions: textRegions.count,
                coverage: Double(coverage), pageRectangle: page, labels: labels, hasQR: checks.contains(.qr) && !(qr.results ?? []).isEmpty)
            result.labels.formUnion(matches.filter { checks.covers($0) })
            let complete = !sample.degraded && failed.subtracting([ObjectIdentifier(faces)]).isEmpty
            let pending = checks.contains(.text) && needsText && complete ? TextCandidate(regions: textRegions.count, coverage: Double(coverage), page: page) : nil
            return Analysis(labels: result.labels, terms: result.terms, smartComplete: result.smartComplete,
                            utilityComplete: complete, pendingText: pending)
        }
    }
}

private actor PhotoUtilityIndex {
    typealias Snapshot = [PhotoUtility: [String]]
    struct Update: Sendable {
        let version: Int
        let values: Snapshot
    }
    struct HistoryUpdate: Sendable {
        let version: Int
        let ids: [String]
    }
    private var sequence = 0
    private struct Record: Codable {
        let modified: Double
        let captured: Double
        var labels: [String]
        var pendingText: UtilityRecognition.TextCandidate? = nil
        var terms: [String]? = nil
        var smartVersion: Int? = nil
        var analysisVersion: Int? = nil
        var advancedMask: Int? = nil
        var cameraPhoto: Bool? = nil
    }
    private struct State: Codable {
        var records: [String: Record] = [:]
        var viewed: [String: Double] = [:]
        var shared: [String: Double] = [:]
        var included: [String: [String: Double]] = [:]
        var excluded: [String: Set<String>] = [:]
    }
    private let recognition = UtilityRecognition()
    private let smartVersion = 1
    private let recognitionVersion = 3
    private var lastProgress = PhotoPreparationProgress()
    func progressSnapshot() -> PhotoPreparationProgress { lastProgress }
    private struct History: Codable {
        var viewed: [String: Double]
        var shared: [String: Double]
    }
    private var historyURL: URL? { url?.deletingLastPathComponent().appendingPathComponent("Keepora-history-v1.json") }
    private var state = State()
    private var loaded = false
    private var saveTask: Task<Void, Never>?
    private var deleted: Set<String> = []
    private var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Keepora-utilities-v1.json")
    }
    private func load() {
        guard !loaded else { return }; loaded = true
        if let url, let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(State.self, from: data) { state = saved }
        // Older versions stored history only inside the full recognition index.
        if let historyURL, let data = try? Data(contentsOf: historyURL),
           let recent = try? JSONDecoder().decode(History.self, from: data) {
            state.viewed = recent.viewed
            state.shared = recent.shared
        }
        // Ownership marks are not evidence of camera metadata. Retire the old
        // category without converting those selections into automatic matches.
        let hadOwnershipMarks = state.included.removeValue(forKey: "capturedByMe") != nil
        let hadOwnershipExclusions = state.excluded.removeValue(forKey: "capturedByMe") != nil
        if hadOwnershipMarks || hadOwnershipExclusions { flush() }
    }
    private var publishedLists: Snapshot = [:]
    private var edits: [PhotoUtility: Set<String>] = [:]

    func snapshot() -> Update {
        sequence += 1
        publishedLists = currentLists()
        edits.removeAll()
        return Update(version: sequence, values: publishedLists)
    }

    private func categories(_ record: Record?) -> Set<PhotoUtility> {
        guard let record else { return [] }
        var kinds = Set(record.labels.compactMap(PhotoUtility.init(rawValue:)))
        if record.cameraPhoto == true { kinds.insert(.cameraPhotos) }
        return kinds
    }

    private func publishEdits() -> Update {
        for (kind, ids) in edits {
            let key = kind.rawValue
            let current = publishedLists[kind] ?? []
            let merged = UtilityAlbumOrder.merging(current, changed: ids) { id in
                if deleted.contains(id) { return nil }
                if let manual = state.included[key]?[id] { return manual }
                guard state.excluded[key]?.contains(id) != true, let record = state.records[id] else { return nil }
                let matches = kind == .cameraPhotos ? record.cameraPhoto == true : record.labels.contains(key)
                return matches ? record.captured : nil
            }
            publishedLists[kind] = merged
        }
        edits.removeAll()
        sequence += 1
        return Update(version: sequence, values: publishedLists)
    }
    private func currentLists() -> Snapshot {
        load()
        var maps: [PhotoUtility: [String: Double]] = [:]
        for (id, record) in state.records where !deleted.contains(id) {
            if record.cameraPhoto == true, !(state.excluded[PhotoUtility.cameraPhotos.rawValue]?.contains(id) ?? false) {
                maps[.cameraPhotos, default: [:]][id] = record.captured
            }
            for key in record.labels {
                guard let kind = PhotoUtility(rawValue: key), !(state.excluded[key]?.contains(id) ?? false) else { continue }
                maps[kind, default: [:]][id] = record.captured
            }
        }
        maps[.recentlyViewed] = state.viewed
        maps[.recentlyShared] = state.shared
        for kind in PhotoUtility.allCases {
            for (id, date) in state.included[kind.rawValue] ?? [:] where !deleted.contains(id) {
                maps[kind, default: [:]][id] = date
            }
        }
        return maps.mapValues { values in
            values.filter { !deleted.contains($0.key) }.sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }.map(\.key)
        }
    }
    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            await self?.flush()
        }
    }
    private func saveHistory() {
        // Swiping through photos changes at most 400 history entries. Don't
        // serialize every photo's recognition data on each card transition.
        guard loaded, let historyURL,
              let data = try? JSONEncoder().encode(History(viewed: state.viewed, shared: state.shared)) else { return }
        try? FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: historyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func flush() {
        saveHistory()
        guard loaded, let url, let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func activity(_ kind: PhotoUtility, ids: [String], now: Double) -> HistoryUpdate {
        load()
        guard kind == .recentlyViewed || kind == .recentlyShared else { return HistoryUpdate(version: sequence, ids: []) }
        let previous = kind == .recentlyViewed ? state.viewed : state.shared
        let events = UtilityHistoryPolicy.record(previous, ids: ids.filter { !deleted.contains($0) }, at: now)
        if kind == .recentlyViewed { state.viewed = events } else { state.shared = events }
        saveHistory()
        sequence += 1
        let ordered = events.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
        publishedLists[kind] = ordered
        return HistoryUpdate(version: sequence, ids: ordered)
    }
    func include(_ assets: [PHAsset], in kind: PhotoUtility) async -> Update {
        guard kind != .cameraPhotos else { return snapshot() }
        let eligible = await self.assets(assets.map(\.localIdentifier))
        load()
        for asset in eligible where !asset.isHidden && !deleted.contains(asset.localIdentifier) {
            state.included[kind.rawValue, default: [:]][asset.localIdentifier] = asset.creationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
            state.excluded[kind.rawValue]?.remove(asset.localIdentifier)
        }
        flush(); return snapshot()
    }
    func exclude(_ ids: Set<String>, from kind: PhotoUtility) -> Update {
        load()
        if kind == .recentlyViewed {
            for id in ids { state.viewed.removeValue(forKey: id) }
            flush(); return snapshot()
        }
        if kind == .recentlyShared {
            for id in ids { state.shared.removeValue(forKey: id) }
            flush(); return snapshot()
        }
        for id in ids { state.included[kind.rawValue]?.removeValue(forKey: id) }
        state.excluded[kind.rawValue, default: []].formUnion(ids)
        flush(); return snapshot()
    }
    func clearHistory(_ kind: PhotoUtility) -> Update {
        load()
        if kind == .recentlyViewed { state.viewed.removeAll() }
        if kind == .recentlyShared { state.shared.removeAll() }
        flush(); return snapshot()
    }
    func remove(_ ids: Set<String>) -> Update {
        load(); deleted.formUnion(ids)
        for id in ids {
            state.records.removeValue(forKey: id); state.viewed.removeValue(forKey: id); state.shared.removeValue(forKey: id)
            for key in Array(state.included.keys) { state.included[key]?.removeValue(forKey: id) }
            for key in Array(state.excluded.keys) { state.excluded[key]?.remove(id) }
        }
        saveHistory(); saveSoon(); return snapshot()
    }
    /// Resolve only the visible page against current Photos permission/hidden state.
    func assets(_ ids: [String]) async -> [PHAsset] {
        guard !ids.isEmpty else { return [] }
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { return [] }
        var found: [String: PHAsset] = [:]
        for start in stride(from: 0, to: ids.count, by: 64) {
            guard !Task.isCancelled else { return [] }
            let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids[start..<min(start + 64, ids.count)]), options: nil)
            result.enumerateObjects { asset, _, _ in if !asset.isHidden { found[asset.localIdentifier] = asset } }
            await Task.yield()
        }
        return ids.compactMap { found[$0] }
    }
    private lazy var vocabulary = NLEmbedding.wordEmbedding(for: .english)
    func search(_ text: String) -> [String] {
        load()
        let query = PhotoConceptQuery(String(text.prefix(160)))
        guard !query.words.isEmpty else { return [] }
        var related: [String: Set<String>] = [:]
        for word in query.words.sorted().prefix(10) where word.count > 2 {
            guard !Task.isCancelled else { return [] }
            for (term, distance) in vocabulary?.neighbors(for: word, maximumCount: 6) ?? [] where distance < 0.42 {
                related[word, default: []].formUnion(PhotoConceptQuery.tokens(term))
            }
        }
        let categories = PhotoUtility.allCases.filter { $0.analyzesPhotos }
        let keywords = Dictionary(uniqueKeysWithValues: categories.map {
            ($0.rawValue, PhotoConceptQuery.tokens($0.title + " " + L10n.key($0.title)))
        })
        var matches: [(id: String, score: Int, date: Double)] = []
        var manual: [String: Set<String>] = [:]
        for (key, entries) in state.included {
            for id in entries.keys { manual[id, default: []].formUnion(keywords[key] ?? []) }
        }
        for (id, tags) in manual where state.records[id] == nil && !deleted.contains(id) {
            let score = query.score(tags, related: related)
            if score > 0 { matches.append((id, score, 0)) }
        }
        for (id, record) in state.records where !deleted.contains(id) {
            if Task.isCancelled { return [] }
            var tags = Set(record.terms ?? [])
            for key in record.labels where state.excluded[key]?.contains(id) != true {
                tags.formUnion(keywords[key] ?? [])
            }
            if let added = manual[id] { tags.formUnion(added) }
            if record.cameraPhoto == true && state.excluded["cameraPhotos"]?.contains(id) != true {
                tags.formUnion(keywords["cameraPhotos"] ?? [])
            }
            let score = query.score(tags, related: related)
            if score > 0 { matches.append((id, score, record.captured)) }
        }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
        return matches.map(\.id)
    }

    private static func cameraMetadata(_ asset: PHAsset, needed: Bool, timings: UtilityTimings) async -> Bool? {
        guard needed, !Task.isCancelled else { return nil }
        if asset.mediaSubtypes.contains(.photoScreenshot) { return false }
        let start = timings.stamp()
        defer { timings.record(.camera, from: start) }
        return try? await CameraPhotoMetadata(asset: asset).read()
    }

    private func completedChecks(_ record: Record?) -> AdvancedChecks {
        AdvancedChecks.cached(currentVersion: record?.analysisVersion == recognitionVersion, mask: record?.advancedMask)
    }

    private struct PreviewResult: Sendable {
        let sample: SimilarShotThumbnail.Sample?
        let camera: Bool?
    }

    // Overlap local PhotoKit reads. Vision remains serialized by PhotoAnalysisGate.
    // Only the ordered consumer below can publish results or change the cache.
    private func preparePreview(_ asset: PHAsset, checks: AdvancedChecks, includeSmart: Bool,
                                timings: UtilityTimings) -> Task<PreviewResult, Never>? {
        let id = asset.localIdentifier
        guard !deleted.contains(id) else { return nil }
        let existing = state.records[id]
        let record = existing?.modified == (asset.modificationDate?.timeIntervalSince1970 ?? 0) ? existing : nil
        let needed = checks.subtracting(completedChecks(record))
        let smart = includeSmart && record?.smartVersion != smartVersion
        let camera = !includeSmart && checks.isEmpty && record?.cameraPhoto == nil
        guard smart || camera || !needed.isEmpty else { return nil }
        // Fetch ahead, but only the ordered consumer can enter Vision. A later
        // photo must not take the slot before the current photo's detailed OCR.
        return Task(priority: .utility) {
            try? await PhotoAnalysisGate.shared.waitForIdle()
            guard !Task.isCancelled, PhotoPreparationRuntime.canRun else {
                return PreviewResult(sample: nil, camera: nil)
            }
            if camera {
                let value = await Self.cameraMetadata(asset, needed: true, timings: timings)
                return PreviewResult(sample: nil, camera: value)
            }
            let side: CGFloat = smart ? 384 : (needed.contains(.qr) ? 1600 : 896)
            let loading = timings.stamp()
            let sample = try? await SimilarShotThumbnail().read(asset, forRecognition: true, previewSide: side)
            timings.record(.thumbnail, from: loading)
            return PreviewResult(sample: sample, camera: nil)
        }
    }

    func scan(demand: ScanDemand, update: @escaping @Sendable (Update) -> Void,
              progress: @escaping @Sendable (PhotoPreparationProgress) -> Void) async throws -> Update {
        load()
        // restore() already built the sorted lists. Merge unpublished edits
        // from an interrupted worker instead of sorting the library again.
        update(publishEdits())
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.wantsIncrementalChangeDetails = false
        let result = PHAsset.fetchAssets(with: options)
        var present: Set<String> = [], changed = false
        var dirty = false
        var recognitionReads = 0
        var textReads = 0
        var publication = MatchPublication()
        var previewBudget = 12
        var lastPublication = Date()
        var lastCheckpoint = Date()
        var lastReport = Date()
        let timings = UtilityTimings()
        let checks = demand.checks
        let metadata = demand == .metadata || demand == .similar
        var end = 0
        var plan = UtilityResumePlan(checks: checks, smart: demand == .smart)
        var schedule = plan.schedule()
        var status = PhotoPreparationProgress(total: result.count,
            checkingText: checks.contains(.text), advanced: !checks.isEmpty, smart: demand == .smart)
        defer {
            // When switching albums, don't block the next first result behind
            // a full JSON encode. Background expiration still calls pauseAndSave.
            if dirty {
                if Task.isCancelled { saveSoon() } else { flush() }
            }
        }
        let automatic = await MainActor.run { PhotoUtilitiesModel.shared.automaticRecognition }
        let capacity = automatic ? 1 : PhotoPreparationRuntime.pacing.capacity(metadata: metadata)
        var pendingReads = ScanReadAhead<PreviewResult>(capacity: capacity)
        defer { pendingReads.cancel(); timings.report(checked: status.checked) }
        while true {
            try Task.checkCancellation()
            guard PhotoPreparationRuntime.canRun else { throw CancellationError() }
            if schedule.outstanding == 0 {
                guard end < result.count else { break }
                let start = end
                end = UtilityResumePlan.pageEnd(start: start, total: result.count)
                plan = UtilityResumePlan(checks: checks, smart: demand == .smart)
                pendingReads = ScanReadAhead(capacity: capacity)
                await Task.yield()
                for index in start..<end {
                    let asset = result.object(at: index)
                    let id = asset.localIdentifier
                    present.insert(id)
                    guard !deleted.contains(id) else { continue }
                    let existing = state.records[id]
                    let record = existing?.modified == (asset.modificationDate?.timeIntervalSince1970 ?? 0) ? existing : nil
                    plan.include(index, smartReady: record?.smartVersion == smartVersion,
                                 cameraReady: !metadata || record?.cameraPhoto != nil, completed: completedChecks(record),
                                 pendingText: record?.pendingText != nil)
                }
                if !metadata {
                    plan.interleaveBursts { result.object(at: $0).creationDate?.timeIntervalSince1970 }
                }
                schedule = plan.schedule()
                status.checked = end - schedule.outstanding
                status.pendingDetails = schedule.remainingDetails
                if start == 0 {
                    LaunchDiagnostics.mark("First \(end) photos: \(status.checked) cached, \(plan.previews.count) pending reads and \(plan.details.count) queued text checks")
                }
                if start == 0 || Date().timeIntervalSince(lastReport) >= 0.4 {
                    lastReport = Date(); lastProgress = status; progress(status)
                }
                if schedule.outstanding == 0 { continue }
            }
            let focus = schedule.remainingDetails > 0 ? await PhotoAnalysisGate.shared.focusedCategory() : nil
            guard let job = schedule.next(focus: focus) else { break }
            let index: Int
            let refining: Bool
            switch job {
            case .preview(let value): index = plan.previews[value]; refining = false
            case .detail(let value): index = value; refining = true
            }
            try Task.checkCancellation()
            let asset = result.object(at: index), id = asset.localIdentifier
            let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0
            let captured = asset.creationDate?.timeIntervalSince1970 ?? 0
            var unavailable = false
            let original = state.records[id]
            if state.records[id]?.modified != modified {
                dirty = true
                changed = changed || !(state.records[id]?.labels.isEmpty ?? true) || state.records[id]?.cameraPhoto == true
                state.records[id] = Record(modified: modified, captured: captured, labels: [])
            }
            if refining {
                if let candidate = state.records[id]?.pendingText, !deleted.contains(id) {
                    textReads += 1
                    let detailStart = timings.stamp()
                    let refined = try? await recognition.refine(asset, candidate: candidate, firstScreen: textReads <= 3)
                    timings.record(.detail, from: detailStart)
                    try Task.checkCancellation()
                    if let refined, !deleted.contains(id), var record = state.records[id] {
                        record.labels = Set(record.labels + refined.labels.filter { checks.covers($0) }.map(\.rawValue)).sorted()
                        record.terms = Set((record.terms ?? []) + refined.terms).sorted()
                        if refined.utilityComplete { record.pendingText = nil }
                        dirty = true
                        state.records[id] = record
                        changed = changed || !refined.labels.isEmpty
                    }
                }
            } else {
                // Read-ahead uses dense queue positions. Detail jobs always
                // reference the original fetch result, including restored OCR.
                let slot = schedule.visited - 1
                pendingReads.fill(from: slot, count: plan.previews.count) { position in
                    preparePreview(position == slot ? asset : result.object(at: plan.previews[position]),
                                   checks: checks, includeSmart: demand == .smart, timings: timings)
                }
                if let task = pendingReads.take(slot) {
                    let prepared = await withTaskCancellationHandler {
                        await task.value
                    } onCancel: { task.cancel() }
                    try Task.checkCancellation()
                    let cached = completedChecks(state.records[id])
                    let needed = checks.subtracting(cached)
                    let needsUtility = !needed.isEmpty
                    let needsSmart = demand == .smart && state.records[id]?.smartVersion != smartVersion
                    if needsUtility || needsSmart {
                        recognitionReads += 1
                        if let sample = prepared.sample {
                            let analysis = try await recognition.analyze(sample,
                                screenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                                checks: needed, smart: needsSmart, timings: timings)
                            try Task.checkCancellation()
                            if previewBudget > 0 && (!analysis.labels.isEmpty || analysis.pendingText != nil)
                                && sample.pixels.bytesPerRow * sample.pixels.height <= 4 * 1024 * 1024 {
                                previewBudget -= 1
                                await MainActor.run {
                                    PhotoPreviewCache.shared.store(sample.image, asset: asset, target: .zero, final: false)
                                }
                            }
                            guard !deleted.contains(id), var record = state.records[id] else { continue }
                            let old = Set(record.labels.compactMap(PhotoUtility.init(rawValue:)))
                            var next = old.filter { kind in
                                kind.isSmart ? !(needsSmart && analysis.smartComplete) : !(needed.covers(kind) && analysis.utilityComplete)
                            }
                            next.formUnion(analysis.labels)
                            record.labels = next.map(\.rawValue).sorted()
                            if needsSmart {
                                record.terms = Set((record.terms ?? []) + analysis.terms).sorted()
                                if analysis.smartComplete { record.smartVersion = smartVersion }
                            }
                            if needsUtility && analysis.utilityComplete {
                                record.analysisVersion = recognitionVersion
                                record.advancedMask = cached.union(needed).rawValue
                                // An unrelated barcode pass must preserve interrupted text work.
                                if needed.contains(.text) { record.pendingText = analysis.pendingText }
                            }
                            dirty = true
                            state.records[id] = record
                            changed = changed || old != next || needsSmart
                        }
                    }
                    if !deleted.contains(id), let camera = prepared.camera {
                        changed = changed || camera
                        dirty = true
                        state.records[id]?.cameraPhoto = camera
                    }
                }
            }
            if let record = state.records[id], !deleted.contains(id) {
                let pending = checks.contains(.text) && record.pendingText != nil
                let missing = checks.subtracting(completedChecks(record))
                if !refining && pending {
                    schedule.deferDetail(index)
                } else {
                    unavailable = pending || (metadata && record.cameraPhoto == nil) || !missing.isEmpty || (demand == .smart && record.smartVersion != smartVersion)
                }
                if original?.labels != record.labels || original?.cameraPhoto != record.cameraPhoto || original?.captured != record.captured {
                    let before = categories(original)
                    let labels = categories(record)
                    let affected = original?.captured == record.captured ? before.symmetricDifference(labels) : before.union(labels)
                    for kind in affected { edits[kind, default: []].insert(id) }
                    changed = changed || !affected.isEmpty
                    if publication.record(labels.subtracting(before)) {
                        publication.published()
                        update(publishEdits())
                        changed = false
                        lastPublication = Date()
                    }
                }
            }
            if unavailable { status.unavailable += 1 }
            status.checked = end - schedule.outstanding
            status.pendingDetails = schedule.remainingDetails
            if !refining && schedule.visited.isMultiple(of: 250) { timings.report(checked: status.checked) }
            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.4 {
                lastReport = now
                lastProgress = status; progress(status)
            }
            if changed && now.timeIntervalSince(lastPublication) >= publication.interval {
                publication.published()
                update(publishEdits()); changed = false; lastPublication = now
            }
            if dirty && now.timeIntervalSince(lastCheckpoint) >= 15 {
                flush(); dirty = false; lastCheckpoint = now
            }
            if index % 32 == 0 { await Task.yield() }
        }
        // Reconcile removals without re-sorting every unchanged album.
        for id in Set(state.records.keys).subtracting(present) {
            let removed = state.records.removeValue(forKey: id)
            for kind in categories(removed) { edits[kind, default: []].insert(id) }
            dirty = true
        }
        lastProgress = status; progress(status)
        LaunchDiagnostics.mark("Utilities finished: \(recognitionReads) preview checks, \(textReads) detailed checks")
        return publishEdits()
    }
}

@MainActor
private final class PhotoUtilitiesModel: ObservableObject {
    static let shared = PhotoUtilitiesModel()
    @Published private(set) var revision = 0
    @Published private(set) var running = false
    @Published private(set) var finished = false
    let progressUpdates = CurrentValueSubject<PhotoPreparationProgress, Never>(PhotoPreparationProgress())
    private(set) var progress = PhotoPreparationProgress() {
        didSet { if oldValue != progress { progressUpdates.send(progress) } }
    }
    private var lastFinished: Date?
    private var invalidatedDuringRun = false
    private(set) var lists: PhotoUtilityIndex.Snapshot = [:]
    let worker = PhotoUtilityIndex()
    private var loaded = false
    private var restoreTask: Task<PhotoUtilityIndex.Update, Never>?
    private var task: Task<Void, Never>?
    private var stoppedTask: Task<Void, Never>?
    private var token = UUID()
    private var removed: Set<String> = []
    private var versions = PhotoUtilitySnapshotVersions()
    // Keep the visible collection separate from Swipe's saved selection. A
    // retained tab or a background transition must not keep OCR running.
    private var page: (owner: UUID, source: SwipeUtilitySource)?
    private var swipeSource: SwipeUtilitySource?
    private var showingSwipe = true
    private var foreground = false
    private(set) var demand: ScanDemand = .metadata
    private var idleTask: Task<Void, Never>?
    private var idleComplete = false
    private var activeSource: SwipeUtilitySource? { showingSwipe ? swipeSource : page?.source }

    private var idleEligible: Bool {
        PhotoPreparationRuntime.pacing.allowsIdleRecognition(foreground: foreground, source: activeSource)
    }
    private var savedMetadata: PhotoPreparationProgress?

    // Metadata comes first. Never start two recognition workers together or
    // opt into OCR from a charger, a background grant or an inactive tab.
    private func queueIdleWork() {
        guard idleEligible, demand == .metadata, finished, !idleComplete, idleTask == nil else { return }
        idleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(4))
                try await PhotoAnalysisGate.shared.waitForIdle()
                try Task.checkCancellation()
            } catch { return }
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.idleTask = nil
                    self.restoreMetadataProgress()
                }
            }
            guard self.idleEligible, self.finished else { return }
            self.savedMetadata = self.progress
            self.demand = .similar
            let similar = SimilarShotsModel.shared
            similar.prepare()
            await similar.waitForCurrentPass()
            guard !Task.isCancelled, self.idleEligible, self.finished else { return }
            self.demand = .smart
            self.finished = false
            self.prepare()
            await self.task?.value
            if !Task.isCancelled { self.idleComplete = self.finished && similar.finished }
        }
    }

    // Idle recognition temporarily borrows the progress UI. A cancellation
    // must not erase metadata completion or reuse a Smart Album retry count.
    private func restoreMetadataProgress() {
        demand = .metadata
        if let savedMetadata {
            progress = savedMetadata
            finished = true
            self.savedMetadata = nil
        }
    }

    var automaticRecognition: Bool { idleTask != nil && demand != .metadata }

    func pageChanged(_ source: SwipeUtilitySource?, owner: UUID) {
        if let source { page = (owner, source) }
        else if page?.owner == owner { page = nil }
        reconcile()
    }

    func tabChanged(swipe: Bool, source: SwipeUtilitySource?) {
        showingSwipe = swipe
        swipeSource = source
        reconcile()
    }

    func powerChanged(foreground active: Bool, start: Bool = true) {
        foreground = active
        reconcile(start: start)
    }

    private func reconcile(start: Bool = true) {
        let next = ScanDemand.current(foreground: foreground, source: activeSource)
        if idleTask != nil {
            if foreground && activeSource == nil { return }
            pause()
        }
        guard next != demand else {
            if start { queueIdleWork() }
            return
        }
        if demand == .similar { SimilarShotsModel.shared.pause() }
        demand = next
        // The worker checkpoints on cancellation. Its replacement waits for
        // that checkpoint and reuses all successful per-photo checks.
        pause()
        finished = false
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if start && loaded && foreground && (access == .authorized || access == .limited) {
            if next == .similar { SimilarShotsModel.shared.prepare(allowRetry: true) }
            prepare()
        }
    }

    func ids(for kind: PhotoUtility) -> [String] { lists[kind] ?? [] }
    private func apply(_ snapshot: PhotoUtilityIndex.Update) {
        let accepted = versions.accept(snapshot.version, for: PhotoUtility.allCases)
        for kind in accepted {
            let ids = snapshot.values[kind] ?? []
            lists[kind] = removed.isEmpty ? ids : ids.filter { !removed.contains($0) }
        }
        if !accepted.isEmpty { revision += 1 }
    }
    func restore() async {
        await stoppedTask?.value
        guard !loaded, task == nil else { return }
        let pending: Task<PhotoUtilityIndex.Update, Never>
        if let restoreTask { pending = restoreTask }
        else { let worker = worker; pending = Task(priority: .utility) { await worker.snapshot() }; restoreTask = pending }
        let value = await pending.value
        guard !loaded else { return }
        loaded = true; restoreTask = nil; apply(value)
    }
    func prepare(allowRetry: Bool = false) {
        guard PhotoPreparationRuntime.canRun else { return }
        guard PhotoPreparationPolicy.shouldStart(running: task != nil, finished: finished, unavailable: progress.unavailable,
                allowRetry: allowRetry, lastFinished: lastFinished, now: Date()) else {
            queueIdleWork()
            return
        }
        finished = false; progress = PhotoPreparationProgress(); invalidatedDuringRun = false
        let id = UUID(); token = id; running = true
        let demand = self.demand
        LaunchDiagnostics.mark("Utility preparation started (\(demand))")
        let worker = worker
        let stopped = stoppedTask
        task = Task(priority: .utility) { [weak self] in
            await stopped?.value
            do {
                try Task.checkCancellation()
                let final = try await worker.scan(demand: demand, update: { [weak self] snapshot in
                    Task { @MainActor [weak self] in guard let self, self.token == id, self.running else { return }; self.apply(snapshot) }
                }, progress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.token == id, self.running, progress.checked >= self.progress.checked else { return }
                        self.progress = progress
                    }
                })
                let completedProgress = await worker.progressSnapshot()
                guard let self, self.token == id else { return }
                self.progress = completedProgress
                self.apply(final); self.running = false; self.finished = !self.invalidatedDuringRun; self.invalidatedDuringRun = false; self.lastFinished = Date(); self.task = nil
                LaunchDiagnostics.mark("Utility preparation finished")
                self.queueIdleWork()
            } catch {
                guard let self, self.token == id else { return }; self.running = false; self.task = nil
            }
        }
    }
    func invalidate() {
        idleComplete = false
        if idleTask != nil { pause(invalidate: true) }
        if task != nil { invalidatedDuringRun = true }
        else { finished = false }
    }
    func pauseAndSave() async {
        let pending = task ?? stoppedTask
        pause()
        await pending?.value
        await worker.flush()
    }
    func pause(invalidate: Bool = false) {
        if let idleTask {
            idleTask.cancel()
            self.idleTask = nil
            if demand == .similar { SimilarShotsModel.shared.pause() }
            restoreMetadataProgress()
        }
        if invalidate { idleComplete = false }
        token = UUID()
        if let task { task.cancel(); stoppedTask = task }
        task = nil; running = false
        if invalidate { finished = false }
    }
    func activity(_ kind: PhotoUtility, ids: [String]) {
        guard !ids.isEmpty else { return }
        let worker = worker
        Task { [weak self] in
            let recent = await worker.activity(kind, ids: ids, now: Date().timeIntervalSince1970)
            guard let self, self.versions.accept(recent.version, for: [kind]).contains(kind) else { return }
            self.lists[kind] = recent.ids.filter { !self.removed.contains($0) }; self.revision += 1
        }
    }
    func include(_ assets: [PHAsset], in kind: PhotoUtility) async { apply(await worker.include(assets, in: kind)) }
    func exclude(_ ids: Set<String>, from kind: PhotoUtility) async { apply(await worker.exclude(ids, from: kind)) }
    func clearHistory(_ kind: PhotoUtility) async { apply(await worker.clearHistory(kind)) }
    func remove(_ ids: Set<String>) {
        removed.formUnion(ids)
        lists = lists.mapValues { $0.filter { !removed.contains($0) } }; revision += 1
        Task { [weak self] in guard let self else { return }; self.apply(await self.worker.remove(ids)) }
    }
    func flush() async { await worker.flush() }
}

/// Observe scanner updates only while the review queue is empty.
private struct SwipeCollectionPlaceholder: View {
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var index: PhotoUtilitiesModel
    @Binding var isAwaitingQueueReturn: Bool
    let chooseAlbum: () -> Void

    private var advanced: Bool {
        guard case .category(let kind) = library.swipeUtility else { return false }
        return kind.isSmart || !AdvancedChecks.required(for: kind).isEmpty
    }
    private var scanning: Bool { advanced && index.running && !library.swipeAlbumUnavailable }

    private var title: String {
        if library.swipeAlbumUnavailable { return L10n.text("Album unavailable") }
        if scanning { return library.swipeSourceTitle }
        if !library.libraryHasMedia { return L10n.text("No photos to review") }
        if library.swipeMonth != nil { return L10n.text("Month complete") }
        return library.swipeUtility == nil ? L10n.text("Album complete") : L10n.text("Collection complete")
    }

    private var message: String {
        if library.swipeAlbumUnavailable { return L10n.text("Choose another album or check Photos access.") }
        if scanning { return L10n.text("Matches appear automatically as they’re found.") }
        if library.libraryHasMedia {
            return L10n.text("New photos appear here. Use Return All to Swipe Queue to review this collection again.")
        }
        if library.swipeMonth != nil { return L10n.text("Photos taken in this month appear here.") }
        if library.swipeUtility != nil { return library.swipeUtilityEmptyMessage }
        return L10n.text("New photos in this album will appear here. Originals stay in Apple Photos.")
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: library.swipeAlbumUnavailable ? "rectangle.stack.badge.minus" :
                (scanning ? "magnifyingglass" : "checkmark.circle"))
        } description: {
            Text(message)
        } actions: {
            if advanced {
                SmartScanStatus(index: library.utilities)
            }
            if !library.swipeAlbumUnavailable, let scope = library.swipeQueueReturnScope {
                CollectionReturnAllButton(library: library, scope: scope, busyChanged: { isAwaitingQueueReturn = $0 })
            }
            Button(L10n.text("Choose Album")) { chooseAlbum() }
            if !scanning && !library.swipeAlbumUnavailable {
                Button(L10n.text("Check Again")) { library.refresh() }
            }
        }
    }
}

private struct SmartScanStatus: View {
    @ObservedObject var index: PhotoUtilitiesModel

    @State private var progress = PhotoPreparationProgress()

    var body: some View {
        VStack(spacing: 6) {
            if index.running {
                HStack(spacing: 8) {
                    if progress.total > 0 {
                        ProgressView(value: Double(progress.checked), total: Double(progress.total))
                            .progressViewStyle(.circular).controlSize(.small).tint(.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            if progress.smart {
                                Text(L10n.text("Smart Albums · \(progress.checked) of \(progress.total)"))
                            } else if progress.advanced {
                                Text(L10n.text("Advanced scan · \(progress.checked) of \(progress.total)"))
                            } else {
                                Text(L10n.text("Camera metadata · \(progress.checked) of \(progress.total)"))
                            }
                            if progress.checkingText {
                                Text(L10n.text("Queued text checks: \(progress.pendingDetails)"))
                                    .font(.caption2.monospacedDigit())
                                    .opacity(progress.pendingDetails > 0 ? 1 : 0)
                            }
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Updating quietly…")).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 16)
            }
            if !index.finished, let message = PhotoPreparationRuntime.pauseMessage {
                Label(message, systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
            }
            if index.finished && progress.unavailable > 0 {
                Text(L10n.text("Some photos aren’t available to check yet. Available photos are still included."))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
            }
        }
        .onReceive(index.progressUpdates) { progress = $0 }
    }
}

private struct PhotoUtilityPage: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var index: PhotoUtilitiesModel
    let kind: PhotoUtility?
    var query: String = ""
    private var analyzesPhotos: Bool { kind?.analyzesPhotos ?? true }
    @State private var assets: [PHAsset] = []
    @State private var snapshot: [String] = []
    @State private var cursor = 0
    @State private var loading = false
    @State private var ready = false
    @State private var revalidate = false
    @State private var selecting = false
    @State private var checked: Set<String> = []
    @State private var selected: MediaSelection?
    @StateObject private var viewerSlots = PhotoSlotFrames()
    @State private var viewedPhotoID: String?
    @State private var showingPicker = false
    @State private var clearingHistory = false
    @State private var busy = false
    @State private var generation = UUID()
    private var chosen: [PHAsset] { assets.filter { checked.contains($0.localIdentifier) } }
    private var detail: String {
        guard let kind else { return L10n.text("Closest matches first. Results may include related subjects.") }
        switch kind {
        case .recentlyViewed: return L10n.text("Photos and videos viewed in Keepora.")
        case .recentlyShared: return L10n.text("Shares completed through Keepora.")
        case .documents, .receipts, .handwriting, .qrCodes:
            return L10n.text("Scans while this album is open. Results are saved on this device.")
        case .cameraPhotos: return L10n.text("Found automatically from camera metadata, including photos received from others. Photos without this metadata may not appear.")
        default: return L10n.text("Suggested on this device. Add or remove matches anytime.")
        }
    }
    var body: some View {
        let _ = appLanguageLocale
        ScrollView {
            if let kind {
                CollectionReturnAllButton(library: library, scope: .utility(.category(kind)), busyChanged: { busy = $0 })
                    .padding(.horizontal, 16).padding(.top, 12).disabled(busy || selecting)
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            if analyzesPhotos { SmartScanStatus(index: index) }
            if !library.hasAccess {
                ContentUnavailableView(L10n.text("Photo Access"), systemImage: "photo.badge.exclamationmark",
                    description: Text(L10n.text("Allow access to see your albums. Limited access shows only the items you allow.")))
                Button(L10n.text("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            } else if !ready { ProgressView().frame(maxWidth: .infinity).padding() }
            else if assets.isEmpty && !loading {
                if analyzesPhotos && index.running {
                    ContentUnavailableView(L10n.text("Finding your first matches"), systemImage: kind?.symbol ?? "magnifyingglass",
                        description: Text(L10n.text("Matches appear automatically as they’re found.")))
                } else {
                    ContentUnavailableView(kind == nil ? L10n.text("No matching items") : L10n.text("No photos here yet"),
                        systemImage: kind?.symbol ?? "magnifyingglass")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 4)], spacing: 4) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    Button {
                        if selecting {
                            if !checked.insert(asset.localIdentifier).inserted { checked.remove(asset.localIdentifier) }
                        } else {
                            var transaction = Transaction(); transaction.disablesAnimations = true
                            withTransaction(transaction) { viewedPhotoID = nil; selected = MediaSelection(asset: asset) }
                        }
                    } label: {
                        SimilarShotThumbnailView(asset: asset, favorite: library.isFavorite(asset), livePlaybackEnabled: !selecting && !busy, isPreviewing: selected != nil && (viewedPhotoID ?? selected?.id) == asset.localIdentifier)
                            .modifier(MediaSelectionBadge(selecting: selecting, checked: checked.contains(asset.localIdentifier)))
                    }
                    .buttonStyle(.plain).disabled(busy)
                    .modifier(GridCellFrame(id: asset.localIdentifier)).id(asset.localIdentifier)
                    .accessibilityLabel(asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo"))
                }
            }
            .padding(.horizontal, 4)
            if cursor < snapshot.count {
                ProgressView().padding().task { await loadMore() }
            }
        }
        .modifier(AlbumViewerGrid(slots: viewerSlots, viewedID: viewedPhotoID))
        .modifier(AnalysisInteractionYield())
        .modifier(GridDragSelection(ids: assets.map(\.localIdentifier), enabled: selecting && !busy, checked: $checked))
        .safeAreaInset(edge: .bottom) {
            if selecting {
                if chosen.isEmpty { Color.clear.frame(height: 86) }
                else {
                    VStack(spacing: 6) {
                        Text(L10n.text("\(chosen.count) selected")).font(.caption).foregroundStyle(.secondary)
                        LibraryMediaActionBar(library: library, assets: chosen, busyChanged: { busy = $0 }, deleted: removeDeleted)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10).background(.regularMaterial)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let kind, !selecting && analyzesPhotos && kind != .cameraPhotos {
                    Button { showingPicker = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L10n.text("Add Photos")).disabled(busy || !library.hasAccess)
                }
                if let kind, selecting && !chosen.isEmpty {
                    Menu {
                        Button(analyzesPhotos ? L10n.text("Remove from this category") : L10n.text("Remove from History"), systemImage: "tag.slash") {
                            let ids = Set(chosen.map(\.localIdentifier))
                            Task { await index.exclude(ids, from: kind); checked.removeAll(); selecting = false; await refresh() }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel(L10n.text("More options")).disabled(busy)
                } else if let kind, !selecting && (kind == .recentlyViewed || kind == .recentlyShared) {
                    Menu {
                        Button(L10n.text("Clear History"), role: .destructive) { clearingHistory = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel(L10n.text("More options")).disabled(busy || assets.isEmpty)
                }
                Button(selecting ? L10n.text("Cancel") : L10n.text("Select")) { selecting.toggle(); checked.removeAll() }
                    .disabled(busy || (!selecting && assets.isEmpty))
            }
        }
        .modifier(AnalysisFocus(source: kind.map(SwipeUtilitySource.category)))
        .navigationTitle(L10n.key(kind?.title ?? "Smart Albums")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(busy)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .confirmationDialog(L10n.text("Clear History?"), isPresented: $clearingHistory, titleVisibility: .visible) {
            Button(L10n.text("Clear History"), role: .destructive) { if let kind { Task { await index.clearHistory(kind); await refresh() } } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("Only Keepora’s history is cleared. Your photos stay in Apple Photos.")) }
        .fullScreenCover(item: $selected) { selection in
            AlbumPhotoPreview(library: library, index: AlbumViewerIndex(assets), initialID: selection.id, slots: viewerSlots, hasMore: cursor < snapshot.count,
                sourceRemoved: removeDeleted, loadMore: {
                    await loadMore()
                    return AlbumViewerPage(assets: assets, hasMore: cursor < snapshot.count)
                }, onPage: { viewedPhotoID = $0 })
        }
        .sheet(isPresented: $showingPicker, onDismiss: { Task { await refresh() } }) {
            if let kind { UtilityPhotoPicker(library: library, index: index, kind: kind) }
        }
        .task(id: "\(scenePhase)-\(library.libraryChangeRevision)") {
            guard scenePhase == .active, library.hasAccess else { return }
            await index.restore(); await refresh()
        }
        .task(id: index.revision) {
            guard ready, !selecting, !busy, selected == nil, !showingPicker else { return }
            if let kind, snapshot == index.ids(for: kind) { return }
            if !assets.isEmpty {
                do { try await PhotoAnalysisGate.shared.waitForIdle() } catch { return }
            }
            await refresh(preserveVisible: true)
        }
        .onChange(of: selecting) { _, value in if !value { Task { await refresh() } } }
        .onChange(of: selected?.id) { _, value in if value == nil { Task { await refresh() } } }
        .onChange(of: busy) { _, value in if !value { Task { await refresh() } } }
        .onChange(of: library.libraryChangeRevision) { _, _ in
            revalidate = true
            if !selecting && !busy && selected == nil && !showingPicker { Task { await refresh() } }
        }
        .onChange(of: library.authorization) { _, _ in
            generation = UUID(); assets = []; snapshot = []; checked.removeAll(); selected = nil; selecting = false; ready = false
            if library.hasAccess { Task { await refresh() } }
        }
        .onChange(of: library.deletionRevision) { old, _ in removeDeleted(library.deletedIDs(since: old)) }
        .onDisappear { generation = UUID() }
    }
    private func refresh(preserveVisible: Bool = false) async {
        guard library.hasAccess, !ready || (!selecting && !busy && selected == nil && !showingPicker) else { return }
        let token = UUID(); generation = token
        let incoming: [String]
        if let kind { incoming = index.ids(for: kind) }
        else {
            let results = await index.worker.search(query)
            guard generation == token, !Task.isCancelled, !selecting, selected == nil, library.hasAccess else { return }
            incoming = results
        }
        let order: [String]
        if preserveVisible && !revalidate && !assets.isEmpty {
            order = UtilityScanSchedule.stableOrder(visible: assets.map(\.localIdentifier), incoming: incoming)
        } else { order = incoming }
        let end = min(max(64, cursor), order.count)
        let desired = Array(order.prefix(end))
        let available = revalidate ? [] : assets
        let known = Dictionary(available.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = desired.filter { known[$0] == nil }
        let loadedAssets = missing.isEmpty ? [] : await index.worker.assets(missing)
        guard generation == token, !Task.isCancelled, library.hasAccess, !selecting,
              selected == nil, !showingPicker, !busy else { return }
        snapshot = order
        let found = Dictionary(loadedAssets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        assets = desired.compactMap { found[$0] ?? known[$0] }; cursor = end; ready = true; revalidate = false
    }
    private func loadMore() async {
        guard !loading, cursor < snapshot.count else { return }; loading = true
        let token = generation, end = min(cursor + 64, snapshot.count)
        let page = await index.worker.assets(Array(snapshot[cursor..<end]))
        guard generation == token else { loading = false; return }
        let existing = Set(assets.map(\.localIdentifier))
        assets.append(contentsOf: page.filter { !existing.contains($0.localIdentifier) })
        cursor = end; loading = false
    }
    private func removeDeleted(_ ids: Set<String>) {
        index.remove(ids); assets.removeAll { ids.contains($0.localIdentifier) }; checked.subtract(ids)
    }
}

private struct UtilityPhotoPicker: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var index: PhotoUtilitiesModel
    let kind: PhotoUtility
    @State private var pager = AlbumContentsPager()
    @State private var assets: [PHAsset] = []
    @State private var checked: Set<String> = []
    @State private var loading = false
    @State private var more = true
    @State private var saving = false
    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 4)], spacing: 4) {
                    ForEach(assets, id: \.localIdentifier) { asset in
                        Button {
                            if !checked.insert(asset.localIdentifier).inserted { checked.remove(asset.localIdentifier) }
                        } label: {
                            SimilarShotThumbnailView(asset: asset, favorite: library.isFavorite(asset), livePlaybackEnabled: false)
                                .modifier(MediaSelectionBadge(selecting: true, checked: checked.contains(asset.localIdentifier)))
                        }
                        .buttonStyle(.plain).disabled(saving).modifier(GridCellFrame(id: asset.localIdentifier))
                    }
                }.padding(4)
                if more { ProgressView().padding().task { await load() } }
            }
            .modifier(GridDragSelection(ids: assets.map(\.localIdentifier), enabled: !saving, checked: $checked))
            .navigationTitle(L10n.text("Add Photos")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Add")) {
                        saving = true
                        Task {
                            let excluded = Set(library.decisions.compactMap { $0.value == LibrarySection.removed.rawValue ? $0.key : nil })
                            let chosen = assets.filter { checked.contains($0.localIdentifier) && !excluded.contains($0.localIdentifier) }
                            if library.hasAccess { await index.include(chosen, in: kind) }
                            dismiss()
                        }
                    }.disabled(checked.isEmpty || saving)
                }
            }
        }
        .onChange(of: library.authorization) { _, _ in dismiss() }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.large]).preferredColorScheme(.dark)
    }
    private func load() async {
        guard !loading, more else { return }; loading = true
        let page = await pager.next(in: nil, excluding: Set(library.decisions.compactMap { $0.value == LibrarySection.removed.rawValue ? $0.key : nil }))
        assets.append(contentsOf: page.assets); more = page.hasMore; loading = false
    }
}

private struct SimilarShotGroup: Identifiable {
    let id: String
    let assets: [PHAsset]
}

/// One local-only thumbnail request. Cancellation resumes the continuation once.
private final class SimilarShotThumbnail: @unchecked Sendable {
    struct Sample: Sendable {
        let image: UIImage
        let pixels: CGImage
        let orientation: CGImagePropertyOrientation
        let degraded: Bool

        init?(_ image: UIImage, degraded: Bool) {
            guard let pixels = image.cgImage else { return nil }
            self.image = image
            self.pixels = pixels
            self.degraded = degraded
            switch image.imageOrientation {
            case .up: orientation = .up
            case .down: orientation = .down
            case .left: orientation = .left
            case .right: orientation = .right
            case .upMirrored: orientation = .upMirrored
            case .downMirrored: orientation = .downMirrored
            case .leftMirrored: orientation = .leftMirrored
            case .rightMirrored: orientation = .rightMirrored
            @unknown default: orientation = .up
            }
        }
    }

    private var fallback: Sample?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Sample?, Error>?
    private var request: PHImageRequestID?
    private var deadline: Task<Void, Never>?
    private var completed = false
    private var cancelled = false

    func read(_ asset: PHAsset, forRecognition: Bool = false, previewSide: CGFloat = 1600) async throws -> Sample? {
        let side: CGFloat = forRecognition ? previewSide : 224
        let targetSize = CGSize(width: side, height: side)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                lock.unlock()
                let timeout = Task.detached(priority: .utility) { [self] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    finish(nil)
                }
                lock.lock()
                let alreadyCompleted = completed
                if !alreadyCompleted { deadline = timeout }
                lock.unlock()
                if alreadyCompleted { timeout.cancel(); return }
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = false
                // A fast-only request can return nil even for a local image.
                // Let PhotoKit produce a bounded final preview on a cache miss.
                options.deliveryMode = .opportunistic
                options.resizeMode = .exact
                let id = PHImageManager.default().requestImage(for: asset,
                    targetSize: targetSize, contentMode: .aspectFit, options: options) { [self] image, info in
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
                    let cloudOnly = (info?[PHImageResultIsInCloudKey] as? Bool) == true
                    let stopped = (info?[PHImageCancelledKey] as? Bool) == true || info?[PHImageErrorKey] != nil
                    if let image, let sample = Sample(image, degraded: degraded) {
                        if !degraded { finish(sample); return }
                        // A small preview is useful for positive matches only. Wait
                        // for the final local image before accepting a negative.
                        lock.lock()
                        if forRecognition && !completed { fallback = sample }
                        lock.unlock()
                    }
                    if !degraded || cloudOnly || stopped { finish(nil) }
                }
                lock.lock(); request = id; let shouldCancel = completed || cancelled; lock.unlock()
                if shouldCancel { PHImageManager.default().cancelImageRequest(id) }
            }
        } onCancel: { [self] in cancel() }
    }
    private func finish(_ image: Sample?) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation, request = self.request, deadline = self.deadline
        self.continuation = nil; self.deadline = nil
        let result = image ?? fallback
        fallback = nil
        lock.unlock()
        deadline?.cancel()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        continuation?.resume(returning: result)
    }
    private func cancel() {
        lock.lock(); cancelled = true
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation, request = self.request, deadline = self.deadline
        self.continuation = nil; self.deadline = nil
        lock.unlock()
        deadline?.cancel()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        continuation?.resume(throwing: CancellationError())
    }
}

/// Reads only locally available file metadata; never downloads an original or
/// decodes its full-resolution pixels. Nil means unavailable and stays retryable.
private final class CameraPhotoMetadata: @unchecked Sendable {
    private let asset: PHAsset
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool?, Error>?
    private var request: PHContentEditingInputRequestID?
    private var deadline: Task<Void, Never>?
    private var completed = false
    private var cancelled = false
    init(asset: PHAsset) { self.asset = asset }

    func read() async throws -> Bool? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                lock.unlock()
                let timeout = Task.detached(priority: .utility) { [self] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    finish(nil)
                }
                lock.lock()
                let alreadyCompleted = completed
                if !alreadyCompleted { deadline = timeout }
                lock.unlock()
                if alreadyCompleted { timeout.cancel(); return }
                let options = PHContentEditingInputRequestOptions()
                options.isNetworkAccessAllowed = false
                // Read original capture metadata even when an edit recipe exists.
                options.canHandleAdjustmentData = { _ in true }
                let id = asset.requestContentEditingInput(with: options) { [self] input, _ in
                    guard let url = input?.fullSizeImageURL else { finish(nil); return }
                    Task.detached(priority: .utility) { [self] in
                        let result: Bool? = autoreleasepool {
                            let options = [kCGImageSourceShouldCache as String: false] as CFDictionary
                            guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
                                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any] else { return nil }
                            let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
                            return CameraPhotoPolicy.matches(make: tiff?[kCGImagePropertyTIFFMake as String] as? String,
                                model: tiff?[kCGImagePropertyTIFFModel as String] as? String, isScreenshot: false)
                        }
                        finish(result)
                    }
                }
                lock.lock(); request = id; let shouldCancel = completed || cancelled; lock.unlock()
                if shouldCancel { asset.cancelContentEditingInputRequest(id) }
            }
        } onCancel: { [self] in cancel() }
    }
    private func finish(_ result: Bool?) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation, request = self.request, deadline = self.deadline
        self.continuation = nil; self.deadline = nil
        lock.unlock()
        deadline?.cancel()
        if let request { asset.cancelContentEditingInputRequest(request) }
        continuation?.resume(returning: result)
    }
    private func cancel() {
        lock.lock(); cancelled = true
        guard !completed else { lock.unlock(); return }
        completed = true
        let continuation = self.continuation, request = self.request, deadline = self.deadline
        self.continuation = nil; self.deadline = nil
        lock.unlock()
        deadline?.cancel()
        if let request { asset.cancelContentEditingInputRequest(request) }
        continuation?.resume(throwing: CancellationError())
    }
}

/// All Photos enumeration, thumbnail decoding, Vision work and disk I/O stay on
/// this worker. No scanner is created or awaited by the app's launch refresh.
private actor SimilarShotScanner {
    private var lastProgress = PhotoPreparationProgress()
    func progressSnapshot() -> PhotoPreparationProgress { lastProgress }
    private struct Checkpoint: Codable {
        let firstID: String?
        var lastID: String?
        var captured: Double?
        var unavailable = 0
        let librarySignature: String?
    }
    private func checkpoint() -> Checkpoint? {
        guard let url = Self.cacheURL("cursor"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Checkpoint.self, from: data)
    }
    private func saveCheckpoint(_ checkpoint: Checkpoint?) {
        guard let url = Self.cacheURL("cursor") else { return }
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else {
            try? FileManager.default.removeItem(at: url); return
        }
        if let checkpoint, let data = try? JSONEncoder().encode(checkpoint) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else { try? FileManager.default.removeItem(at: url) }
    }
    struct Record: Codable {
        let id: String
        let modified: Double
        let hash: UInt64
        let ratio: Double
        let screenshot: Bool
        var verified: Data? = nil
        var matchedID: String? = nil
    }
    private struct SavedMember: Codable { let id: String; let modified: Double }
    private struct SavedGroup: Codable { let members: [SavedMember] }
    private var records: [String: Record] = [:]
    private var loaded = false
    private let recordLimit = 2048
    private static func cacheURL(_ name: String) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        var directory = support.appendingPathComponent("Keepora-similar-v1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        let destination = directory.appendingPathComponent(name + ".json")
        if !FileManager.default.fileExists(atPath: destination.path),
           let old = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PhotoCleaner-similar-v1-" + name + ".json"),
           let data = try? Data(contentsOf: old) {
            if (try? data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
                try? FileManager.default.removeItem(at: old)
            }
        }
        return destination
    }
    private func modified(_ asset: PHAsset) -> Double { asset.modificationDate?.timeIntervalSince1970 ?? 0 }

    func restore() -> [SimilarShotGroup] {
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { return [] }
        guard let url = Self.cacheURL("groups"), let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([SavedGroup].self, from: data) else { return [] }
        // Resolve many groups per PhotoKit request while still checking each
        // member's modification date and current visibility on every restore.
        let ids = Array(Set(saved.flatMap { $0.members.map(\.id) }))
        var available: [String: PHAsset] = [:]
        for start in stride(from: 0, to: ids.count, by: 256) {
            guard !Task.isCancelled else { return [] }
            let batch = Array(ids[start..<min(start + 256, ids.count)])
            let result = PHAsset.fetchAssets(withLocalIdentifiers: batch, options: nil)
            result.enumerateObjects { asset, _, _ in
                if !asset.isHidden { available[asset.localIdentifier] = asset }
            }
        }
        return saved.compactMap { group in
            var seen = Set<String>()
            var assets = group.members.compactMap { member -> PHAsset? in
                guard seen.insert(member.id).inserted, let asset = available[member.id],
                      modified(asset) == member.modified else { return nil }
                return asset
            }
            assets.sort { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            return assets.count > 1 ? SimilarShotGroup(id: assets.map(\.localIdentifier).min()!, assets: assets) : nil
        }
    }

    private func loadRecords() {
        guard !loaded else { return }; loaded = true
        guard let url = Self.cacheURL("features"), let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Record].self, from: data) else { return }
        for record in saved { records[record.id] = record }
    }
    func resetCache() {
        records.removeAll(); previews.removeAll(); observations.removeAll(); loaded = false
        for name in ["groups", "features", "cursor"] {
            if let url = Self.cacheURL(name) { try? FileManager.default.removeItem(at: url) }
        }
    }
    private func save(_ groups: [SimilarShotGroup]) {
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { resetCache(); return }
        let saved = groups.map { SavedGroup(members: $0.assets.map { SavedMember(id: $0.localIdentifier, modified: modified($0)) }) }
        if let url = Self.cacheURL("groups"), let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        if let url = Self.cacheURL("features"), let data = try? JSONEncoder().encode(Array(records.values)) { try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    private func fingerprint(_ image: CGImage) -> UInt64? {
        var pixels = [UInt8](repeating: 0, count: 72)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 9, height: 8, bitsPerComponent: 8,
                bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            var hash: UInt64 = 0
            for row in 0..<8 { for column in 0..<8 {
                if bytes[row * 9 + column] > bytes[row * 9 + column + 1] { hash |= UInt64(1) << (row * 8 + column) }
            } }
            return hash
        }
    }

    // PhotoKit may wait for a local preview. Never hold the shared Vision slot
    // during I/O. Only the current image and a small rolling preview set stay live.
    private var previews: [String: CGImage] = [:]
    private var observations: [String: VNFeaturePrintObservation] = [:]

    private func preview(_ asset: PHAsset) async throws -> CGImage? {
        let id = asset.localIdentifier
        if let cached = previews[id] { return cached }
        try await PhotoAnalysisGate.shared.waitForIdle()
        guard PhotoPreparationRuntime.canRun,
              await MainActor.run(body: { PhotoUtilitiesModel.shared.demand == .similar }),
              let image = try await SimilarShotThumbnail().read(asset)?.pixels else { return nil }
        if previews.count >= 24 { previews.removeAll(keepingCapacity: true) }
        // Never retain unexpectedly large previews.
        if image.bytesPerRow * image.height <= 512 * 1024 { previews[id] = image }
        return image
    }

    private func prepareHash(_ asset: PHAsset) -> Task<UInt64?, Never>? {
        if records[asset.localIdentifier]?.modified == modified(asset) { return nil }
        return Task(priority: .utility) {
            guard let image = try? await self.preview(asset), !Task.isCancelled else { return nil }
            return self.fingerprint(image)
        }
    }

    private func observation(_ asset: PHAsset) async throws -> VNFeaturePrintObservation? {
        let id = asset.localIdentifier
        if let cached = observations[id] { return cached }
        guard let image = try await preview(asset) else { return nil }
        let result = try await PhotoAnalysisGate.shared.perform(demand: .similar) {
            try await self.featurePrint(image)
        }
        if observations.count >= 128 { observations.removeAll(keepingCapacity: true) }
        observations[id] = result
        return result
    }

    private func featurePrint(_ image: CGImage) throws -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        #if targetEnvironment(simulator)
        request.useSimulatorCPU()
        #endif
        request.preferBackgroundProcessing = true
        try VNImageRequestHandler(cgImage: image, options: ScanImageOptions.options).perform([request])
        return request.results?.first
    }

    // A cached negative is valid only for the exact same ranked candidates.
    // Stable digests avoid storing eight extra identifiers per library photo.
    private func comparisonKey(_ candidates: [Record]) -> Data {
        var digest = SHA256()
        for candidate in candidates {
            digest.update(data: Data("\(candidate.id.utf8.count):\(candidate.id):\(candidate.modified.bitPattern);".utf8))
        }
        return Data(digest.finalize())
    }


    private func closest(to record: Record, ids: Set<String>) -> [Record] {
        let eligible = ids.compactMap { records[$0] }.filter {
            $0.id != record.id && SimilarShotCandidatePolicy.accepts(hash: record.hash, ratio: record.ratio,
                screenshot: record.screenshot, otherHash: $0.hash, otherRatio: $0.ratio, otherScreenshot: $0.screenshot)
        }
        return Array(eligible.sorted { lhs, rhs in
            let a = (lhs.hash ^ record.hash).nonzeroBitCount
            let b = (rhs.hash ^ record.hash).nonzeroBitCount
            return a == b ? lhs.id < rhs.id : a < b
        }.prefix(8))
    }

    func scan(seed: [SimilarShotGroup], update: @escaping @Sendable ([SimilarShotGroup], Int, Int) -> Void,
              progress: @escaping @Sendable (PhotoPreparationProgress) -> Void) async throws -> (groups: [SimilarShotGroup], requiresAnotherPass: Bool) {
        loadRecords()
        let librarySignature = await UtilityLibrarySignature.current()
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.wantsIncrementalChangeDetails = false
        let result = PHAsset.fetchAssets(with: options)
        let total = result.count
        let firstID = result.firstObject?.localIdentifier
        let savedCheckpoint = checkpoint()
        var cursor = savedCheckpoint ?? Checkpoint(firstID: firstID, librarySignature: librarySignature)
        var start = 0
        if let lastID = cursor.lastID,
           let asset = PHAsset.fetchAssets(withLocalIdentifiers: [lastID], options: nil).firstObject {
            let index = result.index(of: asset)
            if index != NSNotFound { start = min(index + 1, total) }
        }
        if start == 0, cursor.lastID != nil, let captured = cursor.captured {
            var lower = 0, upper = total
            while lower < upper {
                let middle = (lower + upper) / 2
                let date = result.object(at: middle).creationDate?.timeIntervalSince1970 ?? -.greatestFiniteMagnitude
                if date > captured { lower = middle + 1 } else { upper = middle }
            }
            start = lower // Recheck equal-date ties rather than skipping them.
        }
        var completed = false
        var present = Set<String>()
        var members: [String: PHAsset] = [:]
        var clusters = SimilarShotClusters(seed.map { $0.assets.map(\.localIdentifier) })
        for group in seed { for asset in group.assets { members[asset.localIdentifier] = asset } }
        func groups() -> [SimilarShotGroup] {
            clusters.groups.compactMap { ids in
                let assets = ids.compactMap { members[$0] }.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
                return assets.count > 1 ? SimilarShotGroup(id: ids.min()!, assets: assets) : nil
            }.sorted { ($0.assets.first?.creationDate ?? .distantPast) > ($1.assets.first?.creationDate ?? .distantPast) }
        }
        var current = seed
        // The lightweight library index can still be large. Bound periodic
        // writes by elapsed time, even during a fast pass over cached records.
        let clock = ContinuousClock()
        var nextSave = clock.now.advanced(by: .seconds(15))
        var nextReport = clock.now
        var nextGroups = clock.now
        var fingerprintReads = 0
        var comparisons = 0
        defer {
            previews.removeAll(); observations.removeAll()
            if !completed { current = groups() }
            if completed && start == 0 { records = records.filter { present.contains($0.key) } }
            save(current)
            saveCheckpoint(completed ? nil : cursor)
        }
        update(current, start, total)
        var order: [String] = []
        var window: [String: PHAsset] = [:]
        var bands: [UInt64: Set<String>] = [:]
        func appendToWindow(_ record: Record, _ asset: PHAsset) {
            order.append(record.id)
            window[record.id] = asset
            for key in SimilarShotCandidatePolicy.bandKeys(record.hash) { bands[key, default: []].insert(record.id) }
            if order.count > recordLimit {
                let evicted = order.removeFirst()
                window.removeValue(forKey: evicted)
                if let previous = records[evicted] {
                    for key in SimilarShotCandidatePolicy.bandKeys(previous.hash) { bands[key]?.remove(evicted) }
                }
            }
        }
        // A resumed scan needs the preceding neighbors, not arbitrary records
        // from a dictionary or assets outside the current Photos permission.
        for i in max(0, start - recordLimit)..<start {
            let asset = result.object(at: i)
            if let cached = records[asset.localIdentifier], cached.modified == modified(asset) {
                appendToWindow(cached, asset)
            }
        }
        var changed = false
        var status = PhotoPreparationProgress(checked: start, total: total, unavailable: cursor.unavailable)
        lastProgress = status; progress(status)
        // Start the next local thumbnail while comparing the current one.
        // Only the consumer advances the checkpoint and the comparison window.
        let automatic = await MainActor.run { PhotoUtilitiesModel.shared.automaticRecognition }
        var hashes = ScanReadAhead<UInt64?>(capacity: automatic ? 1 : PhotoPreparationRuntime.pacing.capacity(metadata: false))
        defer { hashes.cancel() }
        for index in start..<total {
            try Task.checkCancellation()
            if clock.now >= nextSave {
                try await PhotoAnalysisGate.shared.waitForIdle()
                current = groups()
                save(current)
                saveCheckpoint(cursor)
                nextSave = clock.now.advanced(by: .seconds(15))
            }
            if index % 16 == 0 { await Task.yield() }
            if !PhotoPreparationRuntime.canRun {
                throw CancellationError()
            }
            let asset = result.object(at: index), id = asset.localIdentifier
            present.insert(id)
            hashes.fill(from: index, count: total) { position in
                prepareHash(position == index ? asset : result.object(at: position))
            }
            var record: Record
            if let task = hashes.take(index) {
                if automatic {
                    do { try await Task.sleep(for: .milliseconds(45)) }
                    catch { task.cancel(); throw error }
                }
                fingerprintReads += 1
                let value = await withTaskCancellationHandler {
                    await task.value
                } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard let hash = value else {
                    records.removeValue(forKey: id)
                    status.checked = index + 1; status.unavailable += 1
                    cursor.lastID = id; cursor.captured = asset.creationDate?.timeIntervalSince1970; cursor.unavailable = status.unavailable
                    if clock.now >= nextReport {
                        lastProgress = status; progress(status)
                        nextReport = clock.now.advanced(by: .milliseconds(500))
                    }
                    continue
                }
                record = Record(id: id, modified: modified(asset), hash: hash,
                    ratio: Double(asset.pixelWidth) / Double(max(1, asset.pixelHeight)),
                    screenshot: asset.mediaSubtypes.contains(.photoScreenshot))
            } else if let cached = records[id], cached.modified == modified(asset) {
                record = cached
            } else {
                // A library change invalidated a cache hit during read-ahead.
                throw CancellationError()
            }

            // Keep the same 2,048-photo comparison window and Vision threshold.
            // Unique photos need only a thumbnail hash, never a feature print.
            var candidateIDs = Set(order.suffix(24))
            for key in SimilarShotCandidatePolicy.bandKeys(record.hash) { candidateIDs.formUnion(bands[key] ?? []) }
            let candidates = closest(to: record, ids: candidateIDs)
            let key = candidates.isEmpty ? nil : comparisonKey(candidates)
            let intact = record.matchedID.map { clusters.containsPair(id, $0) } ?? true
            if candidates.isEmpty {
                record.verified = nil
                record.matchedID = nil
            } else if !SimilarShotCandidatePolicy.canReuse(previous: record.verified, current: key, groupIntact: intact) {
                record.verified = nil
                record.matchedID = nil
                var failed = false
                comparisons += 1
                if let currentPrint = try? await observation(asset) {
                    for candidate in candidates {
                        try Task.checkCancellation()
                        guard let previous = window[candidate.id],
                              let other = try? await observation(previous) else {
                            failed = true
                            continue
                        }
                        var distance: Float = 1
                        do { try currentPrint.computeDistance(&distance, to: other) }
                        catch { failed = true; continue }
                        guard distance <= 0.22 else { continue }
                        members[id] = asset; members[candidate.id] = previous
                        if clusters.link(id, candidate.id) { changed = true }
                        record.matchedID = candidate.id
                        failed = false
                        break
                    }
                } else { failed = true }
                try Task.checkCancellation()
                if failed { status.unavailable += 1 }
                else { record.verified = key }
            }
            records[id] = record
            appendToWindow(record, asset)
            status.checked = index + 1
            cursor.lastID = id; cursor.captured = asset.creationDate?.timeIntervalSince1970; cursor.unavailable = status.unavailable
            if clock.now >= nextReport {
                lastProgress = status; progress(status)
                nextReport = clock.now.advanced(by: .milliseconds(500))
            }
            if changed && clock.now >= nextGroups {
                current = groups(); update(current, index + 1, total); changed = false
                nextGroups = clock.now.advanced(by: .seconds(1))
            }
        }
        LaunchDiagnostics.mark("Similar Shots finished: \(fingerprintReads) fingerprint reads, \(comparisons) candidate sets checked")
        current = groups()
        lastProgress = status; progress(status)
        completed = true
        let newest = PHFetchOptions(); newest.predicate = options.predicate
        newest.sortDescriptors = options.sortDescriptors; newest.fetchLimit = 1
        let newestID = PHAsset.fetchAssets(with: newest).firstObject?.localIdentifier
        return (current, cursor.firstID != firstID || newestID != firstID || cursor.librarySignature != librarySignature)
    }
}

@MainActor
private final class SimilarShotsModel: ObservableObject {
    static let shared = SimilarShotsModel()
    @Published private(set) var groupRevision = 0
    @Published var groups: [SimilarShotGroup] = [] {
        didSet { groupRevision &+= 1 }
    }
    @Published private(set) var running = false
    @Published private(set) var finished = false
    @Published private(set) var progress = PhotoPreparationProgress()
    private var lastFinished: Date?
    private var invalidatedDuringRun = false
    private let worker = SimilarShotScanner()
    private var task: Task<Void, Never>?
    private var stoppedTask: Task<Void, Never>?
    private var restoreTask: Task<[SimilarShotGroup], Never>?
    private var restored = false
    private var token = UUID()
    private var excludedIDs: Set<String> = []

    func restore() async {
        await stoppedTask?.value
        guard !restored, task == nil else { return }
        let pending: Task<[SimilarShotGroup], Never>
        if let restoreTask { pending = restoreTask }
        else {
            let worker = worker
            pending = Task(priority: .utility) { await worker.restore() }
            restoreTask = pending
        }
        let restoreToken = token
        let cached = await pending.value
        guard token == restoreToken, !restored else { return }
        restored = true; restoreTask = nil
        groups = filtered(cached)
    }
    private func filtered(_ groups: [SimilarShotGroup]) -> [SimilarShotGroup] {
        groups.compactMap { group in
            let assets = group.assets.filter { !excludedIDs.contains($0.localIdentifier) }
            return assets.count > 1 ? SimilarShotGroup(id: group.id, assets: assets) : nil
        }
    }
    func waitForCurrentPass() async { await task?.value }

    func prepare(allowRetry: Bool = false) {
        guard PhotoUtilitiesModel.shared.demand == .similar, PhotoPreparationRuntime.canRun,
              PhotoPreparationPolicy.shouldStart(running: task != nil, finished: finished, unavailable: progress.unavailable,
                allowRetry: allowRetry, lastFinished: lastFinished, now: Date()) else { return }
        finished = false; progress = PhotoPreparationProgress(); invalidatedDuringRun = false
        let id = UUID(); token = id; running = true
        LaunchDiagnostics.mark("Similar Shots preparation started")
        let seed = groups, worker = worker
        let stopped = stoppedTask
        task = Task(priority: .utility) { [weak self] in
            await stopped?.value
            do {
                try Task.checkCancellation()
                let result = try await worker.scan(seed: seed, update: { [weak self] groups, _, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.token == id, self.running else { return }
                        self.groups = self.filtered(groups)
                    }
                }, progress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.token == id, self.running, progress.checked >= self.progress.checked else { return }
                        self.progress = progress
                    }
                })
                let completedProgress = await worker.progressSnapshot()
                guard let self, self.token == id else { return }
                self.progress = completedProgress
                self.groups = self.filtered(result.groups); self.running = false; self.finished = !self.invalidatedDuringRun && !result.requiresAnotherPass; self.invalidatedDuringRun = false; self.lastFinished = Date(); self.task = nil
                if !self.finished { self.refreshSavedGroups() }
                LaunchDiagnostics.mark("Similar Shots preparation finished")
            } catch {
                guard let self, self.token == id else { return }
                self.running = false; self.task = nil
            }
        }
    }
    func refreshSavedGroups() { restored = false; restoreTask = nil }
    func invalidate() {
        restored = false; restoreTask = nil
        if task != nil { invalidatedDuringRun = true }
        else { finished = false }
    }
    func pauseAndSave() async {
        let pending = task ?? stoppedTask
        pause()
        await pending?.value
        restored = false; restoreTask = nil
    }
    func pause(invalidate: Bool = false) {
        token = UUID()
        if let task { task.cancel(); stoppedTask = task }
        task = nil; running = false
        restored = false; restoreTask = nil
        if invalidate { finished = false; restored = false; restoreTask = nil }
    }
    func remove(_ ids: Set<String>) {
        excludedIDs.formUnion(ids); groups = filtered(groups)
    }
    func clear() {
        let previous = task ?? stoppedTask, worker = worker
        pause(invalidate: true); excludedIDs.removeAll(); groups = []; restored = false
        restoreTask?.cancel(); restoreTask = nil
        Task(priority: .utility) {
            await previous?.value
            await worker.resetCache()
        }
    }
}

/// One shared preparation session serves both the UI and system background
/// grants. iOS owns grant duration and launch timing; checkpoints own progress.
@MainActor
enum UtilityBackgroundWork {
    static let identifier = (Bundle.main.bundleIdentifier ?? "com.hanminthant.photocleaner") + ".utility-preparation"
    private static let signatureKey = "Keepora.preparation.completedLibrary.v1"
    private static var registered = false
    private enum Grant {
        case short(UIBackgroundTaskIdentifier)
        case processing(BGProcessingTask)
    }
    private struct Run {
        let id: UUID
        let grant: Grant
        var operation: Task<Void, Never>?
    }
    private static var run: Run?
    private static var closing: Task<Void, Never>?
    private static var similar: SimilarShotsModel { .shared }
    private static var utilities: PhotoUtilitiesModel { .shared }

    static func restoreCollections() async {
        // Independent cache actors can publish as soon as each is ready.
        // Keep expensive Vision work behind the existing shared gate.
        let index = utilities
        async let cachedAlbums: Void = index.restore()
        await similar.restore()
        await cachedAlbums
    }
    private static var hasAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }
    static func register() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in
                guard run == nil, closing == nil, UIApplication.shared.applicationState != .active else {
                    processing.setTaskCompleted(success: true); return
                }
                let id = UUID()
                processing.expirationHandler = { Task { @MainActor in await finish(id, success: false) } }
                begin(id, grant: .processing(processing))
            }
        }
    }
    private static func schedule() {
        guard registered, hasAccess else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = false; request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { LaunchDiagnostics.mark("Background preparation deferred by system") }
    }
    static func leaveApp() {
        guard hasAccess else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier); return }
        schedule()
        guard run == nil, closing == nil else { return }
        let id = UUID()
        let lease = UIApplication.shared.beginBackgroundTask(withName: "Prepare utility collections") {
            Task { @MainActor in await finish(id, success: false) }
        }
        guard lease != .invalid else {
            run = Run(id: id, grant: .short(.invalid))
            Task { await finish(id, success: false) }
            return
        }
        begin(id, grant: .short(lease))
    }
    private static func begin(_ id: UUID, grant: Grant) {
        run = Run(id: id, grant: grant)
        // A system background launch may have no visible scene or battery observer.
        utilities.powerChanged(foreground: false, start: false)
        let operation = Task { @MainActor in
            await restoreCollections()
            let success = await prepareUntilFinished()
            await finish(id, success: success)
        }
        run?.operation = operation
    }
    private static func finish(_ id: UUID, success: Bool) async {
        guard let current = run, current.id == id else { return }
        if let closing { await closing.value; return }
        // Keep the grant owned until both workers have drained and saved. A
        // foreground transition must not start another pass during this await.
        let cleanup = Task { @MainActor in
            current.operation?.cancel()
            await similar.pauseAndSave(); await utilities.pauseAndSave()
            switch current.grant {
            case .short(let lease):
                if lease != .invalid { UIApplication.shared.endBackgroundTask(lease) }
            case .processing(let task): task.expirationHandler = nil; task.setTaskCompleted(success: success)
            }
            if !success || !utilities.finished || utilities.progress.unavailable > 0 {
                schedule()
            } else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
            run = nil
        }
        closing = cleanup
        await cleanup.value
        closing = nil
    }
    static func enterForeground() async {
        if let closing { await closing.value }
        if let current = run { await finish(current.id, success: false) }
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
        utilities.powerChanged(foreground: true, start: false)
        similar.refreshSavedGroups()
        let stamp = await UtilityLibrarySignature.current()
        if UserDefaults.standard.string(forKey: signatureKey) != stamp {
            similar.invalidate(); utilities.invalidate()
        }
    }
    /// Runs until complete inside the current foreground/background grant.
    /// Interrupted or unavailable work is saved and requested again later.
    @discardableResult static func prepareUntilFinished() async -> Bool {
        guard hasAccess, PhotoPreparationRuntime.canRun else { return false }
        var stamp = await UtilityLibrarySignature.current()
        if UserDefaults.standard.string(forKey: signatureKey) != stamp {
            similar.invalidate(); utilities.invalidate()
        }
        var allowRetry = true
        while !Task.isCancelled && hasAccess && PhotoPreparationRuntime.canRun {
            await restoreCollections()
            guard !Task.isCancelled else { return false }
            if utilities.demand == .similar { similar.prepare(allowRetry: allowRetry) }
            utilities.prepare(allowRetry: allowRetry)
            allowRetry = false
            do {
                while similar.running || utilities.running {
                    try await Task.sleep(for: .milliseconds(300))
                }
                try Task.checkCancellation()
            } catch { return false }
            if (utilities.demand != .similar || similar.finished) && utilities.finished {
                let latest = await UtilityLibrarySignature.current()
                if latest != stamp {
                    stamp = latest; similar.invalidate(); utilities.invalidate(); continue
                }
                UserDefaults.standard.set(latest, forKey: signatureKey)
                return true
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return false }
        }
        return false
    }
}

/// Limit-one metadata queries detect changed libraries without decoding images
/// or enumerating all assets merely to decide whether cached work is current.
private actor UtilityLibrarySignature {
    static func current() async -> String {
        await Task.detached(priority: .utility) {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            options.wantsIncrementalChangeDetails = false
            let count = PHAsset.fetchAssets(with: options).count
            options.fetchLimit = 1
            options.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: false)]
            let latest = PHAsset.fetchAssets(with: options).firstObject
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue
            return "\(status)-\(count)-\(latest?.localIdentifier ?? "none")-\(latest?.modificationDate?.timeIntervalSince1970 ?? 0)"
        }.value
    }
}

/// Shared gallery actions. Selection routes always add only; a single-photo
/// route may also manage existing album memberships through the same picker.
private struct LibraryMediaActionBar: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let assets: [PHAsset]
    var manageMemberships = false
    var sourceAlbum: PHAssetCollection?
    var busyChanged: (Bool) -> Void = { _ in }
    var deleted: (Set<String>) -> Void = { _ in }
    var albumsChanged: () -> Void = {}
    var removedFromAlbum: (Set<String>) -> Void = { _ in }
    @StateObject private var sharing = MediaSharePreparation()
    @State private var album: AlbumSelection?
    @State private var deletion: DeletionRequest?
    @State private var deleting = false
    @State private var error: String?

    private var canRemoveFromAlbum: Bool {
        sourceAlbum?.assetCollectionType == .album && sourceAlbum?.canPerform(.removeContent) == true
    }
    private var busy: Bool { deleting || sharing.isPreparing || album != nil || deletion != nil || sharing.payload != nil }
    var body: some View {
        let _ = appLanguageLocale
        HStack(spacing: 14) {
            Button { sharing.prepare(assets) } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }.accessibilityLabel(L10n.text("Share")).disabled(assets.isEmpty || busy)
            Button { album = AlbumSelection(assets: assets) } label: {
                Image(systemName: "rectangle.stack").frame(width: 44, height: 44)
            }.accessibilityLabel(L10n.text("Albums")).disabled(assets.isEmpty || busy)
            Button(role: .destructive) { deletion = DeletionRequest(assets: assets) } label: {
                Image(systemName: "trash").foregroundStyle(.red).frame(width: 44, height: 44)
            }.accessibilityLabel(canRemoveFromAlbum ? L10n.text("Remove from album or delete from Apple Photos") : L10n.text("Delete from Apple Photos")).disabled(assets.isEmpty || busy)
        }
        .font(.title3).buttonStyle(.plain).padding(6).modifier(FloatingTabGlass())
        .overlay {
            if deleting || sharing.isPreparing { ProgressView().padding(8).background(.regularMaterial, in: Circle()) }
        }
        .sheet(item: $album, onDismiss: albumsChanged) { AlbumPicker(library: library, assets: $0.assets, manageMemberships: manageMemberships) }
        .sheet(item: $sharing.payload, onDismiss: { sharing.cleanUp() }) { payload in
            SystemMediaShare(urls: payload.urls, assetIDs: payload.assetIDs) { sharing.payload = nil }
        }
        .confirmationDialog(canRemoveFromAlbum ? L10n.text("Remove or Delete?") : L10n.text("Delete from Apple Photos?"), isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), titleVisibility: .visible) {
            if let request = deletion {
                if canRemoveFromAlbum, let sourceAlbum {
                    Button(L10n.text("Remove from Album")) { removeFromSource(request.assets, album: sourceAlbum) }
                }
                Button(L10n.text("Delete from Apple Photos"), role: .destructive) { remove(request.assets) }
            }
            Button(L10n.text("Cancel"), role: .cancel) { deletion = nil }
        } message: {
            if canRemoveFromAlbum {
                Text(L10n.text("Remove keeps these items in your photo library and other albums. Delete moves them to Recently Deleted in Apple Photos. Favorites must be unfavorited before deleting."))
            } else {
                Text(L10n.text("These items will move to Recently Deleted in Apple Photos and be removed from their albums. Favorites must be unfavorited first."))
            }
        }
        .alert(L10n.text("Couldn’t Complete Action"), isPresented: Binding(get: { error != nil || sharing.error != nil }, set: { if !$0 { error = nil; sharing.error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { error = nil; sharing.error = nil }
        } message: { Text(error ?? sharing.error ?? "") }
        .onChange(of: busy) { _, value in busyChanged(value) }
    }

    private func removeFromSource(_ items: [PHAsset], album: PHAssetCollection) {
        deletion = nil
        deleting = true
        busyChanged(true)
        Task { @MainActor in
            do {
                _ = try await library.remove(items, from: album)
                deleting = false
                busyChanged(false)
                removedFromAlbum(Set(items.map(\.localIdentifier)))
            } catch {
                deleting = false
                busyChanged(false)
                self.error = error.localizedDescription
            }
        }
    }

    private func remove(_ items: [PHAsset]) {
        deletion = nil
        deleting = true
        busyChanged(true)
        Task { @MainActor in
            do {
                let ids = try await library.deleteFromLibrary(items)
                deleting = false
                busyChanged(false)
                deleted(ids)
            } catch {
                deleting = false
                busyChanged(false)
                self.error = error.localizedDescription
            }
        }
    }
}

private struct MediaSelectionBadge: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    let selecting: Bool
    let checked: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = appLanguageLocale
        content
            .overlay { if checked { RoundedRectangle(cornerRadius: 10).strokeBorder(.mint, lineWidth: 3) } }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(checked ? Color.mint : Color.white)
                        .padding(6).background(.black.opacity(0.5), in: Circle()).padding(5)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityValue(selecting ? (checked ? L10n.text("Selected") : L10n.text("Not selected")) : "")
    }
}

/// One range-paint gesture for all gallery grids. A sideways start selects;
/// ordinary vertical movement continues scrolling until a range is anchored.
private struct GridDragSelection: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    let ids: [String]
    let enabled: Bool
    @Binding var checked: Set<String>
    @State private var frames: [String: CGRect] = [:]
    @State private var positions: [String: Int] = [:]
    @State private var anchor: Int?
    @State private var previous: Int?
    @State private var baseline: Set<String> = []
    @State private var adding = true
    @State private var location: CGPoint?
    @GestureState private var touching = false

    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = appLanguageLocale
        content
            .background(SelectionAutoScroller(location: location, active: anchor != nil && touching))
            .onPreferenceChange(CollectionFrames.self) { values in
                frames = values
                if let location { paint(at: location) }
            }
            .scrollDisabled(anchor != nil)
            .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .updating($touching) { _, active, _ in active = true }
                .onChanged { value in
                    guard enabled else { return }
                    if anchor == nil {
                        guard abs(value.translation.width) > abs(value.translation.height),
                              let id = frames.first(where: { $0.value.contains(value.startLocation) })?.key,
                              let start = positions[id] else { return }
                        anchor = start; baseline = checked; adding = !checked.contains(id)
                    }
                    location = value.location
                    paint(at: value.location)
                }
                .onEnded { _ in reset() })
            .onAppear { indexItems() }
            .onChange(of: ids) { old, new in
                // Keep a drag alive when edge scrolling loads another page.
                if new.count < old.count || Array(new.prefix(old.count)) != old { reset() }
                indexItems()
            }
            .onChange(of: enabled) { _, value in if !value { reset() } }
            .onChange(of: touching) { _, value in if !value { reset() } }
            .onDisappear { reset() }
    }

    private func indexItems() {
        positions = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
    private func paint(at point: CGPoint) {
        guard enabled, let anchor else { return }
        let id = frames.first(where: { $0.value.contains(point) })?.key
            ?? frames.min(by: { distance(to: $0.value, from: point) < distance(to: $1.value, from: point) })?.key
        guard let id, let end = positions[id], end != previous else { return }
        checked = GridSelectionPolicy.paint(current: checked, baseline: baseline, ids: ids,
            anchor: anchor, previous: previous, end: end, adding: adding)
        previous = end
    }
    private func distance(to frame: CGRect, from point: CGPoint) -> CGFloat {
        let dx = max(max(frame.minX - point.x, 0), point.x - frame.maxX)
        let dy = max(max(frame.minY - point.y, 0), point.y - frame.maxY)
        return dx * dx + dy * dy
    }
    private func reset() { anchor = nil; previous = nil; location = nil; baseline = [] }
}

private struct GridCellFrame: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    let id: String
    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = appLanguageLocale
        content.background(GeometryReader { geometry in
            Color.clear.preference(key: CollectionFrames.self, value: [id: geometry.frame(in: .global)])
        })
    }
}

private struct SimilarShotStatus: Equatable {
    var running = false
    var finished = false
    var unavailable = false
}

/// Present in the same window as the grid, using the Kept viewer overlay.
/// The session owns a stable paging order and the grid's live frame table.
private final class SimilarShotViewer: ObservableObject {
    struct Session {
        let selection: MediaSelection
        let index: AlbumViewerIndex
        let slots: PhotoSlotFrames

        var album: AlbumViewerContext {
            // The grid and scan already receive deletions via library.deletionRevision.
            AlbumViewerContext(index: index, hasMore: false, sourceAlbum: nil,
                sourceRemoved: { _ in }, loadMore: { AlbumViewerPage(assets: [], hasMore: false) })
        }
    }

    @Published private(set) var session: Session?
    @Published var pageID: String?

    func open(_ asset: PHAsset, index: AlbumViewerIndex, slots: PhotoSlotFrames) {
        guard session == nil, index.positions[asset.localIdentifier] != nil else { return }
        LaunchDiagnostics.mark("Similar Shots tapped")
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            session = Session(selection: MediaSelection(asset: asset), index: index, slots: slots)
        }
    }

    func close() {
        if session != nil { LaunchDiagnostics.mark("Similar Shots viewer closed") }
        session = nil
        pageID = nil
    }
}

private struct SimilarShotsPage: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    @Environment(\.scenePhase) private var scenePhase
    let scan: SimilarShotsModel
    @EnvironmentObject private var viewer: SimilarShotViewer
    @State private var status = SimilarShotStatus()
    private var selected: MediaSelection? { viewer.session?.selection }
    private var viewedPhotoID: String? { viewer.pageID }
    @State private var displayedGroups: [SimilarShotGroup] = []
    @State private var displayedRevision: Int?
    @State private var viewerIndex = AlbumViewerIndex([])
    @StateObject private var viewerSlots = PhotoSlotFrames()
    @State private var selecting = false
    @State private var checked: Set<String> = []
    @State private var busy = false
    private var chosen: [PHAsset] { viewerIndex.assets.filter { checked.contains($0.localIdentifier) } }

    var body: some View {
        let _ = appLanguageLocale
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                CollectionReturnAllButton(library: library, scope: .utility(.similarShots), busyChanged: { busy = $0 })
                    .disabled(busy || selecting)
                Text(L10n.text("Similar photos on this device. Nothing is deleted automatically."))
                    .font(.subheadline).foregroundStyle(.secondary)
                if status.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Updating quietly…")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !status.finished, let message = PhotoPreparationRuntime.pauseMessage {
                    Label(message, systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
                }
                if status.finished && status.unavailable {
                    Text(L10n.text("Some photos aren’t available to check yet. Available photos are still included."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if displayedGroups.isEmpty {
                    ContentUnavailableView {
                        Label(status.finished ? L10n.text("No similar shots yet") : L10n.text("Finding your first matches"), systemImage: "square.on.square")
                    } description: {
                        Text(status.finished ? L10n.text("New matches will appear here automatically.") : L10n.text("You can keep using the app. Matches will be saved here as they’re found."))
                    }
                }
                ForEach(displayedGroups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("\(group.assets.count) similar shots")).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 8)], spacing: 8) {
                            ForEach(group.assets, id: \.localIdentifier) { asset in
                                Button {
                                    if selecting {
                                        if !checked.insert(asset.localIdentifier).inserted { checked.remove(asset.localIdentifier) }
                                    } else {
                                        Task { await PhotoAnalysisGate.shared.yieldToInteraction() }
                                        viewer.open(asset, index: viewerIndex, slots: viewerSlots)
                                    }
                                } label: {
                                    SimilarShotThumbnailView(asset: asset, favorite: library.isFavorite(asset), livePlaybackEnabled: !selecting && !busy && selected == nil, isPreviewing: selected != nil && (viewedPhotoID ?? selected?.id) == asset.localIdentifier)
                                        .modifier(MediaSelectionBadge(selecting: selecting, checked: checked.contains(asset.localIdentifier)))
                                }
                                .modifier(GridCellFrame(id: asset.localIdentifier)).id(asset.localIdentifier)
                                .buttonStyle(.plain).disabled(busy)
                                .accessibilityLabel(L10n.text("Similar shot"))
                                .accessibilityValue((selecting ? (checked.contains(asset.localIdentifier) ? L10n.text("Selected") : L10n.text("Not selected")) : "") + (library.isFavorite(asset) ? L10n.text(", Favorite") : ""))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .modifier(AlbumViewerGrid(slots: viewerSlots, viewedID: viewedPhotoID))
        .modifier(AnalysisInteractionYield())
        .modifier(GridDragSelection(ids: viewerIndex.ids, enabled: selecting && !busy, checked: $checked))
        .safeAreaInset(edge: .bottom) {
            if selecting && !chosen.isEmpty {
                VStack(spacing: 6) {
                    Text(L10n.text("\(chosen.count) selected")).font(.caption).foregroundStyle(.secondary)
                    LibraryMediaActionBar(library: library, assets: chosen, busyChanged: { busy = $0 }, deleted: removeDeleted)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(Color(red: 0.035, green: 0.055, blue: 0.09))
            } else if selecting { Color.clear.frame(height: 86) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? L10n.text("Cancel") : L10n.text("Select")) { selecting.toggle(); checked.removeAll() }
                    .disabled(busy || (!selecting && displayedGroups.isEmpty))
            }
        }
        .navigationBarBackButtonHidden(busy)
        .onChange(of: library.deletionRevision) { old, _ in removeDeleted(library.deletedIDs(since: old)) }
        .modifier(AnalysisFocus(source: .similarShots))
        .navigationTitle(L10n.text("Similar Shots")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .task(id: "\(scenePhase)-\(library.libraryChangeRevision)") {
            guard scenePhase == .active, library.hasAccess else { return }
            await scan.restore(); syncGroups()
        }
        // Per-asset scan progress must not invalidate or move the grid behind a zoom.
        .onReceive(scan.$groupRevision) { revision in syncGroups(revision: revision) }
        .onReceive(statusUpdates) { update in
            if selected == nil && status != update { status = update }
        }
        .onChange(of: selecting) { _, value in if !value { syncGroups() } }
        .onChange(of: busy) { _, value in if !value { syncGroups() } }
        .onChange(of: selected?.id) { _, value in
            guard value == nil else { return }
            status = SimilarShotStatus(running: scan.running, finished: scan.finished, unavailable: scan.progress.unavailable > 0)
            syncGroups()
        }
    }
    private var statusUpdates: AnyPublisher<SimilarShotStatus, Never> {
        scan.$running.combineLatest(scan.$finished, scan.$progress)
            .map { SimilarShotStatus(running: $0.0, finished: $0.1, unavailable: $0.2.unavailable > 0) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    private func syncGroups(revision: Int? = nil) {
        // Published emits the new revision before storing it. The groups have
        // already been committed by the time their didSet publishes this.
        let revisionToDisplay = revision ?? scan.groupRevision
        guard !selecting, !busy, selected == nil, displayedRevision != revisionToDisplay else { return }
        // Prepare the paging order once per scan update, outside the tap path.
        displayedGroups = scan.groups
        viewerIndex = AlbumViewerIndex(displayedGroups.flatMap(\.assets))
        displayedRevision = revisionToDisplay
    }
    private func removeDeleted(_ ids: Set<String>) {
        scan.remove(ids)
        displayedGroups = displayedGroups.compactMap { group in
            let remaining = group.assets.filter { !ids.contains($0.localIdentifier) }
            return remaining.count > 1 ? SimilarShotGroup(id: group.id, assets: remaining) : nil
        }
        viewerIndex = AlbumViewerIndex(displayedGroups.flatMap(\.assets))
        displayedRevision = nil
        checked.formIntersection(Set(viewerIndex.ids))
    }

}

/// The viewer moves the image. Keep the same gray letterbox behind it so
/// the empty edges never switch colors when the grid takes the image back.
private struct ThumbnailBacking: ViewModifier {
    let isPreviewing: Bool
    var tintOpacity: Double = 0.05

    func body(content: Content) -> some View {
        content
            .opacity(isPreviewing ? 0 : 1)
            .background(.white.opacity(tintOpacity))
    }
}

private struct SimilarShotThumbnailView: View {
    @Environment(\.locale) private var appLanguageLocale
    let asset: PHAsset
    let favorite: Bool
    var livePlaybackEnabled = true
    var isPreviewing = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = appLanguageLocale
        GeometryReader { geometry in
            AssetThumbnail(asset: asset, target: CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale), livePlaybackEnabled: livePlaybackEnabled && !isPreviewing)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .overlay(alignment: .bottomLeading) {
                    if favorite {
                        Image(systemName: "heart.fill").foregroundStyle(.pink)
                            .padding(8).background(.black.opacity(0.5), in: Circle()).padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if asset.mediaType == .video {
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                            .padding(8).background(.black.opacity(0.5), in: Circle()).padding(6)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .modifier(ThumbnailBacking(isPreviewing: isPreviewing))
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// Album browsing is independent of the cleaner's Kept/Removed decisions.
private struct BrowsableAlbum: Identifiable {
    let collection: PHAssetCollection
    var id: String { collection.localIdentifier }
    var title: String { collection.localizedTitle ?? L10n.text("Untitled Album") }
}

@MainActor
private final class AlbumManagementController: ObservableObject {
    enum Option { case add(BrowsableAlbum), rename(BrowsableAlbum), delete(BrowsableAlbum) }
    @Published var optionsTarget: BrowsableAlbum?
    private var pendingOption: Option?
    @Published var addTarget: BrowsableAlbum?
    @Published var notice: String?
    @Published var renameTarget: BrowsableAlbum?
    @Published var deleteTarget: BrowsableAlbum?
    @Published var deleting = false
    @Published var error: String?

    func showOptions(_ album: BrowsableAlbum) {
        guard album.collection.assetCollectionType == .album else { return }
        pendingOption = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        optionsTarget = album
    }
    func choose(_ option: Option) { pendingOption = option; optionsTarget = nil }
    func presentQueuedOption() {
        guard let option = pendingOption else { return }
        pendingOption = nil
        switch option {
        case let .add(album): addTarget = album
        case let .rename(album): renameTarget = album
        case let .delete(album): deleteTarget = album
        }
    }

    func delete(_ album: BrowsableAlbum, includingPhotos: Bool, library: PhotoLibrary) {
        deleteTarget = nil
        deleting = true
        Task { @MainActor in
            defer { deleting = false }
            do { try await library.deleteAlbum(album.collection, includingPhotos: includingPhotos) }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct AlbumContextActions: View {
    @Environment(\.locale) private var appLanguageLocale
    let album: BrowsableAlbum
    @ObservedObject var manager: AlbumManagementController
    private var editable: Bool { album.collection.assetCollectionType == .album }
    var body: some View {
        let _ = appLanguageLocale
        Button(L10n.text("Add Photos"), systemImage: "photo.badge.plus") { manager.choose(.add(album)) }
            .disabled(!editable || !album.collection.canPerform(.addContent))
        Button(L10n.text("Rename Album"), systemImage: "pencil") { manager.choose(.rename(album)) }
            .disabled(!editable || !album.collection.canPerform(.rename))
        Button(L10n.text("Delete Album"), systemImage: "trash", role: .destructive) { manager.choose(.delete(album)) }
            .disabled(!editable || !album.collection.canPerform(.delete))
    }
}

private struct AlbumOptionsSheet: View {
    @Environment(\.locale) private var appLanguageLocale
    let album: BrowsableAlbum
    @ObservedObject var manager: AlbumManagementController
    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            List {
                Section {
                    AlbumContextActions(album: album, manager: manager)
                } footer: {
                    if album.collection.assetCollectionType != .album {
                        Text(L10n.text("This collection is managed by Apple Photos."))
                    }
                }
            }
            .navigationTitle(album.title).navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { manager.optionsTarget = nil } } }
        }
        .presentationDetents([.height(300), .medium])
        .presentationDragIndicator(.visible)
    }
}

private struct AlbumManagementDialogs: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var manager: AlbumManagementController
    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = appLanguageLocale
        content
            .allowsHitTesting(!manager.deleting)
            .overlay {
                if manager.deleting { ProgressView(L10n.text("Deleting album…")).padding().background(.regularMaterial, in: Capsule()) }
            }
            .sheet(item: $manager.optionsTarget, onDismiss: { manager.presentQueuedOption() }) {
                AlbumOptionsSheet(album: $0, manager: manager)
            }
            .sheet(item: $manager.addTarget) { target in
                AlbumAddPhotosSheet(library: library, album: target) { added, skipped in
                    manager.notice = added == 0 ? L10n.text("Already in this album") : L10n.text("\(added) added") + (skipped > 0 ? L10n.text(" · \(skipped) already there") : "")
                }
            }
            .overlay(alignment: .bottom) {
                if let notice = manager.notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold)).padding(12)
                        .background(.regularMaterial, in: Capsule()).padding()
                        .allowsHitTesting(false)
                }
            }
            .task(id: manager.notice) {
                guard manager.notice != nil else { return }
                do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
                manager.notice = nil
            }
            .sheet(item: $manager.renameTarget) { AlbumRenameSheet(library: library, album: $0) }
            .confirmationDialog(L10n.text("Delete Album?"), isPresented: Binding(get: { manager.deleteTarget != nil }, set: { if !$0 { manager.deleteTarget = nil } }), titleVisibility: .visible) {
                if let album = manager.deleteTarget {
                    Button(L10n.text("Delete Album Only"), role: .destructive) { manager.delete(album, includingPhotos: false, library: library) }
                    Button(L10n.text("Delete Album & Photos"), role: .destructive) { manager.delete(album, includingPhotos: true, library: library) }
                }
                Button(L10n.text("Cancel"), role: .cancel) { manager.deleteTarget = nil }
            } message: {
                Text(L10n.text("Delete only “\(manager.deleteTarget?.title ?? L10n.text("Album"))” to keep its photos and videos. Delete Album & Photos also deletes its items from Apple Photos and every other album. Favorites are protected."))
            }
            .alert(L10n.text("Couldn’t Delete Album"), isPresented: Binding(get: { manager.error != nil }, set: { if !$0 { manager.error = nil } })) {
                Button(L10n.text("OK"), role: .cancel) { manager.error = nil }
            } message: { Text(manager.error ?? "") }
    }
}

/// A Photos-backed picker can enforce the cleaner's staged-removal exclusion;
/// PHPicker cannot filter out an arbitrary set of the app's local asset IDs.
private struct AlbumAddPhotosSheet: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let album: BrowsableAlbum
    let saved: (Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var pager = AlbumContentsPager()
    @State private var assets: [PHAsset] = []
    @State private var checked: Set<String> = []
    @State private var excluded: Set<String> = []
    @State private var ready = false
    @State private var loading = false
    @State private var hasMore = true
    @State private var saving = false
    @State private var closed = false
    @State private var error: String?
    private var chosen: [PHAsset] { assets.filter { checked.contains($0.localIdentifier) } }

    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.text("Select photos and videos for “\(album.title)”."))
                        .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16)
                    Text(L10n.text("Items in Recently Removed are hidden."))
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                    if library.authorization == .limited {
                        Text(L10n.text("Limited Photos access: only the items you allow are shown."))
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 4)], spacing: 4) {
                        ForEach(assets, id: \.localIdentifier) { asset in cell(asset) }
                    }
                    if !ready || hasMore {
                        ProgressView(L10n.text("Loading photos…")).frame(maxWidth: .infinity).padding()
                            .task { if ready { await loadMore() } }
                    } else if assets.isEmpty {
                        ContentUnavailableView(L10n.text("No Photos Available"), systemImage: "photo.on.rectangle",
                            description: Text(L10n.text("No accessible photos or videos are available outside Recently Removed.")))
                    }
                }
                .padding(.vertical, 12)
            }
            .modifier(GridDragSelection(ids: assets.map(\.localIdentifier), enabled: ready && !saving, checked: $checked))
            .navigationTitle(L10n.text("Add Photos")).navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Add")) { add() }.disabled(checked.isEmpty || saving || !ready)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text(L10n.text("\(checked.count) selected")).font(.subheadline).monospacedDigit()
                    .frame(maxWidth: .infinity).padding(14).background(.regularMaterial)
            }
            .overlay { if saving { ProgressView(L10n.text("Adding to album…")).padding().background(.regularMaterial, in: Capsule()) } }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(saving)
        .task {
            while !library.hasLoadedSnapshot {
                guard library.hasAccess else {
                    ready = true; hasMore = false
                    error = L10n.text("Allow Photos access before adding items to an album.")
                    return
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            let decisions = library.decisions
            let ids = await Task.detached(priority: .userInitiated) {
                Set(decisions.compactMap { $0.value == LibrarySection.removed.rawValue ? $0.key : nil })
            }.value
            guard !Task.isCancelled, !closed else { return }
            excluded = ids
            ready = true
            await loadMore()
        }
        .onChange(of: library.reviewRevision) { _, _ in
            let staged = Set(assets.filter { library.decisions[$0.localIdentifier] == LibrarySection.removed.rawValue }.map(\.localIdentifier))
            hide(staged)
        }
        .onChange(of: library.deletionRevision) { old, _ in hide(library.deletedIDs(since: old)) }
        .onDisappear { closed = true }
        .alert(L10n.text("Couldn’t Add Photos"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func cell(_ asset: PHAsset) -> some View {
        Button {
            if !checked.insert(asset.localIdentifier).inserted { checked.remove(asset.localIdentifier) }
        } label: {
            GeometryReader { geometry in
                AssetThumbnail(asset: asset, target: CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale), livePlaybackEnabled: false)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .background(.white.opacity(0.05))
                    .overlay(alignment: .bottomLeading) {
                        if asset.mediaType == .video {
                            Image(systemName: "play.fill").font(.caption).padding(8).shadow(radius: 3)
                        }
                    }
            }
            .aspectRatio(1, contentMode: .fit)
            .modifier(MediaSelectionBadge(selecting: true, checked: checked.contains(asset.localIdentifier)))
        }
        .modifier(GridCellFrame(id: asset.localIdentifier))
        .buttonStyle(.plain).disabled(saving)
        .accessibilityLabel(asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo"))
        .accessibilityValue(checked.contains(asset.localIdentifier) ? L10n.text("Selected") : L10n.text("Not selected"))
        .onAppear { if asset.localIdentifier == assets.last?.localIdentifier { Task { await loadMore() } } }
    }

    private func hide(_ ids: Set<String>) {
        excluded.formUnion(ids)
        assets.removeAll { ids.contains($0.localIdentifier) }
        checked.subtract(ids)
    }

    @MainActor private func loadMore() async {
        guard ready, !loading, hasMore, !closed, !saving else { return }
        loading = true
        defer { loading = false }
        while hasMore && !closed && !Task.isCancelled {
            let page = await pager.next(excluding: excluded)
            guard !closed else { return }
            let known = Set(assets.map(\.localIdentifier))
            let available = page.assets.filter {
                !known.contains($0.localIdentifier) && !excluded.contains($0.localIdentifier) &&
                library.decisions[$0.localIdentifier] != LibrarySection.removed.rawValue
            }
            // Keep a consumed page even if the footer scrolled offscreen and its
            // task was cancelled; otherwise the actor cursor could skip items.
            assets.append(contentsOf: available)
            hasMore = page.hasMore
            if !available.isEmpty { break }
            await Task.yield()
        }
    }

    private func add() {
        guard !saving, !chosen.isEmpty else { return }
        let items = chosen
        guard items.allSatisfy({ library.decisions[$0.localIdentifier] != LibrarySection.removed.rawValue }) else {
            error = L10n.text("Items in Recently Removed can’t be added here. Update your selection and try again.")
            return
        }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let count = try await library.add(items, to: album.collection)
                saved(count, items.count - count)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AlbumRenameSheet: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let album: BrowsableAlbum
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool
    init(library: PhotoLibrary, album: BrowsableAlbum) {
        self.library = library; self.album = album
        _name = State(initialValue: album.title)
    }
    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            Form {
                Section(L10n.text("Album Name")) {
                    TextField(L10n.text("Name"), text: $name).textInputAutocapitalization(.words).autocorrectionDisabled()
                        .focused($nameFocused).disabled(saving)
                }
            }
            .navigationTitle(L10n.text("Rename Album")).navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save")) { save() }.disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .overlay { if saving { ProgressView() } }
        }
        .task { nameFocused = true }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.medium, .large])
        .alert(L10n.text("Couldn’t Rename Album"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }
    private func save() {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do { try await library.renameAlbum(album.collection, to: name); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct AlbumGroups {
    var user: [BrowsableAlbum] = []
    var system: [BrowsableAlbum] = []

    static func fetch() -> AlbumGroups {
        func albums(_ type: PHAssetCollectionType) -> [BrowsableAlbum] {
            let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            var albums: [BrowsableAlbum] = []
            result.enumerateObjects { album, _, _ in
                // Do not present a public browser route to the protected Hidden album.
                guard album.assetCollectionSubtype != .smartAlbumAllHidden else { return }
                albums.append(BrowsableAlbum(collection: album))
            }
            return albums.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return AlbumGroups(user: albums(.album), system: albums(.smartAlbum))
    }
}

/// PHFetchResult can lazily materialize records. Keep both query and page reads
/// on this actor, never on the UI thread or during Swipe startup.
private actor AlbumContentsPager {
    private var result: PHFetchResult<PHAsset>?
    private var cursor = 0

    func next(in album: PHAssetCollection? = nil, month: PhotoMonth? = nil, excluding excludedIDs: Set<String> = []) -> (assets: [PHAsset], hasMore: Bool) {
        if result == nil {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            if let month { options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [options.predicate!, month.predicate]) }
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.wantsIncrementalChangeDetails = false
            if let album { result = PHAsset.fetchAssets(in: album, options: options) }
            else { result = PHAsset.fetchAssets(with: options) }
        }
        guard let result else { return ([], false) }
        let end = min(cursor + 64, result.count)
        var assets: [PHAsset] = []
        for index in cursor..<end {
            let asset = result.object(at: index)
            if !excludedIDs.contains(asset.localIdentifier) { assets.append(asset) }
        }
        cursor = end
        return (assets, cursor < result.count)
    }
    func reload(in album: PHAssetCollection?, month: PhotoMonth?, depth: Int,
                excluding removed: Set<String>) async -> AlbumViewerPage {
        var current: PHAssetCollection?
        if let album {
            current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album.localIdentifier], options: nil).firstObject
            guard let current, current.assetCollectionSubtype != .smartAlbumAllHidden else {
                return AlbumViewerPage(assets: [], hasMore: false)
            }
        }
        var refreshed: [PHAsset] = []
        repeat {
            let page = next(in: current, month: month, excluding: removed)
            refreshed.append(contentsOf: page.assets)
            if !page.hasMore || refreshed.count >= depth {
                return AlbumViewerPage(assets: refreshed, hasMore: page.hasMore)
            }
            await Task.yield()
        } while true
    }

    func currentMembers(_ assets: [PHAsset], in album: PHAssetCollection) -> Set<String> {
        let current = PHAsset.fetchAssets(in: album, options: nil)
        return Set(assets.filter { current.index(of: $0) != NSNotFound }.map(\.localIdentifier))
    }

}

/// Matching native glass menus on the two main page headers.
private struct AppOptionsMenu: View {
    @Environment(\.locale) private var appLanguageLocale
    let openSettings: () -> Void
    var undo: (() -> Void)?
    var canUndo = false
    var body: some View {
        let _ = appLanguageLocale
        Menu {
            Button(L10n.text("Settings"), systemImage: "gearshape") { openSettings() }
            if let undo {
                Divider()
                Button(L10n.text("Undo Last Action"), systemImage: "arrow.uturn.backward", action: undo).disabled(!canUndo)
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 44)
                .modifier(FloatingTabGlass(interactive: true))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("More options"))
    }
}

private struct MonthCollection: Identifiable {
    let month: PhotoMonth
    let cover: PHAsset
    var id: String { month.id }
}

/// One indexed, limit-one query per occupied month; never walks every asset or
/// requests images while building the month index.
private actor MonthCollectionsWorker {
    func load(update: @escaping @Sendable ([MonthCollection]) -> Void) async throws -> [MonthCollection] {
        var entries: [MonthCollection] = []
        var before: Date?
        let timeZone = TimeZone.current
        while true {
            try Task.checkCancellation()
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else { throw CancellationError() }
            let options = PHFetchOptions()
            var predicates = [NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue),
                NSPredicate(format: "creationDate != nil")]
            if let before { predicates.append(NSPredicate(format: "creationDate < %@", before as NSDate)) }
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = 1; options.wantsIncrementalChangeDetails = false; options.includeHiddenAssets = false
            guard let asset = PHAsset.fetchAssets(with: options).firstObject, let date = asset.creationDate,
                  let month = PhotoMonth(containing: date, timeZone: timeZone) else { break }
            let start = month.interval(timeZone: timeZone).start
            if let before, start >= before { break }
            entries.append(MonthCollection(month: month, cover: asset))
            before = start
            if entries.count == 1 || entries.count % 12 == 0 { update(entries) }
            await Task.yield()
        }
        return entries
    }
}

@MainActor
private final class MonthCollectionsModel: ObservableObject {
    @Published private(set) var entries: [MonthCollection] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    private var key: String?
    private var loadingKey: String?
    private var generation = UUID()
    private var task: Task<[MonthCollection], Error>?
    func load(key: String, force: Bool = false) async {
        if self.key == key && loaded && !force { return }
        if loadingKey == key, let task, !force { _ = try? await task.value; return }
        task?.cancel()
        let token = UUID(); generation = token
        loading = true; loadingKey = key
        let worker = MonthCollectionsWorker()
        let publishPartial = entries.isEmpty
        let job = Task(priority: .utility) { [weak self] in
            try await worker.load { entries in
                guard publishPartial else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.loading, self.loadingKey == key, self.entries.count <= entries.count else { return }
                    self.entries = entries
                }
            }
        }
        task = job
        do {
            let found = try await job.value
            guard generation == token else { return }
            entries = found; loaded = true; self.key = key
        } catch { }
        guard generation == token else { return }
        loading = false; loadingKey = nil; task = nil
    }
    func pause() {
        task?.cancel(); task = nil; generation = UUID()
        loadingKey = nil; loading = false
    }
    func clear() {
        task?.cancel(); task = nil; generation = UUID()
        key = nil; loadingKey = nil; entries = []; loaded = false; loading = false
    }
}

private struct MonthCollectionLink: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let entry: MonthCollection
    var card = false
    var choose: ((PhotoMonth) -> Void)? = nil
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 156
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 184

    var body: some View {
        let _ = appLanguageLocale
        Group {
            if let choose {
                Button { choose(entry.month) } label: { label }
                    .accessibilityAddTraits(library.swipeMonth == entry.month ? .isSelected : [])
            } else {
                NavigationLink { AlbumContentsPage(library: library, album: nil, month: entry.month) } label: { label }
            }
        }
        .buttonStyle(.plain).disabled(!library.hasAccess)
        .accessibilityLabel(entry.month.title)
    }
    @ViewBuilder private var label: some View {
        if card {
            AlbumCoverImage(asset: entry.cover)
                .frame(width: cardWidth, height: cardHeight)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(entry.month.title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white).multilineTextAlignment(.leading).lineLimit(3).padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22))
        } else {
            HStack(spacing: 14) {
                AlbumCoverImage(asset: entry.cover).frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
                Text(entry.month.title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if choose != nil && library.swipeMonth == entry.month {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                }
            }.padding(.vertical, 4).contentShape(Rectangle())
        }
    }
}

private struct MonthCollectionsSection: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var library: PhotoLibrary
    @ObservedObject private var index: MonthCollectionsModel
    let isActive: Bool
    init(library: PhotoLibrary, isActive: Bool) {
        self.library = library; self.isActive = isActive; _index = ObservedObject(wrappedValue: library.months)
    }
    var body: some View {
        let _ = appLanguageLocale
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink { MonthCollectionsList(library: library) } label: {
                HStack(spacing: 8) {
                    Text(L10n.text("Months")).font(.title2.bold())
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary)
                }.foregroundStyle(.primary).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 24)
                .accessibilityHint(L10n.text("Show all months in a vertical list"))
            if index.entries.isEmpty {
                if index.loading || !index.loaded { ProgressView().padding(.horizontal, 24) }
                else { Text(L10n.text("No dated photos yet")).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 24) }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(index.entries) { entry in MonthCollectionLink(library: library, entry: entry, card: true) }
                    }.scrollTargetLayout()
                }
                .contentMargins(.horizontal, 24, for: .scrollContent).scrollTargetBehavior(.viewAligned)
            }
        }
        .task(id: "\(isActive)-\(scenePhase)-\(library.libraryChangeRevision)-\(library.authorization.rawValue)") {
            guard isActive, scenePhase == .active, library.hasAccess else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await index.load(key: "\(library.libraryChangeRevision)-\(library.authorization.rawValue)-\(TimeZone.current.identifier)")
        }
    }
}

private struct MonthCollectionsList: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var library: PhotoLibrary
    @ObservedObject private var index: MonthCollectionsModel
    var choose: ((PhotoMonth) -> Void)?
    @State private var search = ""
    init(library: PhotoLibrary, choose: ((PhotoMonth) -> Void)? = nil) {
        self.library = library; self.choose = choose; _index = ObservedObject(wrappedValue: library.months)
    }
    private var filtered: [MonthCollection] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? index.entries : index.entries.filter { $0.month.title.localizedStandardContains(query) }
    }
    private var years: [Int] { Array(Set(filtered.map { $0.month.year })).sorted(by: >) }
    private var cacheKey: String { "\(library.libraryChangeRevision)-\(library.authorization.rawValue)-\(TimeZone.current.identifier)" }
    var body: some View {
        let _ = appLanguageLocale
        List {
            ForEach(years, id: \.self) { year in
                Section(String(year)) {
                    ForEach(filtered.filter { $0.month.year == year }) { entry in
                        MonthCollectionLink(library: library, entry: entry, choose: choose)
                    }
                }
            }
        }
        .overlay {
            if !library.hasAccess {
                ContentUnavailableView(L10n.text("Photo Access"), systemImage: "photo.badge.exclamationmark",
                    description: Text(L10n.text("Allow access to see your albums. Limited access shows only the items you allow.")))
            } else if index.loading && filtered.isEmpty { ProgressView() }
            else if filtered.isEmpty {
                ContentUnavailableView(L10n.text("No dated photos yet"), systemImage: "calendar")
            }
        }
        .navigationTitle(L10n.text("Months")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $search, prompt: L10n.text("Months"))
        .scrollContentBackground(.hidden)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .task(id: "\(scenePhase)-\(cacheKey)") {
            guard scenePhase == .active, library.hasAccess else { return }
            await index.load(key: cacheKey)
        }
        .refreshable { if library.hasAccess { await index.load(key: cacheKey, force: true) } }
    }
}

private struct CollectionAlbumsPage<ReviewContent: View>: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let isActive: Bool
    let openSettings: () -> Void
    let reviewContent: (LibrarySection) -> ReviewContent
    @State private var groups = AlbumGroups()
    @State private var loading = false
    @State private var loaded = false
    @State private var coverRevision = UUID()
    @State private var loadGeneration = UUID()

    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TabPageTitle(title: L10n.text("Collection"))
                    Spacer()
                    AppOptionsMenu(openSettings: openSettings)
                }
                .padding(.horizontal, 24).padding(.top, 12)
                if !library.hasAccess {
                    ContentUnavailableView {
                        Label(L10n.text("Photo Access"), systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(L10n.text("Allow access to see your albums. Limited access shows only the items you allow."))
                    } actions: {
                        Button(L10n.text("Allow Photo Access")) { Task { await library.requestAccess() } }
                        Button(L10n.text("Open Settings")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                } else if loading && !loaded {
                    ProgressView(L10n.text("Loading albums…")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 28) {
                            AlbumCarouselSection(library: library, title: L10n.text("Albums"), albums: groups.user, coverRevision: coverRevision)
                            AlbumCarouselSection(library: library, title: L10n.text("From Photos"), albums: groups.system.filter { $0.collection.assetCollectionSubtype != .smartAlbumFavorites }, coverRevision: coverRevision, sourceType: .smartAlbum)
                            MonthCollectionsSection(library: library, isActive: isActive)
                            SmartAlbumsSection(library: library)
                            CollectionUtilitiesSection(library: library)
                            librarySection
                            Label(L10n.text("Hidden and Recently Deleted are managed in Apple Photos."), systemImage: "lock")
                                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 24)
                            if library.authorization == .limited {
                                Text(L10n.text("Only photos and albums available through your current Photos permission are shown."))
                                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .modifier(AnalysisInteractionYield())
                    .refreshable { await reload() }
                }
            }
            .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: "\(isActive)-\(library.hasAccess)-\(library.albumRevision)-\(library.libraryChangeRevision)") {
            guard isActive, library.hasAccess else { return }
            await reload()
        }
    }

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Library")).font(.title2.bold())
            VStack(spacing: 0) {
                NavigationLink { AlbumContentsPage(library: library, album: nil) } label: {
                    utilityLabel(L10n.text("All Photos"), symbol: "photo.on.rectangle", color: .mint)
                }
                Divider().padding(.leading, 48)
                if let favorites = groups.system.first(where: { $0.collection.assetCollectionSubtype == .smartAlbumFavorites }) {
                    NavigationLink { AlbumContentsPage(library: library, album: favorites) } label: {
                        utilityLabel(L10n.text("Favorites"), symbol: "heart.fill", color: .pink)
                    }
                } else {
                    utilityLabel(L10n.text("Favorites"), symbol: "heart.fill", color: .secondary).opacity(0.5)
                }
                Divider().padding(.leading, 48)
                NavigationLink { reviewContent(.kept) } label: {
                    utilityLabel(L10n.text("Kept"), symbol: "checkmark.circle", color: .mint)
                }
                Divider().padding(.leading, 48)
                NavigationLink { reviewContent(.removed) } label: {
                    utilityLabel(L10n.text("Recently Removed"), symbol: "trash", color: .red)
                }
            }
            .padding(.horizontal, 14)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
    }

    private func utilityLabel(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 24)
            Text(title).foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16).contentShape(Rectangle())
    }

    @MainActor private func reload() async {
        let generation = UUID()
        loadGeneration = generation
        loading = true
        defer { if loadGeneration == generation { loading = false } }
        let fetched = await Task.detached(priority: .userInitiated) { AlbumGroups.fetch() }.value
        guard !Task.isCancelled, loadGeneration == generation else { return }
        groups = fetched
        coverRevision = UUID()
        loaded = true
    }
}

/// Utility destinations share the same links in the carousel and full list.
private struct SmartAlbumLink: View {
    @ObservedObject var library: PhotoLibrary
    @ObservedObject var index: PhotoUtilitiesModel
    let kind: PhotoUtility
    let card: Bool
    @State private var cover: PHAsset?
    @ScaledMetric private var width: CGFloat = 156

    private var artwork: some View {
        ZStack {
            LinearGradient(colors: [.mint.opacity(0.22), .indigo.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let cover { AlbumCoverImage(asset: cover).id(cover.localIdentifier) }
            else { Image(systemName: kind.symbol).font(card ? .largeTitle : .title3).foregroundStyle(.mint) }
        }
        .accessibilityHidden(true)
    }

    var body: some View {
        let ids = index.ids(for: kind)
        let title = L10n.key(kind.title)
        NavigationLink {
            PhotoUtilityPage(library: library, index: index, kind: kind)
        } label: {
            if card {
                artwork.frame(width: width, height: width * 1.18)
                    .overlay(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom))
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.headline)
                            Text(ids.count.formatted()).font(.caption.monospacedDigit()).opacity(0.85)
                        }.foregroundStyle(.white).padding(14)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22))
            } else {
                HStack(spacing: 14) {
                    artwork.frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 13))
                    Text(title).foregroundStyle(.primary)
                    Spacer()
                    Text(ids.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(ids.count.formatted())
        .task(id: "\(ids.first ?? "")-\(library.libraryChangeRevision)-\(library.authorization.rawValue)") {
            cover = nil
            guard library.hasAccess, !ids.isEmpty else { return }
            let choices = await index.worker.assets(Array(ids.prefix(4)))
            if !Task.isCancelled { cover = choices.first }
        }
    }
}

private struct SmartAlbumsSection: View {
    @ObservedObject var library: PhotoLibrary
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink { SmartAlbumBrowser(library: library) } label: {
                HStack(spacing: 8) {
                    Text(L10n.text("Smart Albums")).font(.title2.bold())
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.mint)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 24)
            Text(L10n.text("Open an album to scan for matches.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(PhotoUtility.smart) { kind in
                        SmartAlbumLink(library: library, index: library.utilities, kind: kind, card: true)
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 24, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

private struct SmartAlbumBrowser: View {
    @ObservedObject var library: PhotoLibrary
    @State private var text = ""
    @State private var query = ""

    var body: some View {
        Group {
            if query.isEmpty {
                List {
                    Section {
                        ForEach(PhotoUtility.smart) { kind in
                            SmartAlbumLink(library: library, index: library.utilities, kind: kind, card: false)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L10n.text("Search by subject or combine words like “cats with headphones”."))
                                .font(.subheadline)
                            Text(L10n.text("Open an album to scan for matches.")).font(.caption)
                        }.textCase(nil).padding(.bottom, 8)
                    }
                }.scrollContentBackground(.hidden)
            } else {
                PhotoUtilityPage(library: library, index: library.utilities, kind: nil, query: query).id(query)
            }
        }
        .navigationTitle(L10n.text("Smart Albums")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L10n.text("Search photos"))
        .task(id: text) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            if !Task.isCancelled { query = trimmed }
        }
    }
}

/// Showing a tile never starts analysis or requests photo previews.
private struct UtilityCollectionLink: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    var kind: PhotoUtility? = nil
    var card = false
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 156

    private var title: String { kind.map { L10n.key($0.title) } ?? L10n.text("Similar Shots") }
    private var symbol: String { kind?.symbol ?? "square.on.square" }
    private var tint: Color { kind == nil ? .orange : .mint }

    var body: some View {
        let _ = appLanguageLocale
        NavigationLink {
            if let kind { PhotoUtilityPage(library: library, index: library.utilities, kind: kind) }
            else { SimilarShotsPage(library: library, scan: library.similarShots) }
        } label: {
            if card {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: symbol).font(.title2.weight(.medium))
                        .foregroundStyle(tint).frame(width: 46, height: 46)
                        .modifier(FloatingTabGlass(interactive: true)).accessibilityHidden(true)
                    Text(title).font(.headline).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16).frame(width: cardWidth, alignment: .leading)
                .frame(minHeight: 150, alignment: .topLeading)
                .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.08)))
                .contentShape(RoundedRectangle(cornerRadius: 22))
            } else {
                HStack(spacing: 14) {
                    Image(systemName: symbol).foregroundStyle(tint).frame(width: 28).accessibilityHidden(true)
                    Text(title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                }
                .padding(.vertical, 10).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct CollectionUtilitiesSection: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary

    var body: some View {
        let _ = appLanguageLocale
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink { UtilityCollectionsList(library: library) } label: {
                HStack(spacing: 8) {
                    Text(L10n.text("Utilities")).font(.title2.bold())
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary).frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 24)
            .accessibilityHint(L10n.text("Show all utilities in a vertical list"))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    UtilityCollectionLink(library: library, card: true)
                    ForEach(PhotoUtility.allCases.filter { !$0.isSmart }) { kind in
                        UtilityCollectionLink(library: library, kind: kind, card: true)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 24, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

private struct UtilityCollectionsList: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary

    var body: some View {
        let _ = appLanguageLocale
        List {
            Section {
                UtilityCollectionLink(library: library)
                ForEach(PhotoUtility.allCases.filter { !$0.isSmart && AdvancedChecks.required(for: $0).isEmpty }) { kind in
                    UtilityCollectionLink(library: library, kind: kind)
                }
            }
            Section {
                ForEach(PhotoUtility.allCases.filter { !AdvancedChecks.required(for: $0).isEmpty }) { kind in
                    UtilityCollectionLink(library: library, kind: kind)
                }
            } header: {
                Label(L10n.text("Advanced Recognition"), systemImage: "bolt.fill").textCase(nil)
            } footer: {
                Text(L10n.text("Open an album to scan for matches."))
            }
        }
        .navigationTitle(L10n.text("Utilities")).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .scrollContentBackground(.hidden)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
    }
}

/// Covers are fetched only for rows/cards that appear, with one metadata record
/// per album and a bounded cache. Never enumerates album contents for a cover.
private actor AlbumCoverStore {
    static let shared = AlbumCoverStore()
    private struct Entry { let asset: PHAsset? }
    private var entries: [String: Entry] = [:]

    func cover(for album: PHAssetCollection, revision: UUID) -> PHAsset? {
        let key = "\(album.localIdentifier)/\(revision)"
        if let entry = entries[key] { return entry.asset }
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.wantsIncrementalChangeDetails = false
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let asset = PHAsset.fetchAssets(in: album, options: options).firstObject
        if entries.count >= 128, let first = entries.keys.first { entries.removeValue(forKey: first) }
        entries[key] = Entry(asset: asset)
        return asset
    }
}

private struct AlbumOptionsGesture: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    let album: BrowsableAlbum
    let enabled: Bool
    @ObservedObject var manager: AlbumManagementController

    @ViewBuilder
    func body(content: Content) -> some View {
        let _ = appLanguageLocale
        if enabled {
            content
                .highPriorityGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 12).onEnded { _ in manager.showOptions(album) })
                .accessibilityAction(named: Text(L10n.text("Album options"))) { manager.showOptions(album) }
        } else {
            content
        }
    }
}

private struct AlbumCarouselSection: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let title: String
    let albums: [BrowsableAlbum]
    let coverRevision: UUID
    var sourceType: PHAssetCollectionType = .album
    @StateObject private var manager = AlbumManagementController()
    @State private var openedAlbum: BrowsableAlbum?

    var body: some View {
        let _ = appLanguageLocale
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink {
                AlbumCategoryList(library: library, title: title, albums: albums, coverRevision: coverRevision, sourceType: sourceType)
            } label: {
                HStack(spacing: 8) {
                    Text(title).font(.title2.bold())
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 24)
            .accessibilityHint(L10n.text("Show all albums in a vertical list"))
            if albums.isEmpty {
                Text(L10n.text("No albums available")).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 24)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(albums) { album in
                            Button { openedAlbum = album } label: {
                                AlbumCover(album: album, revision: coverRevision)
                                    .frame(width: 156, height: 184)
                                    .overlay(alignment: .bottom) {
                                        LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                                    }
                                    .overlay(alignment: .bottomLeading) {
                                        Text(album.title).font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white).multilineTextAlignment(.leading)
                                            .lineLimit(2).padding(14)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 22))
                            }
                            .buttonStyle(.plain)
                            .modifier(AlbumOptionsGesture(album: album, enabled: sourceType == .album, manager: manager))
                            .accessibilityLabel(album.title)
                            .accessibilityHint(L10n.text("Open album photos and videos"))
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 24, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .modifier(AlbumManagementDialogs(library: library, manager: manager))
        .navigationDestination(isPresented: Binding(get: { openedAlbum != nil }, set: { if !$0 { openedAlbum = nil } })) {
            if let openedAlbum { AlbumContentsPage(library: library, album: openedAlbum) }
        }
    }
}

private struct AlbumCategoryList: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let title: String
    let albums: [BrowsableAlbum]
    let coverRevision: UUID
    var sourceType: PHAssetCollectionType = .album
    @StateObject private var manager = AlbumManagementController()
    @State private var openedAlbum: BrowsableAlbum?
    @State private var refreshedAlbums: [BrowsableAlbum]?
    private var displayedAlbums: [BrowsableAlbum] { refreshedAlbums ?? albums }

    var body: some View {
        let _ = appLanguageLocale
        List {
            ForEach(displayedAlbums) { album in
                Button { openedAlbum = album } label: {
                    HStack(spacing: 14) {
                        AlbumCover(album: album, revision: coverRevision)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text(album.title).font(.body).padding(.vertical, 8)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(AlbumOptionsGesture(album: album, enabled: sourceType == .album, manager: manager))
            }
        }
        .overlay {
            if displayedAlbums.isEmpty {
                ContentUnavailableView(L10n.text("No Albums"), systemImage: "rectangle.stack")
            }
        }
        .modifier(AlbumManagementDialogs(library: library, manager: manager))
        .navigationDestination(isPresented: Binding(get: { openedAlbum != nil }, set: { if !$0 { openedAlbum = nil } })) {
            if let openedAlbum { AlbumContentsPage(library: library, album: openedAlbum) }
        }
        .task(id: "\(library.albumRevision)-\(library.libraryChangeRevision)") {
            let fetched = await Task.detached(priority: .userInitiated) { AlbumGroups.fetch() }.value
            guard !Task.isCancelled else { return }
            refreshedAlbums = sourceType == .album ? fetched.user : fetched.system.filter { $0.collection.assetCollectionSubtype != .smartAlbumFavorites }
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
    }
}

private struct AlbumCover: View {
    @Environment(\.locale) private var appLanguageLocale
    let album: BrowsableAlbum
    let revision: UUID
    @State private var asset: PHAsset?

    var body: some View {
        let _ = appLanguageLocale
        ZStack {
            Color.white.opacity(0.07)
            if let asset { AlbumCoverImage(asset: asset).id(asset.localIdentifier) }
            else {
                Image(systemName: "rectangle.stack").font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(album.id)/\(revision)") {
            let cover = await AlbumCoverStore.shared.cover(for: album.collection, revision: revision)
            guard !Task.isCancelled else { return }
            asset = cover
        }
        .accessibilityHidden(true)
    }
}

private struct AlbumCoverImage: View {
    @Environment(\.locale) private var appLanguageLocale
    let asset: PHAsset
    @Environment(\.displayScale) private var displayScale
    @StateObject private var loader: ThumbnailLoader

    init(asset: PHAsset) {
        self.asset = asset
        _loader = StateObject(wrappedValue: ThumbnailLoader(asset: asset))
    }

    var body: some View {
        let _ = appLanguageLocale
        GeometryReader { geometry in
            let target = CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale)
            ZStack {
                if let image = loader.image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else { Image(systemName: "rectangle.stack").foregroundStyle(.secondary) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .onAppear { loader.load(asset: asset, target: target) }
            .onChange(of: target) { _, size in loader.load(asset: asset, target: size) }
            .onDisappear { loader.cancel() }
        }
    }
}

private struct AlbumContentsPage: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let album: BrowsableAlbum?
    var month: PhotoMonth? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var pager = AlbumContentsPager()
    @State private var assets: [PHAsset] = []
    @State private var loading = false
    @State private var hasMore = true
    @State private var selected: MediaSelection?
    @StateObject private var viewerSlots = PhotoSlotFrames()
    @State private var viewedPhotoID: String?
    @State private var selecting = false
    @State private var checked: Set<String> = []
    @State private var busy = false
    @State private var visible = true
    @State private var excludedFromPager: Set<String> = []
    @State private var gridNeedsReload = false
    private var title: String { month?.title ?? album?.title ?? L10n.text("All Photos") }
    private var chosen: [PHAsset] { assets.filter { checked.contains($0.localIdentifier) } }

    var body: some View {
        let _ = appLanguageLocale
        ScrollView {
            CollectionReturnAllButton(library: library, scope: month.map { .month($0) } ?? album.map { .album($0) } ?? .library, busyChanged: { busy = $0 })
                .padding(.horizontal, 16).padding(.vertical, 12).disabled(busy || selecting)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 4)], spacing: 4) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    albumCell(asset)
                }
            }
            .padding(.horizontal, 4)
            if hasMore {
                ProgressView(L10n.text("Loading photos…")).padding()
                    .onAppear { Task { await loadMore() } }
            } else if assets.isEmpty {
                ContentUnavailableView(L10n.text("No Photos or Videos"), systemImage: "photo.on.rectangle",
                    description: Text(album == nil ? L10n.text("No accessible items are available outside Recently Removed.") : L10n.text("This album is empty or its items aren’t included in your Photos access.")))
                    .padding(.top, 48)
            }
        }
        .modifier(AlbumViewerGrid(slots: viewerSlots, viewedID: viewedPhotoID))
        .modifier(AnalysisInteractionYield())
        .modifier(GridDragSelection(ids: assets.map(\.localIdentifier), enabled: selecting && !busy, checked: $checked))
        .safeAreaInset(edge: .bottom) {
            if selecting {
                if !chosen.isEmpty {
                    VStack(spacing: 6) {
                        Text(L10n.text("\(chosen.count) selected")).font(.caption).foregroundStyle(.secondary)
                        LibraryMediaActionBar(library: library, assets: chosen, sourceAlbum: album?.collection, busyChanged: { busy = $0 }, deleted: removeItemsFromGrid,
                            albumsChanged: { Task { await reconcileMembership() } }, removedFromAlbum: removeItemsFromGrid)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Color(red: 0.035, green: 0.055, blue: 0.09))
                } else { Color.clear.frame(height: 86) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? L10n.text("Cancel") : L10n.text("Select")) { selecting.toggle(); checked.removeAll() }
                    .disabled(busy || (!selecting && assets.isEmpty))
            }
        }
        .navigationBarBackButtonHidden(busy)
        .onChange(of: library.reviewRevision) { _, _ in
            if album == nil && month == nil {
                let removed = Set(assets.filter { library.decisions[$0.localIdentifier] == LibrarySection.removed.rawValue }.map(\.localIdentifier))
                removeItemsFromGrid(removed)
            }
        }
        .onChange(of: library.deletionRevision) { old, _ in removeItemsFromGrid(library.deletedIDs(since: old)) }
        .onChange(of: library.libraryChangeRevision) { _, _ in
            gridNeedsReload = true; Task { await reloadGridIfNeeded() }
        }
        .onChange(of: loading) { _, value in if !value { Task { await reloadGridIfNeeded() } } }
        .onChange(of: selecting) { _, value in if !value { Task { await reloadGridIfNeeded() } } }
        .onChange(of: busy) { _, value in if !value { Task { await reloadGridIfNeeded() } } }
        .onAppear {
            visible = true
            Task { await reloadGridIfNeeded(); if assets.isEmpty && hasMore { await loadMore() } }
        }
        .onDisappear { visible = false }
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .refreshable {
            gridNeedsReload = true
            await reloadGridIfNeeded()
        }
        .fullScreenCover(item: $selected, onDismiss: { Task { await reconcileMembership(); await reloadGridIfNeeded() } }) { selection in
            AlbumPhotoPreview(library: library, index: AlbumViewerIndex(assets), initialID: selection.id, slots: viewerSlots, hasMore: hasMore,
                sourceAlbum: album?.collection, sourceRemoved: removeItemsFromGrid, loadMore: {
                    await loadMore()
                    return AlbumViewerPage(assets: assets, hasMore: hasMore)
                }, onPage: { viewedPhotoID = $0 })
        }
    }

    private var canReplaceGrid: Bool {
        visible && !busy && !selecting && selected == nil && library.hasAccess
    }

    @MainActor private func reloadGridIfNeeded() async {
        guard gridNeedsReload, canReplaceGrid, !loading else { return }
        loading = true
        defer { loading = false }
        // Refill the already loaded depth off the main thread. Keep the old
        // thumbnails and scroll anchor until the entire replacement is ready.
        let replacement = AlbumContentsPager()
        let revision = library.libraryChangeRevision
        let depth = max(64, assets.count)
        let removed = album == nil && month == nil
            ? Set(library.decisions.compactMap { $0.value == LibrarySection.removed.rawValue ? $0.key : nil })
            : Set<String>()
        let page = await replacement.reload(in: album?.collection, month: month, depth: depth, excluding: removed)
        guard revision == library.libraryChangeRevision, canReplaceGrid else { return }
        pager = replacement
        assets = page.assets
        hasMore = page.hasMore
        excludedFromPager.removeAll()
        checked.removeAll()
        gridNeedsReload = false
    }

    private func albumCell(_ asset: PHAsset) -> some View {
        Button {
            if selecting {
                if !checked.insert(asset.localIdentifier).inserted { checked.remove(asset.localIdentifier) }
            } else {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { viewedPhotoID = nil; selected = MediaSelection(asset: asset) }
            }
        } label: {
            GeometryReader { geometry in
                AssetThumbnail(asset: asset, target: CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale), livePlaybackEnabled: !selecting && !busy && selected == nil)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .overlay(alignment: .bottomLeading) {
                        if library.isFavorite(asset) {
                            Image(systemName: "heart.fill").font(.caption.weight(.semibold))
                                .foregroundStyle(.white).padding(6)
                                .background(.black.opacity(0.45), in: Circle()).padding(5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if asset.mediaType == .video && !selecting {
                            Image(systemName: "play.fill").font(.caption.weight(.semibold))
                                .foregroundStyle(.white).padding(8).shadow(radius: 3)
                        }
                    }
                    .modifier(ThumbnailBacking(isPreviewing: selected != nil && (viewedPhotoID ?? selected?.id) == asset.localIdentifier))
                    .clipped()
            }
            .aspectRatio(1, contentMode: .fit)
            .modifier(MediaSelectionBadge(selecting: selecting, checked: checked.contains(asset.localIdentifier)))
        }
        .modifier(GridCellFrame(id: asset.localIdentifier)).id(asset.localIdentifier)
        .buttonStyle(.plain).disabled(busy)
        .accessibilityLabel(asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo"))
        .accessibilityValue((selecting ? (checked.contains(asset.localIdentifier) ? L10n.text("Selected") : L10n.text("Not selected")) : "") + (library.isFavorite(asset) ? L10n.text(", Favorite") : ""))
        .onAppear {
            if asset.localIdentifier == assets.last?.localIdentifier {
                Task { await loadMore() }
            }
        }
    }

    private func removeItemsFromGrid(_ ids: Set<String>) {
        excludedFromPager.formUnion(ids)
        assets.removeAll { ids.contains($0.localIdentifier) }
        checked.subtract(ids)
    }

    @MainActor private func reconcileMembership() async {
        guard let album else { return }
        let snapshot = assets
        let members = await pager.currentMembers(snapshot, in: album.collection)
        let missing = Set(snapshot.map(\.localIdentifier)).subtracting(members)
        removeItemsFromGrid(missing)
    }

    @MainActor private func loadMore() async {
        guard !loading, hasMore, (visible || selected != nil) else { return }
        loading = true
        defer { loading = false }
        if album == nil {
            while !library.hasLoadedSnapshot {
                guard (visible || selected != nil), library.hasAccess, !Task.isCancelled else { return }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
        while hasMore && (visible || selected != nil) {

            let page = await pager.next(in: album?.collection, month: month)
            // Keep an already-consumed page if a preview temporarily covers the
            // grid; dropping it would leave a hole in the actor's cursor.
            let known = Set(assets.map(\.localIdentifier))
            let available = page.assets.filter { !known.contains($0.localIdentifier) && !excludedFromPager.contains($0.localIdentifier) &&
                (album != nil || month != nil || library.decisions[$0.localIdentifier] != LibrarySection.removed.rawValue) }
            assets.append(contentsOf: available)
            hasMore = page.hasMore
            if !available.isEmpty { break }
            await Task.yield()
        }
    }
}

private struct AlbumViewerPage {
    let assets: [PHAsset]
    let hasMore: Bool
}

/// Keep the array and its positions together so both can be shared by value
/// across presentation updates. The viewer mutates its own copy when paging.
private struct AlbumViewerIndex {
    private(set) var assets: [PHAsset] = []
    private(set) var ids: [String] = []
    private(set) var positions: [String: Int] = [:]

    init(_ source: [PHAsset]) {
        for asset in source {
            let id = asset.localIdentifier
            guard positions[id] == nil else { continue }
            positions[id] = assets.count
            assets.append(asset)
            ids.append(id)
        }
    }
}

private struct AlbumViewerContext {
    let index: AlbumViewerIndex
    let hasMore: Bool
    let sourceAlbum: PHAssetCollection?
    let sourceRemoved: (Set<String>) -> Void
    let loadMore: () async -> AlbumViewerPage
}

/// Keep the real grid cells laid out beneath the viewer, just as the Kept and
/// Recently Removed grids do. Paging keeps the current return target visible.
private struct AlbumViewerGrid: ViewModifier {
    let slots: PhotoSlotFrames
    let viewedID: String?
    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .background(GeometryReader { geometry in
                    Color.clear.onAppear { slots.viewport = geometry.frame(in: .global) }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in slots.viewport = frame }
                })
                .onPreferenceChange(CollectionFrames.self) { slots.frames = $0 }
                .onChange(of: viewedID) { _, id in
                    guard let id else { return }
                    if slots.frames[id].map({ slots.viewport.contains($0.insetBy(dx: 1, dy: 1)) }) != true {
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
        }
    }
}

/// A presentation adapter only: all rendering, gestures and thumbnail-return
/// animation belong to the same CollectionDetail used by Kept/Recently Removed.
private struct AlbumPhotoPreview: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: PhotoLibrary
    let index: AlbumViewerIndex
    let initialID: String
    let slots: PhotoSlotFrames
    var hasMore = false
    var sourceAlbum: PHAssetCollection?
    var sourceRemoved: (Set<String>) -> Void = { _ in }
    var loadMore: () async -> AlbumViewerPage = { AlbumViewerPage(assets: [], hasMore: false) }
    let onPage: (String) -> Void

    var body: some View {
        GeometryReader { window in
            CollectionDetail(library: library, section: .kept, initialID: initialID,
                slots: slots, screenInsets: window.safeAreaInsets,
                album: AlbumViewerContext(index: index, hasMore: hasMore, sourceAlbum: sourceAlbum,
                    sourceRemoved: sourceRemoved, loadMore: loadMore),
                onPage: onPage, onClose: {
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { dismiss() }
                })
                .frame(width: window.size.width + window.safeAreaInsets.leading + window.safeAreaInsets.trailing,
                       height: window.size.height + window.safeAreaInsets.top + window.safeAreaInsets.bottom)
                .offset(x: -window.safeAreaInsets.leading, y: -window.safeAreaInsets.top)
        }
        .presentationBackground(.clear)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(true)
    }
}

private struct PhotoLibraryPage {
    struct Entry {
        let asset: PHAsset
        let id: String
        let position: Int
    }
    let entries: [Entry]
    let hasMore: Bool
}

private extension SwipeReviewMode {
    func includes(_ asset: PHAsset) -> Bool {
        let media: SwipeMediaType
        switch asset.mediaType {
        case .image: media = .photo
        case .video: media = .video
        default: media = .other
        }
        let recording: Bool
        #if compiler(>=6.2)
        recording = asset.mediaSubtypes.contains(.videoScreenRecording)
        #else
        // Public SDK 26 PhotosTypes.h defines this iOS 13+ flag as 1 << 19.
        // Use its documented value when compiling with older SDK headers.
        recording = asset.mediaSubtypes.contains(PHAssetMediaSubtype(rawValue: 1 << 19))
        #endif
        return includes(media: media, isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                        isScreenRecording: recording)
    }
}

/// Holds a lazy Photos query off the UI thread. Never enumerates the complete
/// library at launch; every read materializes at most 128 asset records.
private actor PhotoLibraryPager {
    private var result: PHFetchResult<PHAsset>?
    private var cursor = 0
    private var fetchLimit = 128
    private var generation = UUID()
    private var datePredicate: NSPredicate?
    private var mode: SwipeReviewMode = .all
    private var albumID: String?
    private var explicitIDs: [String]?
    private var explicitPositions: [String: Int] = [:]
    private var album: PHAssetCollection?

    private func fetchPrefix() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        switch mode {
        case .photos: options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos: options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        default: options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        }
        if let datePredicate {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [options.predicate!, datePredicate])
        }
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.wantsIncrementalChangeDetails = false
        options.fetchLimit = fetchLimit
        if albumID != nil {
            guard let album else { return PHAsset.fetchAssets(withLocalIdentifiers: [], options: nil) }
            return PHAsset.fetchAssets(in: album, options: options)
        }
        return PHAsset.fetchAssets(with: options)
    }

    func resolvedAlbum() -> PHAssetCollection? { album }

    private nonisolated func rank(_ asset: PHAsset) -> Int {
        guard let date = asset.creationDate?.timeIntervalSince1970, date.isFinite else { return Int.max }
        return -Int((date * 1000).rounded())
    }

    func reset(generation: UUID, mode: SwipeReviewMode, scope: OnThisDayScope, albumID: String? = nil, assetIDs: [String]? = nil, month: PhotoMonth? = nil) {
        self.mode = mode
        explicitIDs = assetIDs.map { SwipeUtilitySource.uniqueIDs($0) }
        explicitPositions = Dictionary(uniqueKeysWithValues: (explicitIDs ?? []).enumerated().map { ($0.element, $0.offset) })
        self.albumID = albumID
        album = albumID.flatMap { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject }
        if album?.assetCollectionSubtype == .smartAlbumAllHidden { album = nil }
        datePredicate = nil
        if mode == .onThisDay {
            let bounds = PHFetchOptions()
            bounds.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            bounds.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [bounds.predicate!, NSPredicate(format: "creationDate != nil")])
            bounds.fetchLimit = 1
            bounds.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let earliest = PHAsset.fetchAssets(with: bounds).firstObject?.creationDate
            bounds.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let latest = PHAsset.fetchAssets(with: bounds).firstObject?.creationDate
            let ranges = earliest.flatMap { first in latest.map { scope.intervals(earliest: first, latest: $0) } } ?? []
            datePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: ranges.map {
                NSPredicate(format: "creationDate >= %@ AND creationDate < %@", $0.start as NSDate, $0.end as NSDate)
            })
        } else if mode == .weekAgo {
            let day = scope.previousWeek
            datePredicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", day.start as NSDate, day.end as NSDate)
        }
        if let month { datePredicate = month.predicate }
        fetchLimit = 128
        LaunchDiagnostics.mark("Initial Photos query started (worker)")
        result = explicitIDs == nil ? fetchPrefix() : nil
        LaunchDiagnostics.mark("Initial Photos query returned")
        cursor = 0
        self.generation = generation
    }

    func next(generation: UUID) -> PhotoLibraryPage? {
        guard generation == self.generation else { return nil }
        if let explicitIDs {
            let end = min(cursor + 128, explicitIDs.count)
            let pageIDs = Array(explicitIDs[cursor..<end])
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: pageIDs, options: nil)
            var found: [String: PHAsset] = [:]
            fetched.enumerateObjects { asset, _, _ in
                if !asset.isHidden && self.mode.includes(asset) { found[asset.localIdentifier] = asset }
            }
            let entries = pageIDs.enumerated().compactMap { offset, id -> PhotoLibraryPage.Entry? in
                guard let asset = found[id] else { return nil }
                return .init(asset: asset, id: id, position: cursor + offset)
            }
            cursor = end
            return PhotoLibraryPage(entries: entries, hasMore: end < explicitIDs.count)
        }
        guard var result else { return nil }
        if cursor >= result.count && result.count == fetchLimit {
            let anchor = cursor > 0 ? result.object(at: min(cursor - 1, result.count - 1)) : nil
            fetchLimit += 128
            result = fetchPrefix()
            self.result = result
            if let anchor {
                let newIndex = result.index(of: anchor)
                // Library changes can shift offsets. Revisit a bounded prefix if
                // the anchor was deleted; ID filtering prevents duplicates.
                cursor = newIndex == NSNotFound ? 0 : newIndex + 1
            }
        }
        cursor = min(cursor, result.count)
        let end = min(cursor + 128, result.count)
        var entries: [PhotoLibraryPage.Entry] = []
        for index in cursor..<end {
            let asset = result.object(at: index)
            // Screen flags are read from public PHAsset metadata on this worker,
            // avoiding unsupported predicate-key aliases and guessed filenames.
            guard mode.includes(asset) else { continue }
            entries.append(.init(asset: asset, id: asset.localIdentifier, position: rank(asset)))
        }
        cursor = end
        return PhotoLibraryPage(entries: entries, hasMore: end < result.count || result.count == fetchLimit)
    }

    func lookup(_ ids: [String], generation: UUID) -> [PhotoLibraryPage.Entry] {
        guard generation == self.generation else { return [] }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var entries: [PhotoLibraryPage.Entry] = []
        fetched.enumerateObjects { asset, _, _ in
            entries.append(.init(asset: asset, id: asset.localIdentifier, position: self.explicitPositions[asset.localIdentifier] ?? self.rank(asset)))
        }
        return entries
    }
}

private enum PhotoLibraryIndex {
    static func reviewed(_ assets: [PHAsset], section: LibrarySection, decisions: [String: String], dates: [String: Double]) async -> [PHAsset] {
        await Task.detached(priority: .userInitiated) {
            var seen: Set<String> = []
            return assets.filter {
                let id = $0.localIdentifier
                return seen.insert(id).inserted && decisions[id] == section.rawValue
            }.sorted { lhs, rhs in
                let left = dates[lhs.localIdentifier] ?? 0, right = dates[rhs.localIdentifier] ?? 0
                if left != right { return left > right }
                let l = lhs.creationDate ?? .distantPast, r = rhs.creationDate ?? .distantPast
                if l != r { return l > r }
                return lhs.localIdentifier < rhs.localIdentifier
            }
        }.value
    }
}

private final class PhotoLibraryChangeRelay: NSObject, PHPhotoLibraryChangeObserver {
    let changed: @MainActor @Sendable () -> Void
    init(changed: @escaping @MainActor @Sendable () -> Void) { self.changed = changed }
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        let changed = changed
        Task { @MainActor in changed() }
    }
    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
}

@MainActor
private final class PhotoLibrary: ObservableObject {
    let similarShots = SimilarShotsModel.shared
    let utilities = PhotoUtilitiesModel.shared
    let months = MonthCollectionsModel()
    @Published var assets: [PHAsset] = []
    @Published private(set) var reviewRevision = 0
    @Published private(set) var isReturningCollection = false
    @Published private(set) var isLoading = true
    @Published private(set) var hasLoadedSnapshot = false
    @Published private(set) var libraryHasMedia = false
    private var refreshTask: Task<Void, Never>?
    private var refreshingRevision = 0
    private var refreshGeneration = UUID()
    private var preferencesLoaded = false
    @Published private(set) var swipeMode: SwipeReviewMode = .all
    @Published private(set) var swipeAlbum: BrowsableAlbum?
    @Published private(set) var swipeUtility: SwipeUtilitySource?
    @Published private(set) var swipeMonth: PhotoMonth?
    private(set) var swipeUtilitySnapshot: Set<String> = []
    @Published private(set) var swipeAlbumUnavailable = false
    private var albumReviews: [String: Set<String>] = [:]
    private let albumReviewsKey = "PhotoCleaner.albumReviews.v1"
    private var albumMemberIDs: Set<String> = []
    private var displayedQueueSourceID: String?
    var swipeCollectionKey: String? { swipeMonth?.id ?? swipeUtility?.id ?? swipeAlbum?.id }
    var swipeSourceTitle: String { swipeMonth?.title ?? swipeUtility.map { L10n.key($0.title) } ?? swipeAlbum?.title ?? L10n.key(swipeMode.rawValue) }
    var swipeUtilityEmptyMessage: String {
        switch swipeUtility {
        case .category(.cameraPhotos): return L10n.text("Photos with camera metadata appear here automatically.")
        case .category(.recentlyViewed): return L10n.text("Photos you open in Keepora appear here.")
        case .category(.recentlyShared): return L10n.text("Photos you share in Keepora appear here.")
        default: return L10n.text("New matches appear here automatically. Saved progress stays checked.")
        }
    }
    func utilitySwipeIDs(_ source: SwipeUtilitySource) -> [String] {
        switch source {
        case .similarShots: return SwipeUtilitySource.uniqueIDs(similarShots.groups.flatMap { $0.assets.map(\.localIdentifier) })
        case .category(let kind): return utilities.ids(for: kind)
        }
    }
    @Published private(set) var dayScope = OnThisDayScope()
    @Published private(set) var libraryChangeRevision = 0
    @Published private(set) var deletionRevision = 0
    @Published private(set) var albumRevision = 0
    private var deletedIDRevisions: [String: Int] = [:]
    private var changeRelay: PhotoLibraryChangeRelay?
    private var dayReviews: [String: Set<String>] = [:]
    private let dayReviewsKey = "PhotoCleaner.dayReviews.v1"
    private var pager = PhotoLibraryPager()
    private var pageTask: Task<Void, Never>?
    private var collectionTasks: [LibrarySection: Task<Void, Never>] = [:]
    @Published private(set) var readyCollections: Set<LibrarySection> = []
    private var requestedCollection: LibrarySection?
    private var hasMorePages = true
    private var excludedAssetIDs: Set<String> = []
    private var metadataRevision = 0
    private var displayedQueueMode: SwipeReviewMode?
    private var displayedQueueScope: OnThisDayScope?
    private var displayedQueueAuthorization: PHAuthorizationStatus?
    private var assetPositions: [String: Int] = [:]
    private let persistenceQueue = DispatchQueue(label: "PhotoCleaner.review.persistence", qos: .utility)
    @Published var decisions: [String: String] = [:]
    @Published private(set) var favoriteStates: [String: Bool] = [:]
    @Published private(set) var locationStates: [String: CLLocation] = [:]
    @Published private(set) var decisionDates: [String: Double] = [:]
    @Published var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var pending: [PHAsset] = []
    @Published private(set) var kept: [PHAsset] = []
    @Published private(set) var removed: [PHAsset] = []
    @Published private(set) var recentAlbum: PHAssetCollection?
    private struct DayReviewUndo { let key: String; let wasReviewed: Bool }
    private enum LastAction {
        case review(id: String, decision: String?, date: Double?, addedAlbum: String?, day: DayReviewUndo?, album: DayReviewUndo?)
        case favorite(id: String, wasFavorite: Bool)
    }
    @Published private var lastAction: LastAction?
    private var addedAlbumForReview: [String: String] = [:]
    var canUndo: Bool { lastAction != nil }

    // Deliberately session-only: a fresh process must ask for an album again.
    private var sessionAlbumID: String?
    private let storageKey = "PhotoCleaner.decisions.v1"
    private let datesKey = "PhotoCleaner.decisionDates.v1"

    init() {}

    var hasAccess: Bool { authorization == .authorized || authorization == .limited }

    func items(in section: LibrarySection) -> [PHAsset] {
        switch section {
        case .all: return pending
        case .kept: return kept
        case .removed: return removed
        }
    }

    func requestAccess() async {
        authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refresh()
    }

    func isFavorite(_ asset: PHAsset) -> Bool {
        favoriteStates[asset.localIdentifier] ?? asset.isFavorite
    }

    func chooseSwipeMode(_ mode: SwipeReviewMode) {
        guard preferencesLoaded else { return }
        swipeMode = mode
        swipeMonth = nil
        swipeUtility = nil; swipeUtilitySnapshot = []
        swipeAlbum = nil; swipeAlbumUnavailable = false
        refresh()
    }

    func chooseSwipeAlbum(_ album: BrowsableAlbum) {
        guard preferencesLoaded, album.collection.assetCollectionSubtype != .smartAlbumAllHidden else { return }
        swipeMode = .all
        swipeMonth = nil
        swipeUtility = nil; swipeUtilitySnapshot = []
        swipeAlbum = album; swipeAlbumUnavailable = false
        refresh()
    }

    func chooseSwipeUtility(_ source: SwipeUtilitySource) {
        guard preferencesLoaded, hasAccess else { return }
        swipeMode = .all
        swipeMonth = nil
        swipeAlbum = nil; swipeAlbumUnavailable = false
        swipeUtility = source; swipeUtilitySnapshot = []
        refresh()
    }

    func chooseSwipeMonth(_ month: PhotoMonth) {
        guard preferencesLoaded, hasAccess else { return }
        swipeMode = .all; swipeMonth = month
        swipeAlbum = nil; swipeAlbumUnavailable = false
        swipeUtility = nil; swipeUtilitySnapshot = []
        refresh()
    }

    private func needsReview(_ asset: PHAsset, memberIDs: Set<String>? = nil) -> Bool {
        guard !asset.isHidden, swipeMode.includes(asset) else { return false }
        if let key = swipeCollectionKey {
            return AlbumSwipeReviewPolicy.needsReview(id: asset.localIdentifier, albumID: key,
                memberIDs: memberIDs ?? albumMemberIDs, removed: decisions[asset.localIdentifier] == LibrarySection.removed.rawValue, history: albumReviews)
        }
        if swipeMode.usesDateScope {
            return swipeMode.needsReview(id: asset.localIdentifier, captureDate: asset.creationDate, today: dayScope, history: dayReviews)
        }
        return decisions[asset.localIdentifier] == nil
    }

    func refresh(synchronizeEdits: Bool = false) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if synchronizeEdits && status == authorization && refreshTask != nil &&
            refreshingRevision == libraryChangeRevision && dayScope == OnThisDayScope() { return }
        refreshingRevision = libraryChangeRevision
        refreshTask?.cancel(); refreshTask = nil
        pageTask?.cancel(); pageTask = nil
        for task in collectionTasks.values { task.cancel() }
        collectionTasks.removeAll()
        // Keep a visible review grid mounted while its replacement is fetched.
        if synchronizeEdits, status == authorization, let requestedCollection {
            readyCollections.formIntersection([requestedCollection])
        } else { readyCollections.removeAll() }
        refreshGeneration = UUID()
        let generation = refreshGeneration
        let metadataAtStart = metadataRevision
        let deletionsAtStart = deletionRevision
        let mode = swipeMode
        let sourceAlbumID = swipeAlbum?.id
        let sourceUtility = swipeUtility
        let sourceMonth = swipeMonth
        let sourceKey = swipeCollectionKey
        dayScope = OnThisDayScope()
        let scope = dayScope
        let preserveVisibleQueue = hasLoadedSnapshot && displayedQueueMode == mode && displayedQueueSourceID == sourceKey &&
            displayedQueueAuthorization == status && (!mode.usesDateScope || displayedQueueScope == scope) &&
            (sourceMonth == nil || displayedQueueScope?.timeZone == scope.timeZone)
        dayReviews = scope.retainedHistory(dayReviews)
        authorization = status
        guard hasAccess else {
            changeRelay = nil
            assets = []; pending = []; kept = []; removed = []; assetPositions = [:]; albumMemberIDs.removeAll()
            favoriteStates.removeAll(); locationStates.removeAll()
            isLoading = false; hasLoadedSnapshot = false; libraryHasMedia = false; reviewRevision += 1
            return
        }
        if changeRelay == nil {
            let relay = PhotoLibraryChangeRelay { [weak self] in self?.libraryChangeRevision += 1 }
            changeRelay = relay
            PHPhotoLibrary.shared().register(relay)
        }
        // A favorite/property write may notify Photos without changing pixels.
        // Keep the mounted cards during same-context revalidation.
        isLoading = !preserveVisibleQueue || pending.isEmpty
        if !preserveVisibleQueue { pending = []; albumMemberIDs.removeAll() }
        let worker = PhotoLibraryPager()
        pager = worker
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !preferencesLoaded {
                LaunchDiagnostics.mark("Review history load started (worker)")
                let keys = (storageKey, datesKey, dayReviewsKey, albumReviewsKey)
                let stored = await Task.detached(priority: .userInitiated) {
                    let annual = UserDefaults.standard.dictionary(forKey: keys.2) as? [String: [String]] ?? [:]
                    return (UserDefaults.standard.dictionary(forKey: keys.0) as? [String: String] ?? [:],
                            UserDefaults.standard.dictionary(forKey: keys.1) as? [String: Double] ?? [:],
                            scope.retainedHistory(annual).mapValues { Set($0) },
                            (UserDefaults.standard.dictionary(forKey: keys.3) as? [String: [String]] ?? [:]).mapValues { Set($0) })
                }.value
                guard !Task.isCancelled, generation == refreshGeneration else { return }
                LaunchDiagnostics.mark("Review history load returned")
                decisions = stored.0; decisionDates = stored.1
                dayReviews = stored.2
                albumReviews = stored.3
                preferencesLoaded = true
            }
            // Revalidate this session's destination before publishing cards.
            // A fresh launch has no destination and correctly opens the chooser.
            await refreshRecentAlbum()
            guard !Task.isCancelled, generation == refreshGeneration else { return }
            if let sourceUtility {
                switch sourceUtility {
                case .similarShots: await similarShots.restore()
                case .category: await utilities.restore()
                }
            }
            guard !Task.isCancelled, generation == refreshGeneration else { return }
            let utilityIDs = sourceUtility.map { utilitySwipeIDs($0) }
            await worker.reset(generation: generation, mode: mode, scope: scope, albumID: sourceAlbumID, assetIDs: utilityIDs, month: sourceMonth)
            let resolved = await worker.resolvedAlbum()
            guard !Task.isCancelled, generation == refreshGeneration else { return }
            if sourceAlbumID != nil {
                swipeAlbumUnavailable = resolved == nil
                if let resolved { swipeAlbum = BrowsableAlbum(collection: resolved) }
            }
            // Startup publishes one bounded page. An already-visible queue can
            // stage further bounded pages below without blanking its cards.
            guard let first = await worker.next(generation: generation), !Task.isCancelled,
                  generation == refreshGeneration else { return }
            var stagedMembers = Set(first.entries.map(\.id))
            var entries = first.entries.filter { needsReview($0.asset, memberIDs: stagedMembers) }
            var more = first.hasMore
            if preserveVisibleQueue {
                // Reviewed prefixes can span many bounded pages. Stage them on
                // the worker without replacing a visible deck with a spinner.
                while entries.filter({ needsReview($0.asset, memberIDs: stagedMembers) }).count < 3 && more {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard let page = await worker.next(generation: generation), !Task.isCancelled,
                          generation == refreshGeneration else { return }
                    more = page.hasMore
                    stagedMembers.formUnion(page.entries.map(\.id))
                    entries.append(contentsOf: page.entries.filter { needsReview($0.asset, memberIDs: stagedMembers) })
                }
            }
            // Ignore deletions made while this async snapshot was being built.
            excludedAssetIDs = deletedIDs(since: deletionsAtStart)
            assets = []; assetPositions = [:]
            // No suspension between clearing/replacing: observers see a single
            // queue publication, with stable localIdentifier-based card identity.
            let reviewedEntries = entries.filter { !excludedAssetIDs.contains($0.id) && needsReview($0.asset, memberIDs: stagedMembers) }
            for entry in reviewedEntries { assetPositions[entry.id] = entry.position }
            albumMemberIDs = stagedMembers
            assets = reviewedEntries.map(\.asset)
            pending = assets
            hasMorePages = more
            libraryHasMedia = !first.entries.isEmpty
            displayedQueueMode = mode; displayedQueueScope = scope; displayedQueueAuthorization = status
            displayedQueueSourceID = sourceKey
            swipeUtilitySnapshot = Set(utilityIDs ?? [])
            LaunchDiagnostics.mark("First bounded Photos page published")
            hasLoadedSnapshot = true
            isLoading = pending.isEmpty && more
            if synchronizeEdits && metadataAtStart == metadataRevision {
                favoriteStates.removeAll(); locationStates.removeAll()
            }
            reviewRevision += 1
            refreshTask = nil
            ensureQueueBuffer()
            if let requestedCollection { prepareCollection(requestedCollection, force: synchronizeEdits) }
        }
    }

    private func mergePage(_ entries: [PhotoLibraryPage.Entry], intoQueue: Bool) {
        if intoQueue { albumMemberIDs.formUnion(entries.map(\.id)) }
        var queueIDs = Set(pending.map(\.localIdentifier))
        for entry in entries where !excludedAssetIDs.contains(entry.id) {
            // Skipped reviewed records are not retained by the swipe queue.
            if intoQueue && !needsReview(entry.asset) { continue }
            if assetPositions[entry.id] == nil { assets.append(entry.asset) }
            assetPositions[entry.id] = entry.position
            if intoQueue && queueIDs.insert(entry.id).inserted { pending.append(entry.asset) }
        }
        if intoQueue { pending.sort { (assetPositions[$0.localIdentifier] ?? Int.max) < (assetPositions[$1.localIdentifier] ?? Int.max) } }
    }

    private func ensureQueueBuffer() {
        guard refreshTask == nil, pageTask == nil, hasMorePages, pending.count < 12, hasAccess else { return }
        let generation = refreshGeneration
        let worker = pager
        isLoading = pending.isEmpty
        pageTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while pending.count < 12 && hasMorePages && !Task.isCancelled {
                guard let page = await worker.next(generation: generation), !Task.isCancelled,
                      generation == refreshGeneration else { return }
                hasMorePages = page.hasMore
                if !page.entries.isEmpty { libraryHasMedia = true }
                mergePage(page.entries, intoQueue: true)
                isLoading = pending.isEmpty && hasMorePages
                if !pending.isEmpty { reviewRevision += 1 }
                // Release Photos/CPU pressure between bounded reads, even when
                // many recent records have already been reviewed.
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
            guard generation == refreshGeneration else { return }
            isLoading = false
            pageTask = nil
        }
    }

    func collectionReady(_ section: LibrarySection) -> Bool { readyCollections.contains(section) }

    func prepareCollection(_ section: LibrarySection, force: Bool = false) {
        requestedCollection = section == .all ? nil : section
        for other in Array(collectionTasks.keys) where other != section {
            collectionTasks.removeValue(forKey: other)?.cancel()
        }
        guard section != .all, preferencesLoaded, refreshTask == nil, hasAccess,
              force || !readyCollections.contains(section), collectionTasks[section] == nil else { return }
        let generation = refreshGeneration
        let worker = pager
        let ids = decisions.compactMap { $0.value == section.rawValue ? $0.key : nil }
        collectionTasks[section] = Task { @MainActor [weak self] in
            guard let self else { return }
            var loaded: [PhotoLibraryPage.Entry] = []
            for start in stride(from: 0, to: ids.count, by: 128) {
                let chunk = Array(ids[start..<min(start + 128, ids.count)])
                let entries = await worker.lookup(chunk, generation: generation)
                guard !Task.isCancelled, generation == refreshGeneration else { return }
                loaded.append(contentsOf: entries)
                await Task.yield()
            }
            while !Task.isCancelled {
                let revision = reviewRevision
                let reviewed = await PhotoLibraryIndex.reviewed(loaded.map(\.asset) + assets, section: section, decisions: decisions, dates: decisionDates)
                guard !Task.isCancelled, generation == refreshGeneration else { return }
                if revision != reviewRevision { continue }
                mergePage(loaded, intoQueue: false)
                if section == .kept { kept = reviewed } else { removed = reviewed }
                readyCollections.insert(section)
                collectionTasks[section] = nil
                reviewRevision += 1
                return
            }
        }
    }

    func decide(_ asset: PHAsset, section: LibrarySection) {
        let id = asset.localIdentifier
        let day = swipeMode.reviewKey(for: dayScope, captureDate: asset.creationDate).map { key in
            DayReviewUndo(key: key, wasReviewed: dayReviews[key]?.contains(id) ?? false)
        }
        let album = swipeCollectionKey.map { DayReviewUndo(key: $0, wasReviewed: albumReviews[$0]?.contains(id) ?? false) }
        lastAction = .review(id: id, decision: decisions[id], date: decisionDates[id],
                             addedAlbum: addedAlbumForReview.removeValue(forKey: id), day: day, album: album)
        if let album { albumReviews[album.key, default: []].insert(id) }
        if let day { dayReviews[day.key, default: []].insert(id) }
        decisions[asset.localIdentifier] = section.rawValue
        decisionDates[asset.localIdentifier] = Date().timeIntervalSince1970
        save(changed: [asset])
    }

    func restore(_ asset: PHAsset) {
        lastAction = nil
        decisions.removeValue(forKey: asset.localIdentifier)
        decisionDates.removeValue(forKey: asset.localIdentifier)
        if let key = swipeMode.reviewKey(for: dayScope, captureDate: asset.creationDate) { dayReviews[key]?.remove(asset.localIdentifier) }
        AlbumSwipeReviewPolicy.restore([asset.localIdentifier], in: &albumReviews)
        save(changed: [asset])
    }

    func restore(_ items: [PHAsset]) {
        lastAction = nil
        for asset in items {
            decisions.removeValue(forKey: asset.localIdentifier)
            decisionDates.removeValue(forKey: asset.localIdentifier)
            if let key = swipeMode.reviewKey(for: dayScope, captureDate: asset.creationDate) { dayReviews[key]?.remove(asset.localIdentifier) }
        }
        AlbumSwipeReviewPolicy.restore(Set(items.map(\.localIdentifier)), in: &albumReviews)
        save(changed: items)
    }

    var swipeQueueReturnScope: CollectionQueueReturnScope? {
        if let month = swipeMonth { return .month(month) }
        if let source = swipeUtility { return .utility(source) }
        return swipeAlbum.map { .album($0) }
    }

    func queueReturnIDs(in scope: CollectionQueueReturnScope) async throws -> Set<String> {
        guard preferencesLoaded, hasAccess else { throw CancellationError() }
        let albumID: String?
        let explicitIDs: [String]?
        let month: PhotoMonth?
        switch scope {
        case .library: albumID = nil; explicitIDs = nil; month = nil
        case .album(let album): albumID = album.id; explicitIDs = nil; month = nil
        case .month(let selected): albumID = nil; explicitIDs = nil; month = selected
        case .utility(let source):
            month = nil
            switch source {
            case .similarShots: await similarShots.restore()
            case .category: await utilities.restore()
            }
            albumID = nil; explicitIDs = utilitySwipeIDs(source)
        }
        return try await CollectionQueueReturnWorker().members(albumID: albumID, assetIDs: explicitIDs, month: month)
    }

    func returnAllToQueue(in scope: CollectionQueueReturnScope, expectedIDs: Set<String>? = nil) async throws -> Int {
        guard preferencesLoaded, hasAccess, !isReturningCollection else { throw CancellationError() }
        isReturningCollection = true
        defer { isReturningCollection = false }
        let current = try await queueReturnIDs(in: scope)
        let ids = CollectionQueueReturnPolicy.confirmedMembers(current, snapshot: expectedIDs)
        try Task.checkCancellation()
        guard hasAccess else { throw CancellationError() }
        guard !ids.isEmpty else { return 0 }
        let previous = (decisions, decisionDates, albumReviews, dayReviews)
        let reset = await Task.detached(priority: .userInitiated) {
            var decisions = previous.0, dates = previous.1
            var albums = previous.2, days = previous.3
            CollectionQueueReturnPolicy.restore(ids, decisions: &decisions, dates: &dates,
                albumReviews: &albums, dayReviews: &days)
            return (decisions, dates, albums, days)
        }.value
        try Task.checkCancellation()
        guard hasAccess else { throw CancellationError() }
        decisions = reset.0; decisionDates = reset.1; albumReviews = reset.2; dayReviews = reset.3
        lastAction = nil
        kept.removeAll { ids.contains($0.localIdentifier) }
        removed.removeAll { ids.contains($0.localIdentifier) }
        save(changed: [])
        refresh()
        return ids.count
    }

    func deleteReviewed(_ items: [PHAsset], from section: LibrarySection) async throws {
        // Deletion is limited to the explicitly opened review collection.
        guard section == .kept || section == .removed else {
            throw NSError(domain: "PhotoCleaner", code: 4, userInfo: [NSLocalizedDescriptionKey: L10n.text("Choose items from Kept or Recently Removed before deleting.")])
        }
        let staged = items.filter { decisions[$0.localIdentifier] == section.rawValue }
        _ = try await deleteFromLibrary(staged)
    }

    func deletedIDs(since revision: Int) -> Set<String> {
        Set(deletedIDRevisions.compactMap { $0.value > revision ? $0.key : nil })
    }

    /// All gallery delete routes use the same fresh-asset and favorite checks.
    @discardableResult
    func deleteFromLibrary(_ items: [PHAsset]) async throws -> Set<String> {
        let ids = Array(Set(items.map(\.localIdentifier)))
        let candidates = await Task.detached(priority: .userInitiated) {
            var loaded: [PHAsset] = []
            for start in stride(from: 0, to: ids.count, by: 128) {
                let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids[start..<min(start + 128, ids.count)]), options: nil)
                result.enumerateObjects { asset, _, _ in loaded.append(asset) }
            }
            return loaded
        }.value
        guard !ids.isEmpty else { return [] }
        try validatePhotoDeletion(candidates)
        if !candidates.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(candidates as NSArray)
            }
        }
        recordDeletedAssets(items)
        return Set(ids)
    }

    private func validatePhotoDeletion(_ candidates: [PHAsset]) throws {
        guard !candidates.contains(where: { $0.isFavorite || isFavorite($0) }) else {
            throw NSError(domain: "PhotoCleaner", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.text("Favorites are protected. Remove the favorite heart before deleting these items. Nothing in this selection was deleted.")])
        }
        guard candidates.allSatisfy({ $0.canPerform(.delete) }) else {
            throw NSError(domain: "PhotoCleaner", code: 31, userInfo: [NSLocalizedDescriptionKey: L10n.text("Some items can’t be deleted from this library. Nothing was deleted.")])
        }
    }

    /// Publish only after Photos commits successfully; all delete routes share cleanup.
    private func recordDeletedAssets(_ items: [PHAsset]) {
        lastAction = nil
        for asset in items {
            decisions.removeValue(forKey: asset.localIdentifier)
            decisionDates.removeValue(forKey: asset.localIdentifier)
        }
        let deleted = Set(items.map(\.localIdentifier))
        for key in Array(albumReviews.keys) { albumReviews[key]?.subtract(deleted) }
        albumMemberIDs.subtract(deleted)
        assets.removeAll { deleted.contains($0.localIdentifier) }
        excludedAssetIDs.formUnion(deleted)
        for id in deleted { assetPositions.removeValue(forKey: id) }
        save(changed: items)
        let next = deletionRevision + 1
        for id in deleted { deletedIDRevisions[id] = next }
        deletionRevision = next
    }

    func toggleFavorite(_ asset: PHAsset) async throws -> Bool {
        let current = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject
        guard let current, current.canPerform(.properties) else {
            throw NSError(domain: "PhotoCleaner", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.text("This item’s favorite status can’t be changed. Check Photos access in Settings.")])
        }
        let wasFavorite = isFavorite(current)
        let favorite = !wasFavorite
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: current).isFavorite = favorite
        }
        // PHAsset snapshots can lag behind a completed write. Publish the
        // confirmed target state so feedback, icons, and the next toggle agree.
        favoriteStates[current.localIdentifier] = favorite
        metadataRevision += 1
        lastAction = .favorite(id: current.localIdentifier, wasFavorite: wasFavorite)
        reviewRevision += 1
        return favorite
    }

    func location(for asset: PHAsset) -> CLLocation? {
        locationStates[asset.localIdentifier] ?? asset.location
    }

    func setLocation(_ location: CLLocation, for asset: PHAsset) async throws {
        guard CLLocationCoordinate2DIsValid(location.coordinate), asset.canPerform(.properties) else {
            throw NSError(domain: "PhotoCleaner", code: 11, userInfo: [NSLocalizedDescriptionKey: L10n.text("This item’s location can’t be changed. Check Photos access in Settings.")])
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).location = location
        }
        locationStates[asset.localIdentifier] = location
        metadataRevision += 1
        lastAction = nil
        reviewRevision += 1
    }

    func editableAlbums() -> [PHAssetCollection] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]
        let fetched = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options)
        var albums: [PHAssetCollection] = []
        fetched.enumerateObjects { album, _, _ in
            if album.canPerform(.addContent) { albums.append(album) }
        }
        return albums
    }

    func albums(containing asset: PHAsset) -> [PHAssetCollection] {
        let result = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        var albums: [PHAssetCollection] = []
        result.enumerateObjects { album, _, _ in albums.append(album) }
        return albums.sorted { ($0.localizedTitle ?? "") < ($1.localizedTitle ?? "") }
    }

    private nonisolated func normalizedAlbumName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    func add(_ asset: PHAsset, to album: PHAssetCollection) async throws {
        _ = try await add([asset], to: album, recordReviewUndo: true)
    }

    func add(_ assets: [PHAsset], to album: PHAssetCollection, recordReviewUndo: Bool = false) async throws -> Int {
        let id = album.localIdentifier
        let resolved = try await Task.detached(priority: .userInitiated) { () throws -> (PHAssetCollection, [PHAsset]) in
            guard let current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
                  current.assetCollectionType == .album, current.canPerform(.addContent) else {
                throw NSError(domain: "PhotoCleaner", code: 3, userInfo: [NSLocalizedDescriptionKey: L10n.text("This album can’t be edited. Choose another album.")])
            }
            let existing = PHAsset.fetchAssets(in: current, options: nil)
            var seen: Set<String> = []
            let missing = assets.filter { seen.insert($0.localIdentifier).inserted && existing.index(of: $0) == NSNotFound }
            return (current, missing)
        }.value
        let missing = resolved.1
        if !missing.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: resolved.0)?.addAssets(missing as NSArray)
            }
        }
        if recordReviewUndo {
            for asset in missing { addedAlbumForReview[asset.localIdentifier] = id }
        } else { lastAction = nil }
        await rememberAlbum(id)
        reviewRevision += 1
        if !missing.isEmpty { albumRevision += 1 }
        return missing.count
    }

    func createAlbum(named name: String, adding asset: PHAsset) async throws {
        try await createAlbum(named: name, adding: [asset], recordReviewUndo: true)
    }

    func createAlbum(named name: String, adding assets: [PHAsset], recordReviewUndo: Bool = false) async throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "PhotoCleaner", code: 7, userInfo: [NSLocalizedDescriptionKey: L10n.text("Enter an album name.")])
        }
        // Check all visible user albums, including read-only ones, immediately before creation.
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var duplicate = false
        existing.enumerateObjects { album, _, _ in
            if self.normalizedAlbumName(album.localizedTitle ?? "") == self.normalizedAlbumName(title) { duplicate = true }
        }
        guard !duplicate else {
            throw NSError(domain: "PhotoCleaner", code: 8, userInfo: [NSLocalizedDescriptionKey: L10n.text("An album named “\(title)” already exists. Choose that album or use a different name.")])
        }
        var ids: Set<String> = []
        let unique = assets.filter { ids.insert($0.localIdentifier).inserted }
        var createdID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            request.addAssets(unique as NSArray)
            createdID = request.placeholderForCreatedAssetCollection.localIdentifier
        }
        if let createdID {
            if recordReviewUndo {
                for asset in unique { addedAlbumForReview[asset.localIdentifier] = createdID }
            } else { lastAction = nil }
            await rememberAlbum(createdID)
        }
        reviewRevision += 1
        albumRevision += 1
    }

    func renameAlbum(_ album: PHAssetCollection, to name: String) async throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "PhotoCleaner", code: 7, userInfo: [NSLocalizedDescriptionKey: L10n.text("Enter an album name.")])
        }
        let id = album.localIdentifier
        let normalized = normalizedAlbumName(title)
        let current = try await Task.detached(priority: .userInitiated) { [self] () throws -> PHAssetCollection in
            guard let current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
                  current.assetCollectionType == .album, current.canPerform(.rename) else {
                throw NSError(domain: "PhotoCleaner", code: 32, userInfo: [NSLocalizedDescriptionKey: L10n.text("This album is unavailable or can’t be renamed.")])
            }
            let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            var duplicate = false
            albums.enumerateObjects { album, _, stop in
                if album.localIdentifier != id && self.normalizedAlbumName(album.localizedTitle ?? "") == normalized {
                    duplicate = true; stop.pointee = true
                }
            }
            guard !duplicate else {
                throw NSError(domain: "PhotoCleaner", code: 8, userInfo: [NSLocalizedDescriptionKey: L10n.text("An album named “\(title)” already exists. Choose a different name.")])
            }
            return current
        }.value
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: current)?.title = title
        }
        if sessionAlbumID == id { await refreshRecentAlbum() }
        lastAction = nil
        albumRevision += 1; reviewRevision += 1
    }

    func deleteAlbum(_ album: PHAssetCollection, includingPhotos: Bool = false) async throws {
        let id = album.localIdentifier
        let resolved = try await Task.detached(priority: .userInitiated) { () throws -> (PHAssetCollection, [PHAsset]) in
            guard let current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
                  current.assetCollectionType == .album, current.canPerform(.delete) else {
                throw NSError(domain: "PhotoCleaner", code: 33, userInfo: [NSLocalizedDescriptionKey: L10n.text("This album is unavailable or can’t be deleted.")])
            }
            var members: [PHAsset] = []
            if includingPhotos {
                // Fetch the entire album, including items outside the currently loaded page.
                let options = PHFetchOptions()
                options.includeHiddenAssets = true
                PHAsset.fetchAssets(in: current, options: options).enumerateObjects { asset, _, _ in
                    members.append(asset)
                }
            }
            return (current, members)
        }.value
        let (current, members) = resolved
        if includingPhotos { try validatePhotoDeletion(members) }
        // One Photos transaction: a failed photo deletion must also leave the album intact.
        try await PHPhotoLibrary.shared().performChanges {
            if includingPhotos && !members.isEmpty {
                PHAssetChangeRequest.deleteAssets(members as NSArray)
            }
            PHAssetCollectionChangeRequest.deleteAssetCollections([current] as NSArray)
        }
        if includingPhotos && !members.isEmpty { recordDeletedAssets(members) }
        if sessionAlbumID == id { sessionAlbumID = nil; recentAlbum = nil }
        lastAction = nil
        albumRevision += 1; reviewRevision += 1
    }

    func remove(_ asset: PHAsset, from album: PHAssetCollection) async throws {
        _ = try await remove([asset], from: album)
    }

    func remove(_ assets: [PHAsset], from album: PHAssetCollection) async throws -> Int {
        let id = album.localIdentifier
        let selectedIDs = Array(Set(assets.map(\.localIdentifier)))
        let resolved = try await Task.detached(priority: .userInitiated) { () throws -> (PHAssetCollection, [PHAsset]) in
            guard let current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
                  current.assetCollectionType == .album, current.canPerform(.removeContent) else {
                throw NSError(domain: "PhotoCleaner", code: 9, userInfo: [NSLocalizedDescriptionKey: L10n.text("This album is unavailable or read-only. Its items were not changed.")])
            }
            let members = PHAsset.fetchAssets(in: current, options: nil)
            var present: [PHAsset] = []
            for start in stride(from: 0, to: selectedIDs.count, by: 128) {
                let selected = PHAsset.fetchAssets(withLocalIdentifiers: Array(selectedIDs[start..<min(start + 128, selectedIDs.count)]), options: nil)
                selected.enumerateObjects { asset, _, _ in
                    if members.index(of: asset) != NSNotFound { present.append(asset) }
                }
            }
            return (current, present)
        }.value
        if !resolved.1.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: resolved.0)?.removeAssets(resolved.1 as NSArray)
            }
        }
        lastAction = nil
        reviewRevision += 1
        if !resolved.1.isEmpty { albumRevision += 1 }
        return resolved.1.count
    }

    func undoPreviousAction() async throws -> Bool {
        guard let action = lastAction else { return false }
        switch action {
        case let .review(id, decision, date, albumID, day, album):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
                throw NSError(domain: "PhotoCleaner", code: 5, userInfo: [NSLocalizedDescriptionKey: L10n.text("This item is no longer available in your photo library.")])
            }
            if let albumID, let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject {
                guard album.canPerform(.removeContent) else {
                    throw NSError(domain: "PhotoCleaner", code: 6, userInfo: [NSLocalizedDescriptionKey: L10n.text("This album can no longer be edited. The previous action was kept.")])
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCollectionChangeRequest(for: album)?.removeAssets([asset] as NSArray)
                }
            }
            decisions[id] = decision
            decisionDates[id] = date
            if let day {
                if day.wasReviewed { dayReviews[day.key, default: []].insert(id) }
                else { dayReviews[day.key]?.remove(id) }
            }
            if let album {
                if album.wasReviewed { albumReviews[album.key, default: []].insert(id) }
                else { albumReviews[album.key]?.remove(id) }
            }
            lastAction = nil
            save(changed: [asset])
        case let .favorite(id, wasFavorite):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
                throw NSError(domain: "PhotoCleaner", code: 5, userInfo: [NSLocalizedDescriptionKey: L10n.text("This item is no longer available in your photo library.")])
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).isFavorite = wasFavorite
            }
            favoriteStates[id] = wasFavorite
            metadataRevision += 1
            lastAction = nil
            reviewRevision += 1
        }
        return true
    }

    func refreshRecentAlbum() async {
        guard hasAccess, let id = sessionAlbumID else { recentAlbum = nil; return }
        let album = await Task.detached(priority: .userInitiated) {
            let fetched = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
            return fetched?.canPerform(.addContent) == true ? fetched : nil
        }.value
        guard hasAccess, sessionAlbumID == id else { return }
        recentAlbum = album
        if album == nil { sessionAlbumID = nil }
    }

    private func rememberAlbum(_ id: String) async {
        sessionAlbumID = id
        await refreshRecentAlbum()
    }

    private func comesBefore(_ lhs: PHAsset, _ rhs: PHAsset) -> Bool {
        let l = decisionDates[lhs.localIdentifier] ?? 0, r = decisionDates[rhs.localIdentifier] ?? 0
        if l != r { return l > r }
        let ld = lhs.creationDate ?? .distantPast, rd = rhs.creationDate ?? .distantPast
        if ld != rd { return ld > rd }
        return lhs.localIdentifier < rhs.localIdentifier
    }

    private func inserting(_ asset: PHAsset, into list: inout [PHAsset]) {
        var lower = 0, upper = list.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if comesBefore(asset, list[middle]) { upper = middle }
            else { lower = middle + 1 }
        }
        list.insert(asset, at: lower)
    }

    private func save(changed: [PHAsset]) {
        let changedIDs = Set(changed.map(\.localIdentifier))
        var updatedPending = pending
        if changedIDs.count == 1, let first = updatedPending.first, changedIDs.contains(first.localIdentifier) {
            updatedPending.removeFirst()
        } else {
            updatedPending.removeAll { changedIDs.contains($0.localIdentifier) }
        }
        var updatedKept = kept.filter { !changedIDs.contains($0.localIdentifier) }
        var updatedRemoved = removed.filter { !changedIDs.contains($0.localIdentifier) }
        var seen: Set<String> = []
        for asset in changed where seen.insert(asset.localIdentifier).inserted {
            switch decisions[asset.localIdentifier] {
            case LibrarySection.kept.rawValue: inserting(asset, into: &updatedKept)
            case LibrarySection.removed.rawValue: inserting(asset, into: &updatedRemoved)
            default: break
            }
            if needsReview(asset), let position = assetPositions[asset.localIdentifier] {
                var lower = 0, upper = updatedPending.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if position < (assetPositions[updatedPending[middle].localIdentifier] ?? Int.max) { upper = middle }
                    else { lower = middle + 1 }
                }
                updatedPending.insert(asset, at: lower)
            }
        }
        pending = updatedPending
        kept = updatedKept; removed = updatedRemoved
        let savedDecisions = decisions, savedDates = decisionDates
        let decisionKey = storageKey, dateKey = datesKey, annualKey = dayReviewsKey
        let savedDays = dayReviews
        let savedAlbums = albumReviews, albumsKey = albumReviewsKey
        persistenceQueue.async {
            UserDefaults.standard.set(savedDecisions, forKey: decisionKey)
            UserDefaults.standard.set(savedDates, forKey: dateKey)
            UserDefaults.standard.set(savedDays.mapValues { Array($0) }, forKey: annualKey)
            UserDefaults.standard.set(savedAlbums.mapValues { Array($0) }, forKey: albumsKey)
        }
        reviewRevision += 1
        ensureQueueBuffer()
    }

    func flushPendingWrites() { persistenceQueue.sync {} }
}

private struct SwipeModesSheet: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let selected: SwipeReviewMode
    let choose: (SwipeReviewMode) -> Void
    let chooseAlbum: (BrowsableAlbum) -> Void
    let chooseUtility: (SwipeUtilitySource) -> Void
    let chooseMonth: (PhotoMonth) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 140), spacing: 12)]
    }

    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(L10n.text("Choose what to review. Your swipe actions stay the same."))
                        .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(SwipeModeGroup.allCases) { group in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.key(group.rawValue)).font(.title3.weight(.semibold))
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(group.modes) { mode in modeTile(mode) }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("Albums")).font(.title3.weight(.semibold))
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(SwipeAlbumCategory.allCases) { category in categoryTile(category) }
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle(L10n.text("Swipe Modes")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func modeTile(_ mode: SwipeReviewMode) -> some View {
        let active = library.swipeCollectionKey == nil && mode == selected
        return Button { choose(mode) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: mode.symbol).font(.title2).foregroundStyle(.mint)
                    Spacer(minLength: 0)
                    if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.key(mode.rawValue)).font(.headline).foregroundStyle(.primary)
                    Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 144, alignment: .topLeading)
            .background(active ? Color.mint.opacity(0.12) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(active ? Color.mint.opacity(0.65) : Color.white.opacity(0.08), lineWidth: active ? 1.5 : 1) }
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
    private func categorySelected(_ category: SwipeAlbumCategory) -> Bool {
        switch category {
        case .albums: return library.swipeAlbum?.collection.assetCollectionType == .album
        case .fromPhotos: return library.swipeAlbum?.collection.assetCollectionType == .smartAlbum
        case .smart: return library.swipeUtility?.isSmart == true
        case .utilities: return library.swipeUtility?.isSmart == false
        case .months: return library.swipeMonth != nil
        }
    }
    private func categoryDetail(_ category: SwipeAlbumCategory) -> String {
        switch category {
        case .albums: return L10n.text("Your albums in Apple Photos.")
        case .fromPhotos: return L10n.text("Collections organized by Photos.")
        case .smart: return L10n.text("People, pets, places and more.")
        case .utilities: return L10n.text("Similar shots, documents and more.")
        case .months: return L10n.text("Every month, across the years.")
        }
    }
    private func categoryTile(_ category: SwipeAlbumCategory) -> some View {
        let active = categorySelected(category)
        return NavigationLink {
            if category == .months { MonthCollectionsList(library: library, choose: chooseMonth) }
            else { SwipeAlbumPicker(library: library, category: category, choose: chooseAlbum, chooseUtility: chooseUtility) }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: category.symbol).font(.title2).foregroundStyle(.mint)
                    Spacer(minLength: 0)
                    if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.key(category.rawValue)).font(.headline).foregroundStyle(.primary)
                    Text(categoryDetail(category)).font(.caption).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 144, alignment: .topLeading)
            .background(active ? Color.mint.opacity(0.12) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(active ? Color.mint.opacity(0.65) : Color.white.opacity(0.08), lineWidth: active ? 1.5 : 1) }
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

}

/// Read-only source chooser: choosing an album changes only the review query.
private struct SwipeAlbumPicker: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let category: SwipeAlbumCategory
    let choose: (BrowsableAlbum) -> Void
    let chooseUtility: (SwipeUtilitySource) -> Void
    @State private var groups = AlbumGroups()
    @State private var loaded = false
    @State private var search = ""
    @State private var coverRevision = UUID()

    private func matches(_ albums: [BrowsableAlbum]) -> [BrowsableAlbum] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? albums : albums.filter { $0.title.localizedStandardContains(query) }
    }

    private var usesIndex: Bool { category == .utilities || category == .smart }
    private var utilitySources: [SwipeUtilitySource] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return SwipeUtilitySource.all.filter {
            $0.isSmart == (category == .smart) && (query.isEmpty || L10n.key($0.title).localizedStandardContains(query))
        }
    }

    var body: some View {
        let _ = appLanguageLocale
        List {
            if loaded {
                Section { Text(L10n.text("Progress is saved for each collection. Recently Removed items stay out of review."))
                    .font(.footnote).foregroundStyle(.secondary) }
                if category == .albums { albumSection(L10n.text("Albums"), albums: matches(groups.user)) }
                if category == .fromPhotos { albumSection(L10n.text("From Photos"), albums: matches(groups.system)) }
            }
            if usesIndex && !utilitySources.isEmpty {
                Section(L10n.key(category.rawValue)) {
                    ForEach(utilitySources) { source in
                        Button { chooseUtility(source) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: source.symbol).font(.title2).foregroundStyle(.mint)
                                    .frame(width: 56, height: 56)
                                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                                Text(L10n.key(source.title)).foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if library.swipeUtility == source {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                                }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(!library.hasAccess)
                        .accessibilityAddTraits(library.swipeUtility == source ? .isSelected : [])
                    }
                }
            }
        }
        .overlay {
            if !loaded && !usesIndex { ProgressView(L10n.text("Loading albums…")) }
            else if (usesIndex && utilitySources.isEmpty) ||
                (loaded && category == .albums && matches(groups.user).isEmpty) ||
                (loaded && category == .fromPhotos && matches(groups.system).isEmpty) {
                ContentUnavailableView(L10n.text("No matching items"), systemImage: category.symbol)
            }
        }
        .navigationTitle(L10n.key(category.rawValue)).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L10n.key(category.rawValue))
        .scrollContentBackground(.hidden)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .task(id: "\(library.albumRevision)-\(library.libraryChangeRevision)-\(library.authorization.rawValue)") {
            guard library.hasAccess else { groups = AlbumGroups(); loaded = true; return }
            if usesIndex { loaded = true; return }
            let fetched = await Task.detached(priority: .userInitiated) { AlbumGroups.fetch() }.value
            guard !Task.isCancelled, library.hasAccess else { return }
            groups = fetched; coverRevision = UUID(); loaded = true
        }
    }

    @ViewBuilder private func albumSection(_ title: String, albums: [BrowsableAlbum]) -> some View {
        if !albums.isEmpty {
            Section(title) {
                ForEach(albums) { album in
                    Button { choose(album) } label: {
                        HStack(spacing: 14) {
                            AlbumCover(album: album, revision: coverRevision)
                                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12))
                            Text(album.title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if library.swipeAlbum?.id == album.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                            }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!library.hasAccess)
                    .accessibilityAddTraits(library.swipeAlbum?.id == album.id ? .isSelected : [])
                }
            }
        }
    }
}

/// Two persistent children: the card and its hints. Measure the translated
/// hints before allocating card height, so large text never steals card space.
private struct SwipeStageLayout: Layout {
    var compact: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 520, height: 520))
        return CGSize(width: size.width.isFinite ? max(1, size.width) : 520,
                      height: size.height.isFinite ? max(1, size.height) : 520)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let gap: CGFloat = compact ? 24 : 14
        let cardWidth = min(compact ? bounds.width * 0.62 : bounds.width, 520)
        let hintWidth = compact ? max(1, bounds.width - cardWidth - gap) : min(bounds.width, 520)
        let hints = subviews[1].sizeThatFits(ProposedViewSize(width: hintWidth, height: nil))
        let cardHeight = compact ? max(1, bounds.height - 16) : min(cardWidth * 1.4, max(1, bounds.height - hints.height - gap - 16))
        if compact {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: cardWidth, height: cardHeight))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                              proposal: ProposedViewSize(width: hintWidth, height: hints.height))
        } else {
            let top = bounds.midY - (cardHeight + gap + hints.height) / 2
            subviews[0].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                              proposal: ProposedViewSize(width: cardWidth, height: cardHeight))
            subviews[1].place(at: CGPoint(x: bounds.midX, y: top + cardHeight + gap), anchor: .top,
                              proposal: ProposedViewSize(width: hintWidth, height: hints.height))
        }
    }
}

struct ContentView: View {
    @Environment(\.locale) private var appLanguageLocale
    @EnvironmentObject private var reminders: RewindReminderModel
    @State private var collectionNavigationID = UUID()
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(AppLanguage.preferenceKey) private var appLanguage = AppLanguage.system.rawValue
    @StateObject private var library = PhotoLibrary()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var section: LibrarySection = .all
    @State private var appTab: AppTab = .swipe
    @AppStorage(AppPreferences.confirmQueueReturn) private var askBeforeQueueReturn = true
    @AppStorage(AppPreferences.confirmAlbumAdd) private var askBeforeAlbumAdd = true
    @State private var offset: CGSize = .zero
    @State private var isDismissing = false
    @State private var playing: MediaSelection?
    @StateObject private var similarViewer = SimilarShotViewer()
    @State private var inspected: MediaSelection?
    @State private var inspectedSection: LibrarySection = .kept
    @State private var viewedID: String?
    @StateObject private var photoSlots = PhotoSlotFrames()
    @StateObject private var swipeSharing = MediaSharePreparation()
    @State private var albumTarget: MediaSelection?
    @State private var mainInfoTarget: MediaSelection?
    @State private var heartFeedback: HeartFeedback?
    @State private var isUpdatingFavorite = false
    @State private var isUndoing = false
    @State private var isSavingAlbum = false
    @State private var albumNotice: String?
    @State private var cardZoom = PhotoZoom()
    @State private var cardPinching = false
    @State private var cardPinchEnded = Date.distantPast
    @State private var photoActionError: String?
    @State private var wasBackgrounded = false
    @State private var dayChangeRevision = 0
    @State private var appliedLibraryRevision = 0
    @State private var appliedDayRevision = 0
    @State private var similarEnvironmentRevision = 0
    @State private var showingSwipeModes = false
    @State private var isAwaitingQueueReturn = false
    @State private var showingSettings = false

    private var progress: CGFloat { min(abs(offset.width) / 180, 1) }
    private var removing: Bool { offset.width < 0 }

    var body: some View {
        let _ = appLanguageLocale
        GeometryReader { window in
            appTabs
                .environmentObject(similarViewer)
                .disabled(swipeSharing.isPreparing || library.isReturningCollection || isAwaitingQueueReturn)
                .allowsHitTesting(!library.isReturningCollection && !isAwaitingQueueReturn)
                .frame(width: window.size.width, height: window.size.height)
                .overlay {
                    if library.isReturningCollection {
                        ZStack {
                            Color.black.opacity(0.18).ignoresSafeArea()
                            ProgressView(L10n.text("Returning photos…"))
                                .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                        }
                    }
                }
                .accessibilityHidden(inspected != nil || similarViewer.session != nil)
                .allowsHitTesting(inspected == nil && similarViewer.session == nil)
                .overlay(alignment: .topLeading) { photoViewer(in: window) }
        }
        .preferredColorScheme(.dark)
        .task {
            LaunchDiagnostics.mark("Content task started")
            library.refresh(synchronizeEdits: true)
        }
        .task(id: "similar-\(scenePhase)-\(library.hasLoadedSnapshot)-\(library.authorization.rawValue)-\(library.libraryChangeRevision)-\(similarEnvironmentRevision)") {
            guard scenePhase == .active, library.hasAccess, library.hasLoadedSnapshot else { return }
            guard !Task.isCancelled else { return }
            await UtilityBackgroundWork.enterForeground()
            await UtilityBackgroundWork.restoreCollections()
            do {
                await Task.yield()
                while isDismissing || isSavingAlbum || isUpdatingFavorite || cardPinching || offset != .zero || playing != nil || inspected != nil || similarViewer.session != nil {
                    try await Task.sleep(for: .seconds(1))
                }
                try Task.checkCancellation()
            } catch { return }
            await UtilityBackgroundWork.prepareUntilFinished()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            library.similarShots.pause(); library.utilities.pause(); similarEnvironmentRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: DispatchQueue.main)) { _ in
            library.similarShots.pause(); library.utilities.pause(); similarEnvironmentRevision += 1
        }
        .onChange(of: library.libraryChangeRevision) { _, _ in
            library.similarShots.invalidate(); library.utilities.invalidate()
        }
        .onChange(of: library.deletionRevision) { old, _ in
            let ids = library.deletedIDs(since: old)
            library.similarShots.remove(ids); library.utilities.remove(ids)
        }
        .onChange(of: library.authorization) { _, _ in
            library.similarShots.clear(); library.utilities.pause(invalidate: true); library.months.clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: UtilityActivity.viewed).receive(on: DispatchQueue.main)) { event in
            guard library.hasAccess, let ids = event.userInfo?["ids"] as? [String] else { return }
            library.utilities.activity(.recentlyViewed, ids: ids)
        }
        .onReceive(NotificationCenter.default.publisher(for: UtilityActivity.shared).receive(on: DispatchQueue.main)) { event in
            guard library.hasAccess, let ids = event.userInfo?["ids"] as? [String] else { return }
            library.utilities.activity(.recentlyShared, ids: ids)
        }
        .onReceive(library.utilities.$revision) { _ in
            guard let source = library.swipeUtility, case .category = source else { return }
            if Set(library.utilitySwipeIDs(source)) != library.swipeUtilitySnapshot { dayChangeRevision += 1 }
        }
        .onReceive(library.similarShots.$groups) { groups in
            guard library.swipeUtility == .similarShots else { return }
            let ids = Set(groups.flatMap { $0.assets.map(\.localIdentifier) })
            if ids != library.swipeUtilitySnapshot { dayChangeRevision += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            dayChangeRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            dayChangeRevision += 1
        }
        .task(id: "\(library.libraryChangeRevision)-\(dayChangeRevision)-\(scenePhase)") {
            guard scenePhase == .active, library.hasAccess,
                  library.libraryChangeRevision != appliedLibraryRevision || dayChangeRevision != appliedDayRevision else { return }
            do {
                // Coalesce bursts from a single Photos edit in every source, including All Photos.
                try await Task.sleep(for: .milliseconds(80))
                while library.isReturningCollection || isAwaitingQueueReturn || isDismissing || isSavingAlbum || isUpdatingFavorite || isUndoing || cardPinching || offset != .zero ||
                      albumTarget != nil || mainInfoTarget != nil || playing != nil || showingSwipeModes || showingSettings || swipeSharing.isPreparing || swipeSharing.payload != nil {
                    try await Task.sleep(for: .milliseconds(80))
                }
            } catch { return }
            guard !Task.isCancelled, scenePhase == .active,
                  library.libraryChangeRevision != appliedLibraryRevision || dayChangeRevision != appliedDayRevision else { return }
            synchronizePhotos()
        }
        .task(id: "reminder-\(reminders.pendingOpen?.id.uuidString ?? "none")-\(scenePhase)-\(library.hasLoadedSnapshot)-\(library.hasAccess)") {
            guard let request = reminders.pendingOpen, scenePhase == .active else { return }
            guard library.hasAccess, library.hasLoadedSnapshot else { appTab = .swipe; return }
            do {
                while isAwaitingQueueReturn || library.isReturningCollection || isDismissing || isSavingAlbum || isUpdatingFavorite || isUndoing || cardPinching || swipeSharing.isPreparing || swipeSharing.payload != nil {
                    try await Task.sleep(for: .milliseconds(200))
                }
                try Task.checkCancellation()
            } catch { return }
            showingSettings = false; showingSwipeModes = false; albumTarget = nil; mainInfoTarget = nil
            playing = nil; inspected = nil; similarViewer.close(); viewedID = nil; collectionNavigationID = UUID()
            appTab = .swipe; switchSection(.all)
            offset = .zero; cardZoom = PhotoZoom(); heartFeedback = nil
            library.chooseSwipeMode(request.route.mode)
            reminders.consume(request.id)
        }
        .onChange(of: appTab) { _, tab in
            if tab == .swipe {
                switchSection(.all)
                if let asset = library.pending.first { UtilityActivity.recordView(asset) }
                if library.swipeCollectionKey != nil || library.swipeMode.usesDateScope { dayChangeRevision += 1 }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                library.months.pause()
                UtilityBackgroundWork.leaveApp()

                wasBackgrounded = true
                library.flushPendingWrites()
            } else if phase == .active && wasBackgrounded {
                wasBackgrounded = false
                synchronizePhotos()
            }
        }
        .background(ShakeUndoReceiver(enabled: !library.isReturningCollection && !isAwaitingQueueReturn && appTab == .swipe && section == .all && inspected == nil && albumTarget == nil && mainInfoTarget == nil && playing == nil && !showingSwipeModes && !showingSettings && !swipeSharing.isPreparing && swipeSharing.payload == nil && !isDismissing && !isUpdatingFavorite && !isSavingAlbum && !isUndoing && scenePhase == .active) {
            undoPreviousAction()
        })
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                settingsContent
                    .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
                    .navigationTitle(L10n.text("Settings")).navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showingSettings = false } } }
            }
            .presentationDetents([.large])
            .preferredColorScheme(.dark)
        }
    }

    private func synchronizePhotos() {
        appliedLibraryRevision = library.libraryChangeRevision
        appliedDayRevision = dayChangeRevision
        library.refresh(synchronizeEdits: true)
    }

    private var mainContent: some View {
        VStack(spacing: verticalSizeClass == .compact ? 6 : 12) {
            header
            if library.hasAccess {
                if library.authorization == .limited { limitedAccessNotice }
                if section == .all { swipeArea }
                else if !library.collectionReady(section) {
                    ProgressView(L10n.text("Loading your collection…")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { collection(for: section) }
            } else {
                permissionView
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, verticalSizeClass == .compact ? 4 : 12)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) {
            if let albumNotice {
                Label(albumNotice, systemImage: "checkmark")
                    .font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .padding(12).background(.regularMaterial, in: Capsule())
                    .padding(.horizontal, 32).padding(.top, 72)
                    .allowsHitTesting(false)
            }
        }
        .task(id: albumNotice) {
            guard albumNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            albumNotice = nil
        }
        .onChange(of: library.pending.first?.localIdentifier, initial: true) { _, _ in
            cardZoom = PhotoZoom()
            if appTab == .swipe, scenePhase == .active, inspected == nil, let asset = library.pending.first { UtilityActivity.recordView(asset) }
        }
        .onChange(of: cardPinching) { _, active in
            guard !active else { return }
            cardPinchEnded = Date()
            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86)) {
                cardZoom = PhotoZoom()
            }
        }
        .alert(L10n.text("Couldn’t Complete Action"), isPresented: Binding(
            get: { photoActionError != nil || swipeSharing.error != nil },
            set: { if !$0 { photoActionError = nil; swipeSharing.error = nil } }
        )) {
            Button(L10n.text("OK"), role: .cancel) { photoActionError = nil; swipeSharing.error = nil }
        } message: { Text(photoActionError ?? swipeSharing.error ?? L10n.text("Please try again.")) }
        .sheet(item: $swipeSharing.payload, onDismiss: { swipeSharing.cleanUp() }) { payload in
            SystemMediaShare(urls: payload.urls, assetIDs: payload.assetIDs) { swipeSharing.payload = nil }
        }
        .sheet(isPresented: $showingSwipeModes) {
            SwipeModesSheet(library: library, selected: library.swipeMode, choose: { mode in
                showingSwipeModes = false
                guard mode != library.swipeMode || library.swipeCollectionKey != nil else { return }
                offset = .zero; cardZoom = PhotoZoom(); heartFeedback = nil
                library.chooseSwipeMode(mode)
            }, chooseAlbum: { album in
                showingSwipeModes = false
                offset = .zero; cardZoom = PhotoZoom(); heartFeedback = nil
                library.chooseSwipeAlbum(album)
            }, chooseUtility: { source in
                showingSwipeModes = false
                offset = .zero; cardZoom = PhotoZoom(); heartFeedback = nil
                library.chooseSwipeUtility(source)
            }, chooseMonth: { month in
                showingSwipeModes = false
                offset = .zero; cardZoom = PhotoZoom(); heartFeedback = nil
                library.chooseSwipeMonth(month)
            })
        }
        .fullScreenCover(item: $playing) { selection in VideoPlayback(asset: selection.asset) }
        .sheet(item: $mainInfoTarget) { PhotoInformation(library: library, asset: $0.asset) }
        .sheet(item: $albumTarget) { selection in
            AlbumPicker(library: library, asset: selection.asset)
        }
    }

    private func switchSection(_ destination: LibrarySection) {
        guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            section = destination
            offset = .zero
            library.prepareCollection(destination)
        }
    }

    private var canChooseSwipeMode: Bool {
        library.hasAccess && library.hasLoadedSnapshot && !isDismissing && !isSavingAlbum &&
        !isUpdatingFavorite && !isUndoing && !cardPinching && !showingSettings && !swipeSharing.isPreparing && swipeSharing.payload == nil && offset == .zero
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            swipeHeaderControls
            if let asset = library.pending.first {
                SwipeCaptureDate(date: asset.creationDate, scope: library.dayScope, week: library.swipeMode == .weekAgo)
                    .equatable()
            } else if library.swipeMode == .weekAgo {
                Text(library.dayScope.previousWeekLabel).font(.caption).foregroundStyle(.secondary)
            } else if library.swipeMode == .onThisDay {
                Text(library.dayScope.displayDate).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
    }

    private var swipeHeaderControls: some View {
        HStack(spacing: 12) {
            TabPageTitle(title: L10n.text("Swipe"))
            Spacer(minLength: 0)
            Button { showingSwipeModes = true } label: {
                HStack(spacing: 6) {
                    Text(library.swipeSourceTitle).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: library.swipeCollectionKey == nil ? nil : 140)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).frame(minHeight: 44)
                .modifier(FloatingTabGlass(interactive: true))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!canChooseSwipeMode)
            .accessibilityLabel(L10n.text("Swipe mode, \(library.swipeSourceTitle)"))
            .accessibilityHint(L10n.text("Choose how to review your photos"))
            collectionMenu
        }
    }

    private var collectionMenu: some View {
        AppOptionsMenu(openSettings: { showingSettings = true }, undo: { undoPreviousAction() },
            canUndo: library.canUndo && !isUndoing && !isDismissing && !isUpdatingFavorite && !isSavingAlbum && !swipeSharing.isPreparing)
            .disabled(isDismissing || isSavingAlbum)
    }

    private var limitedAccessNotice: some View {
        HStack {
            Text(L10n.text("Showing selected photos and videos")).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(L10n.text("Manage")) { openSettings() }.font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
    }

    private var permissionView: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
                    Spacer()
                    Image(systemName: "photo.stack").font(.system(size: 54, weight: .light)).foregroundStyle(.mint)
                    Text(L10n.text("A little space for your memories.")).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                    Text(L10n.text("Allow access to your photos and videos to start sorting. Choose All Photos for your whole library. Swiping never deletes an original from your iPhone."))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if library.authorization == .notDetermined {
                        Button(L10n.text("Choose Photo Access")) { Task { await library.requestAccess() } }
                            .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                    } else {
                        Button(L10n.text("Open Settings")) { openSettings() }.buttonStyle(.bordered)
                    }
                    Spacer()
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private var swipeHints: some View {
        VStack(spacing: 5) {
            Text(L10n.text("← remove · keep → · ↓ albums · ↑ repeat"))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Label(L10n.text("double-tap to favorite"), systemImage: "heart")
                    Text(L10n.text("· shake to undo"))
                }
                VStack(spacing: 4) {
                    Label(L10n.text("double-tap to favorite"), systemImage: "heart")
                    Text(L10n.text("shake to undo"))
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var swipeArea: some View {
        GeometryReader { geometry in
            let compact = verticalSizeClass == .compact
            VStack(spacing: 0) {
                if !library.pending.isEmpty {
                    SwipeStageLayout(compact: compact) {
                        GeometryReader { card in
                            deck(size: card.size)
                        }
                        swipeHints
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: compact)
                } else if library.isLoading {
                    ProgressView(L10n.text("Loading photos…")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if library.swipeCollectionKey != nil {
                    SwipeCollectionPlaceholder(library: library, index: library.utilities,
                        isAwaitingQueueReturn: $isAwaitingQueueReturn) { showingSwipeModes = true }
                } else if library.swipeMode == .weekAgo {
                    ContentUnavailableView {
                        Label(library.libraryHasMedia ? L10n.text("Week Rewind complete") : L10n.text("No photos from this week"),
                              systemImage: library.libraryHasMedia ? "checkmark.circle" : "calendar")
                    } description: {
                        Text(L10n.text("\(library.dayScope.previousWeekLabel). Today is excluded. New matching photos and videos will be available to review when added."))
                    } actions: {
                        Button(L10n.text("Check Again")) { library.chooseSwipeMode(.weekAgo) }
                    }
                } else if library.swipeMode == .onThisDay {
                    ContentUnavailableView {
                        Label(library.libraryHasMedia ? L10n.text("All done for today") : L10n.text("No memories today"),
                              systemImage: library.libraryHasMedia ? "checkmark.circle" : "calendar")
                    } description: {
                        Text(L10n.text("Photos and videos taken on \(library.dayScope.displayDate) across all years appear here. New matching items will appear when added, and you can review them again next year."))
                    } actions: {
                        Button(L10n.text("Check Again")) { library.chooseSwipeMode(.onThisDay) }
                    }
                } else if library.swipeMode != .all {
                    ContentUnavailableView {
                        Label(library.libraryHasMedia ? L10n.text("All caught up") : L10n.text("No matching items"), systemImage: library.swipeMode.symbol)
                    } description: {
                        Text(library.libraryHasMedia ? L10n.text("You’ve reviewed the items in this mode. Your kept and removed items are in Collection → Library.") : L10n.text("New items that match this mode will appear here when available in your library."))
                    } actions: {
                        Button(L10n.text("Check Again")) { library.chooseSwipeMode(library.swipeMode) }
                    }
                } else {
                    ContentUnavailableView(library.libraryHasMedia ? L10n.text("All caught up") : L10n.text("No photos yet"), systemImage: "checkmark.circle", description: Text(L10n.text("Your kept and removed items are in Collection → Library. New photos will appear here.")))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func deck(size: CGSize) -> some View {
        let visible = Array(library.pending.prefix(3))
        return ZStack {
            ForEach(Array(visible.reversed()), id: \.localIdentifier) { asset in
                let depth = visible.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) ?? 0
                mediaCard(asset: asset, depth: depth, size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "swipeDeck")
        .accessibilityElement(children: .contain)
    }

    private var swipeCardInteractive: Bool {
        !isDismissing && !isSavingAlbum && !swipeSharing.isPreparing && swipeSharing.payload == nil
    }

    private var swipeCardPinchEnabled: Bool {
        swipeCardInteractive && inspected == nil && !isUpdatingFavorite &&
        !showingSwipeModes && !showingSettings && albumTarget == nil &&
        mainInfoTarget == nil && playing == nil
    }

    private func swipeCardContent(asset: PHAsset, front: Bool, size: CGSize) -> MediaCard {
        MediaCard(
            asset: asset,
            size: size,
            zoom: front ? cardZoom : PhotoZoom(),
            favorite: library.isFavorite(asset),
            livePlaybackEnabled: front && swipeCardPinchEnabled && !cardPinching,
            favoriteTap: { toggleFavorite(asset) },
            play: { playing = MediaSelection(asset: asset) }
        )
    }

    private func swipeCardControls(asset: PHAsset, front: Bool, size: CGSize) -> some View {
        swipeCardContent(asset: asset, front: front, size: size)
            .overlay(alignment: removing ? .topTrailing : .topLeading) {
                if front && abs(offset.width) >= abs(offset.height) {
                    decisionBadge.opacity(Double(progress))
                        .padding(20)
                        // Leave room for the favorite marker at the top edge.
                        .padding(.trailing, removing && library.isFavorite(asset) ? 48 : 0)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if front {
                    HStack(spacing: 10) {
                        Button { openAlbums(for: asset) } label: {
                            Image(systemName: "rectangle.stack").frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Add to Album"))
                        Button {
                            guard canChooseSwipeMode else { return }
                            swipeSharing.prepare([asset])
                        } label: {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Share photo or video"))
                    }
                    .buttonStyle(.plain).font(.system(size: 17, weight: .medium))
                    .padding(5).background(.ultraThinMaterial, in: Capsule()).padding(16)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if front {
                    PhotoInfoButton { mainInfoTarget = MediaSelection(asset: asset) }
                        .padding(16)
                        .disabled(isDismissing || isSavingAlbum || isUpdatingFavorite)
                }
            }
    }

    private var swipeAlbumPrompt: String {
        guard let album = library.recentAlbum else { return L10n.text("Choose Album") }
        let name = album.localizedTitle ?? L10n.text("Album")
        return L10n.text("Add to \(name)")
    }

    private func swipeCardFeedback(asset: PHAsset, front: Bool, size: CGSize) -> some View {
        swipeCardControls(asset: asset, front: front, size: size)
            .overlay(alignment: .top) {
                if front && offset.height > abs(offset.width) {
                    Label(L10n.text("Album"), systemImage: "rectangle.stack.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(12).background(.regularMaterial, in: Capsule())
                        .padding(.top, 20)
                        .opacity(Double(min(offset.height / 64, 1)))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if front && -offset.height > abs(offset.width) {
                    Label(swipeAlbumPrompt, systemImage: "rectangle.stack.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .padding(12).frame(maxWidth: min(size.width - 48, 280))
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 72)
                        .opacity(Double(min(-offset.height / 64, 1)))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if front && isSavingAlbum { ProgressView(L10n.text("Adding to album…")).padding(18).background(.regularMaterial, in: Capsule()) }
            }
            .overlay {
                if front && swipeSharing.isPreparing { ProgressView(L10n.text("Preparing to share…")).padding(18).background(.regularMaterial, in: Capsule()) }
            }
            .overlay {
                if front, let heartFeedback {
                    HeartCelebration(favorite: heartFeedback.favorite)
                        .id(heartFeedback.id)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private func handleCardPinch(_ motion: PinchMotionSurface.Motion, size: CGSize) {
        if motion.ended {
            cardPinching = false
            return
        }
        cardPinching = true
        offset = .zero
        cardZoom.magnify(motion.scale, anchor: motion.anchor, in: size, translation: motion.translation)
    }

    private func swipeCardGestures(asset: PHAsset, depth: Int, size: CGSize) -> some View {
        let front = depth == 0
        let scale: CGFloat = front ? 1 : 1 - CGFloat(depth) * 0.035 + progress * 0.035
        let lift: CGFloat = front ? 0 : CGFloat(depth) * 10 - progress * 10
        let angle: Double = front && !reduceMotion ? Double(offset.width / 45) : 0
        return swipeCardFeedback(asset: asset, front: front, size: size)
            .scaleEffect(scale)
            .offset(y: lift)
            .offset(front ? offset : .zero)
            .rotationEffect(.degrees(angle))
            .zIndex(Double(3 - depth))
            .allowsHitTesting(front && swipeCardInteractive)
            .accessibilityHidden(!front)
            .contentShape(RoundedRectangle(cornerRadius: 28))
            .highPriorityGesture(swipeGesture(for: asset, size: size))
            .overlay {
                PinchMotionSurface(active: front && swipeCardPinchEnabled) { motion in
                    handleCardPinch(motion, size: size)
                }
            }
    }

    private func mediaCard(asset: PHAsset, depth: Int, size: CGSize) -> some View {
        swipeCardGestures(asset: asset, depth: depth, size: size)
            .accessibilityAction(named: Text(L10n.text("Reset zoom"))) { withAnimation { cardZoom = PhotoZoom() } }
            .accessibilityAction(named: Text(library.isFavorite(asset) ? L10n.text("Remove from Favorites") : L10n.text("Add to Favorites"))) { toggleFavorite(asset) }
            .accessibilityAction(named: Text(L10n.text("Share"))) { if canChooseSwipeMode { swipeSharing.prepare([asset]) } }
            .accessibilityAction(named: Text(L10n.text("Add to album"))) { openAlbums(for: asset) }
            .accessibilityAction(named: Text(L10n.text("Add to last album"))) { reuseAlbum(for: asset, size: size) }
            .accessibilityAction(named: Text(L10n.text("Keep"))) { decide(asset, keep: true, size: size) }
            .accessibilityAction(named: Text(L10n.text("Move to Recently Removed"))) { decide(asset, keep: false, size: size) }
    }

    private var decisionBadge: some View {
        Label(removing ? L10n.text("Remove") : L10n.text("Keep"), systemImage: removing ? "trash.fill" : "heart.fill")
            .font(.headline)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(removing ? Color.red : Color.green, in: Capsule())
            .foregroundStyle(.white)
            .scaleEffect(0.85 + progress * 0.15)
    }

    private func swipeGesture(for asset: PHAsset, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named("swipeDeck"))
            .onChanged { value in
                Task { await PhotoAnalysisGate.shared.yieldToInteraction() }
                guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
                guard !cardPinching, Date().timeIntervalSince(cardPinchEnded) > 0.12 else { return }
                if cardZoom.scale > 1.01 {
                    cardZoom.pan(value.translation, in: size)
                    return
                }
                offset = value.translation
            }
            .onEnded { value in
                guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
                guard !cardPinching, Date().timeIntervalSince(cardPinchEnded) > 0.12 else { return }
                if cardZoom.scale > 1.01 { cardZoom.finishPan(); return }
                let actual = value.translation
                let projected = value.predictedEndTranslation
                let horizontal = abs(actual.width) > abs(actual.height)
                let crossed = abs(actual.width) > 90 || (abs(actual.width) > 25 && abs(projected.width) > 180)
                if actual.height > abs(actual.width) * 0.85 &&
                    (actual.height > 64 || (actual.height > 24 && projected.height > 140)) {
                    openAlbums(for: asset)
                } else if -actual.height > abs(actual.width) * 0.85 &&
                    (-actual.height > 64 || (-actual.height > 24 && projected.height < -140)) {
                    reuseAlbum(for: asset, size: size)
                } else if horizontal && crossed {
                    decide(asset, keep: actual.width > 0, size: size)
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85)) { offset = .zero }
                }
            }
    }

    private func openAlbums(for asset: PHAsset) {
        guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)) {
            offset = .zero
        }
        albumTarget = MediaSelection(asset: asset)
    }

    private func reuseAlbum(for asset: PHAsset, size: CGSize) {
        guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
        isSavingAlbum = true
        Task { @MainActor in
            await library.refreshRecentAlbum()
            guard let album = library.recentAlbum else {
                isSavingAlbum = false
                openAlbums(for: asset)
                return
            }
            do {
                try await library.add(asset, to: album)
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25), completionCriteria: .removed) {
                    offset = CGSize(width: 0, height: -size.height - 150)
                } completion: {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        library.decide(asset, section: .kept)
                        offset = .zero
                        heartFeedback = nil
                        isSavingAlbum = false
                    }
                    albumNotice = L10n.text("Added to \(album.localizedTitle ?? L10n.text("Album")) · Kept")
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch {
                isSavingAlbum = false
                withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { offset = .zero }
                photoActionError = error.localizedDescription
                await library.refreshRecentAlbum()
            }
        }
    }

    private func decide(_ asset: PHAsset, keep: Bool, size: CGSize) {
        guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil else { return }
        if !keep {
            let current = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject
            if let current, library.isFavorite(current) {
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85)) { offset = .zero }
                photoActionError = L10n.text("Favorites are protected. Double-tap the card to remove it from Favorites before swiping left.")
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return
            }
        }
        isDismissing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.95), completionCriteria: .removed) {
            offset = CGSize(width: (keep ? 1 : -1) * (size.width + 180), height: offset.height * 0.3)
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                library.decide(asset, section: keep ? .kept : .removed)
                offset = .zero
                isDismissing = false
                heartFeedback = nil
            }
        }
    }

    private func collection(for destination: LibrarySection) -> some View {
        CollectionBrowser(library: library, section: destination, slots: photoSlots, viewedID: viewedID) { asset in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                inspectedSection = destination
                viewedID = asset.localIdentifier
                inspected = MediaSelection(asset: asset)
            }
        }
        .id(destination)
        .onAppear { PhotoPreviewCache.shared.prewarm(Array(library.items(in: destination).prefix(8))) }
    }

    private func utilityCollection(for destination: LibrarySection) -> some View {
        Group {
            if library.collectionReady(destination) {
                collection(for: destination)
            } else {
                ProgressView(L10n.text("Loading your collection…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear { library.prepareCollection(destination) }
        .onDisappear { library.prepareCollection(.all) }
    }

    @ViewBuilder
    private func photoViewer(in window: GeometryProxy) -> some View {
        let similar = similarViewer.session
        if let selection = similar?.selection ?? inspected {
            CollectionDetail(library: library, section: similar == nil ? inspectedSection : .kept,
                initialID: selection.id,
                slots: similar?.slots ?? photoSlots,
                screenInsets: window.safeAreaInsets, album: similar?.album,
                onPage: { id in
                    if similar != nil { similarViewer.pageID = id }
                    else { viewedID = id }
                }, onClose: {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if similar != nil { similarViewer.close() }
                        else { inspected = nil; viewedID = nil }
                    }
                })
                // The underlying content keeps its normal safe area and tab
                // layout; only the viewer expands to all four window edges.
                .frame(width: window.size.width + window.safeAreaInsets.leading + window.safeAreaInsets.trailing,
                       height: window.size.height + window.safeAreaInsets.top + window.safeAreaInsets.bottom)
                .offset(x: -window.safeAreaInsets.leading, y: -window.safeAreaInsets.top)
                .transition(.identity)
                .zIndex(10)
        }
    }

    private var appTabs: some View {
        // Let the OS own glass appearance, accessibility adaptation, and the
        // animated selection indicator. Do not override UITabBarAppearance.
        TabView(selection: $appTab) {
            mainContent
                .tabItem { Label(L10n.text("Swipe"), systemImage: "hand.draw.fill") }
                .tag(AppTab.swipe)
            CollectionAlbumsPage(library: library, isActive: appTab == .collection, openSettings: { showingSettings = true }) { destination in
                utilityCollection(for: destination)
            }
                .id(collectionNavigationID)
                .tabItem { Label(L10n.text("Collection"), systemImage: "rectangle.stack.fill") }
                .tag(AppTab.collection)
        }
        .modifier(AnalysisPowerMonitor())
        .onChange(of: appTab, initial: true) { _, tab in
            library.utilities.tabChanged(swipe: tab == .swipe, source: library.swipeUtility)
        }
        .onChange(of: library.swipeUtility) { _, source in
            library.utilities.tabChanged(swipe: appTab == .swipe, source: source)
        }
        .task(id: appTab == .swipe ? library.swipeUtility : nil) {
            await PhotoAnalysisGate.shared.setSwipe(appTab == .swipe ? library.swipeUtility : nil)
        }
        .tint(.mint)
    }

    private var settingsContent: some View {
        Form {
            Section {
                NavigationLink { RewindReminderSettings() } label: { Label(L10n.text("Reminders"), systemImage: "bell") }
            }
            Section(header: Text(L10n.text("Language")),
                    footer: Text(L10n.text("Use your device language. Unsupported languages use English."))) {
                Picker(L10n.text("Language"), selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.nativeName).tag(language.rawValue)
                    }
                }
                .pickerStyle(.navigationLink)
            }

            Section {
                Toggle(L10n.text("Return to Swipe Queue"), isOn: $askBeforeQueueReturn)
                Toggle(L10n.text("Add to Album"), isOn: $askBeforeAlbumAdd)
            } header: { Text(L10n.text("Confirmations")) }
              footer: {
                  Text(L10n.text("Choose when to ask before returning photos, including Return All, or adding to an album. Turn an option on to restore its prompt."))
              }
        }
        .scrollContentBackground(.hidden)
        .tint(.mint)
    }

    private func toggleFavorite(_ asset: PHAsset) {
        guard !isDismissing, !isUpdatingFavorite, !isSavingAlbum, !isUndoing, !swipeSharing.isPreparing, swipeSharing.payload == nil, offset == .zero else { return }
        isUpdatingFavorite = true
        Task { @MainActor in
            do {
                let favorite = try await library.toggleFavorite(asset)
                heartFeedback = HeartFeedback(favorite: favorite)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                photoActionError = error.localizedDescription
            }
            isUpdatingFavorite = false
        }
    }

    private func undoPreviousAction() {
        guard library.canUndo, !isUndoing, !isDismissing, !isUpdatingFavorite, !isSavingAlbum else { return }
        isUndoing = true
        Task { @MainActor in
            do {
                if try await library.undoPreviousAction() {
                    offset = .zero
                    cardZoom = PhotoZoom()
                    heartFeedback = nil
                    albumNotice = L10n.text("Previous action undone")
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch { photoActionError = error.localizedDescription }
            isUndoing = false
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

private struct ShakeUndoReceiver: UIViewControllerRepresentable {
    let enabled: Bool
    let undo: () -> Void

    final class Controller: UIViewController {
        var enabled = false
        var undo: (() -> Void)?
        private var lastShake = Date.distantPast
        override var canBecomeFirstResponder: Bool { enabled }
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if enabled { becomeFirstResponder() }
        }
        override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
            guard enabled, motion == .motionShake, Date().timeIntervalSince(lastShake) > 1 else { return }
            lastShake = Date()
            undo?()
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.undo = undo
        let changed = controller.enabled != enabled
        controller.enabled = enabled
        if changed {
            DispatchQueue.main.async { [weak controller] in
                guard let controller else { return }
                if controller.enabled { controller.becomeFirstResponder() }
                else { controller.resignFirstResponder() }
            }
        }
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.enabled = false
        controller.undo = nil
        controller.resignFirstResponder()
    }
}

private struct CollectionFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct DeletionRequest: Identifiable {
    let id = UUID()
    let assets: [PHAsset]
}

private struct CollectionBrowser: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let section: LibrarySection
    let slots: PhotoSlotFrames
    let viewedID: String?
    let inspect: (PHAsset) -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSelecting = false
    @State private var selected: Set<String> = []
    @State private var frames: [String: CGRect] = [:]
    @State private var anchor: Int?
    @State private var lastEndpoint: Int?
    @State private var items: [PHAsset] = []
    @State private var indicesByID: [String: Int] = [:]
    @State private var dragBase: Set<String> = []
    @State private var dragAdds = true
    @State private var dragLocation: CGPoint?
    @GestureState private var selectionTouchActive = false
    @State private var deletion: DeletionRequest?
    @State private var queueReturn: QueueReturnRequest?
    @State private var confirmedReturn: QueueReturnRequest?
    @AppStorage(AppPreferences.confirmQueueReturn) private var askBeforeQueueReturn = true
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var albumSelection: AlbumSelection?
    @StateObject private var sharing = MediaSharePreparation()

    init(library: PhotoLibrary, section: LibrarySection, slots: PhotoSlotFrames,
         viewedID: String?, inspect: @escaping (PHAsset) -> Void) {
        _library = ObservedObject(wrappedValue: library)
        self.section = section
        self.slots = slots
        self.viewedID = viewedID
        self.inspect = inspect
        let initialItems = library.items(in: section)
        _items = State(initialValue: initialItems)
        _indicesByID = State(initialValue: Dictionary(uniqueKeysWithValues: initialItems.enumerated().map { ($0.element.localIdentifier, $0.offset) }))
    }

    private var chosen: [PHAsset] { items.filter { selected.contains($0.localIdentifier) } }

    private var collectionContent: some View {
        VStack(spacing: 12) {
            collectionToolbar
            ScrollViewReader { scrollProxy in
            ScrollView {
                if items.isEmpty {
                    ContentUnavailableView(L10n.text("Nothing here yet"), systemImage: section.symbol)
                        .padding(.top, 48)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], spacing: 12) {
                        ForEach(items, id: \.localIdentifier) { asset in
                            collectionCell(asset).id(asset.localIdentifier)
                        }
                    }
                    .padding(.vertical, 8)
                    .background(SelectionAutoScroller(location: dragLocation, active: anchor != nil && selectionTouchActive))
                }
            }
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { slots.viewport = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { _, frame in slots.viewport = frame }
            })
            .onPreferenceChange(CollectionFrames.self) { updated in
                frames = updated
                slots.frames = updated
                if let location = dragLocation { updateSelection(at: location) }
            }
            .onChange(of: selectionTouchActive) { _, active in
                if !active { endSelectionDrag() }
            }
            .scrollDisabled(anchor != nil)
            .simultaneousGesture(selectionDrag)
            .onChange(of: viewedID) { previous, id in
                // Opening a clipped cell should not reposition the grid under it.
                guard previous != nil, let id else { return }
                // Keep the current photo's real slot laid out beneath the viewer.
                if frames[id].map({ slots.viewport.contains($0.insetBy(dx: 1, dy: 1)) }) != true {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { scrollProxy.scrollTo(id, anchor: .center) }
                }
            }
            }
        }
        .disabled(isDeleting || sharing.isPreparing)
        // Reserve the action area before dragging starts so the grid does not jump
        // when the first item is selected or the last item is deselected.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting { Color.clear.frame(height: 108) }
        }
        .overlay(alignment: .bottom) {
            Group {
                if !selected.isEmpty {
                    selectionTray
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: selected.isEmpty)
        }
        .onDisappear { endSelectionDrag() }
        .onChange(of: library.reviewRevision) { _, _ in reloadItems() }
    }

    var body: some View {
        let _ = appLanguageLocale
        collectionContent
        .sheet(item: $albumSelection) { AlbumPicker(library: library, assets: $0.assets, manageMemberships: false) }
        .sheet(item: $sharing.payload, onDismiss: { sharing.cleanUp() }) { payload in
            SystemMediaShare(urls: payload.urls, assetIDs: payload.assetIDs) { sharing.payload = nil }
        }
        .alert(L10n.text("Couldn’t share"), isPresented: Binding(get: { sharing.error != nil }, set: { if !$0 { sharing.error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { sharing.error = nil }
        } message: { Text(sharing.error ?? L10n.text("Please try again.")) }
        .overlay { if sharing.isPreparing { ProgressView(L10n.text("Preparing to share…")).padding(20).background(.regularMaterial, in: Capsule()) } }
        .sheet(item: $queueReturn, onDismiss: {
            if let request = confirmedReturn {
                confirmedReturn = nil
                performQueueReturn(request.assets)
            }
        }) { request in
            QueueReturnConfirmation(count: request.assets.count, isReturnAll: request.isReturnAll) {
                confirmedReturn = request
                queueReturn = nil
            }
        }
        .confirmationDialog(L10n.text("Delete from Apple Photos?"), isPresented: Binding(
            get: { deletion != nil },
            set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { request in
            Button(L10n.text("Delete \(request.assets.count) item(s)"), role: .destructive) {
                delete(request.assets)
            }
            Button(L10n.text("Cancel"), role: .cancel) { deletion = nil }
        } message: { request in
            Text(L10n.text("These \(request.assets.count) items will be deleted from your iPhone photo library and synced devices. Apple Photos normally keeps them in its Recently Deleted album for 30 days."))
        }
        .alert(L10n.text("Couldn’t delete items"), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L10n.text("OK"), role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? L10n.text("Please try again.")) }
        .overlay { if isDeleting { ProgressView(L10n.text("Deleting…")).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)) } }
    }

    private var collectionToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.key(section.rawValue)).font(.title2.weight(.semibold))
                Spacer()
                if !items.isEmpty {
                    Button(isSelecting ? L10n.text("Done") : L10n.text("Select")) {
                        isSelecting.toggle()
                        if !isSelecting { selected.removeAll(); endSelectionDrag() }
                    }
                    .font(.subheadline.weight(.semibold)).tint(.mint)
                }
            }
            .frame(minHeight: 44)
            if section == .removed {
                Text(L10n.text("Staged here until you confirm deletion from Apple Photos."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if isSelecting {
                    Button(selected.count == items.count ? L10n.text("Deselect All") : L10n.text("Select All")) {
                        selected = selected.count == items.count ? [] : Set(items.map(\.localIdentifier))
                    }
                    .font(.caption.weight(.semibold)).disabled(items.isEmpty)
                }
                Spacer()
                if (section == .kept || section == .removed) && selected.isEmpty && !items.isEmpty {
                    Button { requestQueueReturn(items, returnAll: true) } label: {
                        QueueReturnLabel()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Return All to Swipe Queue"))
                    .accessibilityHint(L10n.text("Review all photos in this collection again"))
                }
                if section == .removed && selected.isEmpty && !items.isEmpty {
                    Button(L10n.text("Delete All"), role: .destructive) { deletion = DeletionRequest(assets: items) }
                        .font(.subheadline.weight(.semibold))
                }
            }
            .frame(minHeight: 28)
            if isSelecting {
                Text(L10n.text("Drag across items to select. Hold near the top or bottom to keep scrolling."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 12)
    }

    private func collectionCell(_ asset: PHAsset) -> some View {
        let checked = selected.contains(asset.localIdentifier)
        return Button {
            if isSelecting {
                if checked { selected.remove(asset.localIdentifier) }
                else { selected.insert(asset.localIdentifier) }
            } else { inspect(asset) }
        } label: {
            GeometryReader { geometry in
                AssetThumbnail(asset: asset, target: CGSize(width: ceil(geometry.size.width * displayScale), height: ceil(210 * displayScale)), livePlaybackEnabled: !isSelecting && viewedID != asset.localIdentifier)
                    .frame(width: geometry.size.width, height: 210)
            }
                .frame(height: 210).frame(maxWidth: .infinity)
                .modifier(ThumbnailBacking(isPreviewing: viewedID == asset.localIdentifier, tintOpacity: 0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(checked ? Color.mint : .clear, lineWidth: 3) }
                .overlay(alignment: .bottomLeading) {
                    if section == .kept && library.isFavorite(asset) && viewedID != asset.localIdentifier {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.pink)
                            .padding(7)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(checked ? Color.mint : .white)
                            .background(.black.opacity(0.45), in: Circle()).padding(10)
                    } else if asset.mediaType == .video && viewedID != asset.localIdentifier {
                        Image(systemName: "play.circle.fill").font(.title).padding(10)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo"))
        .accessibilityValue((checked ? L10n.text("Selected") : L10n.text("Not selected")) + (section == .kept && library.isFavorite(asset) ? L10n.text(", Favorite") : ""))
        .background(GeometryReader { proxy in
            Color.clear.preference(key: CollectionFrames.self, value: [asset.localIdentifier: proxy.frame(in: .global)])
        })
    }

    private var selectionDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($selectionTouchActive) { _, active, _ in active = true }
            .onChanged { value in
                guard isSelecting, !isDeleting else { return }
                if anchor == nil {
                    // Let ordinary vertical drags scroll. A sideways start paints a range.
                    guard abs(value.translation.width) > abs(value.translation.height),
                          let start = index(at: value.startLocation) else { return }
                    anchor = start
                    dragBase = selected
                    dragAdds = !selected.contains(items[start].localIdentifier)
                }
                dragLocation = value.location
                updateSelection(at: value.location)
            }
            .onEnded { _ in endSelectionDrag() }
    }

    private func updateSelection(at point: CGPoint) {
        guard let start = anchor, items.indices.contains(start) else { return }
        // Hit-test only laid-out cells, rather than scanning the entire library.
        let id = frames.first(where: { $0.value.contains(point) })?.key
            ?? frames.min(by: { distance(to: $0.value, from: point) < distance(to: $1.value, from: point) })?.key
        guard let id, let end = indicesByID[id], end != lastEndpoint else { return }
        let nextRange = min(start, end)...max(start, end)
        let previousRange = lastEndpoint.map { min(start, $0)...max(start, $0) }
        let lower = min(lastEndpoint ?? start, end)
        let upper = max(lastEndpoint ?? start, end)
        var updated = selected
        // Only touch cells entering/leaving the range. Preserve the pre-drag state
        // when the finger reverses, including range deselection.
        for index in lower...upper {
            let wasInRange = previousRange?.contains(index) ?? false
            let isInRange = nextRange.contains(index)
            guard wasInRange != isInRange else { continue }
            let identifier = items[index].localIdentifier
            let shouldSelect = isInRange ? dragAdds : dragBase.contains(identifier)
            if shouldSelect { updated.insert(identifier) }
            else { updated.remove(identifier) }
        }
        lastEndpoint = end
        if updated != selected { selected = updated }
    }

    private func distance(to rect: CGRect, from point: CGPoint) -> CGFloat {
        let dx = max(max(rect.minX - point.x, 0), point.x - rect.maxX)
        let dy = max(max(rect.minY - point.y, 0), point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    private func endSelectionDrag() {
        anchor = nil
        lastEndpoint = nil
        dragLocation = nil
        dragBase.removeAll()
    }

    private func index(at point: CGPoint) -> Int? {
        guard let id = frames.first(where: { $0.value.contains(point) })?.key else { return nil }
        return indicesByID[id]
    }

    private var selectionTray: some View {
        VStack(spacing: 8) {
            Text(L10n.text("\(selected.count) selected")).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    requestQueueReturn(chosen)
                } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.text("Return selected items to Swipe Queue"))
                Spacer(minLength: 8)
                if section == .kept {
                    Button { albumSelection = AlbumSelection(assets: chosen) } label: {
                        Image(systemName: "rectangle.stack").frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.text("Add selected items to Album"))
                    Spacer(minLength: 8)
                    Button { sharing.prepare(chosen) } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                    }.accessibilityLabel(L10n.text("Share selected items"))
                    Spacer(minLength: 8)
                }
                Button(role: .destructive) { deletion = DeletionRequest(assets: chosen) } label: {
                    Image(systemName: "trash").foregroundStyle(.red).frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.text("Delete selected items"))
            }
            .font(.system(size: 19, weight: .medium))
            .buttonStyle(.plain).tint(.mint)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .modifier(FloatingTabGlass())
        }
        .padding(.vertical, 8)
    }

    private func requestQueueReturn(_ assets: [PHAsset], returnAll: Bool = false) {
        guard !assets.isEmpty, !isDeleting, !sharing.isPreparing else { return }
        if askBeforeQueueReturn {
            queueReturn = QueueReturnRequest(assets: assets, isReturnAll: returnAll)
        }
        else { performQueueReturn(assets) }
    }

    private func performQueueReturn(_ assets: [PHAsset]) {
        library.restore(assets)
        selected.subtract(assets.map(\.localIdentifier))
        endSelectionDrag()
    }

    private func reloadItems() {
        endSelectionDrag()
        items = library.items(in: section)
        indicesByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.localIdentifier, $0.offset) })
        selected.formIntersection(Set(indicesByID.keys))
    }

    private func delete(_ assets: [PHAsset]) {
        guard !isDeleting, !assets.isEmpty else { return }
        isDeleting = true
        deletion = nil
        Task { @MainActor in
            do {
                try await library.deleteReviewed(assets, from: section)
                selected.subtract(assets.map(\.localIdentifier))
            } catch {
                errorMessage = L10n.text("Nothing was removed by the app. \(error.localizedDescription)")
            }
            isDeleting = false
        }
    }
}

/// Adjusts the enclosing SwiftUI scroll view every display frame while a selection
/// finger rests near its edges. Programmatic scrolling works with scrolling disabled.
private struct SelectionAutoScroller: UIViewRepresentable {
    let location: CGPoint?
    let active: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        context.coordinator.marker = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.location = location
        context.coordinator.setActive(active)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.setActive(false)
    }

    final class Coordinator: NSObject {
        weak var marker: UIView?
        var location: CGPoint?
        private var link: CADisplayLink?
        private var velocity: CGFloat = 0
        private var lastTimestamp: CFTimeInterval?
        private weak var resolvedScroll: UIScrollView?

        func setActive(_ active: Bool) {
            if active && link == nil {
                let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
                displayLink.add(to: .main, forMode: .common)
                link = displayLink
            } else if !active {
                link?.invalidate()
                link = nil
                velocity = 0
                lastTimestamp = nil
                resolvedScroll = nil
            }
        }

        private func findScroll(from marker: UIView, near point: CGPoint) -> UIScrollView? {
            var ancestor = marker.superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { return scroll }
                ancestor = view.superview
            }
            func descendant(in view: UIView) -> UIScrollView? {
                guard !view.isHidden, view.alpha > 0.01, view.window != nil else { return nil }
                if let scroll = view as? UIScrollView,
                   scroll.contentSize.height > scroll.bounds.height + 1,
                   scroll.convert(scroll.bounds, to: nil).insetBy(dx: -1, dy: -80).contains(point) { return scroll }
                for child in view.subviews { if let found = descendant(in: child) { return found } }
                return nil
            }
            ancestor = marker.superview
            while let view = ancestor {
                if let scroll = descendant(in: view) { return scroll }
                ancestor = view.superview
            }
            return nil
        }

        @objc private func tick(_ displayLink: CADisplayLink) {
            guard let location, let marker, marker.window != nil else { return }
            if resolvedScroll?.window == nil { resolvedScroll = findScroll(from: marker, near: location) }
            guard let scroll = resolvedScroll else { return }
            let point = scroll.convert(location, from: nil)
            let y = point.y - scroll.bounds.minY
            let top = scroll.adjustedContentInset.top
            let bottom = scroll.bounds.height - scroll.adjustedContentInset.bottom
            let zone = min(CGFloat(80), (bottom - top) / 3)
            guard zone > 0 else { return }
            let speed: CGFloat
            if y < top + zone { speed = -min(1, max(0, (top + zone - y) / zone)) * 480 }
            else if y > bottom - zone { speed = min(1, max(0, (y - bottom + zone) / zone)) * 480 }
            else { velocity = 0; lastTimestamp = displayLink.timestamp; return }
            let minimum = -scroll.adjustedContentInset.top
            let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let dt = min(max(displayLink.timestamp - (lastTimestamp ?? displayLink.timestamp - displayLink.duration), 0), 1.0 / 30.0)
            lastTimestamp = displayLink.timestamp
            velocity += (speed - velocity) * min(1, CGFloat(dt) * 12)
            let next = min(maximum, max(minimum, scroll.contentOffset.y + velocity * CGFloat(dt)))
            if abs(next - scroll.contentOffset.y) > 0.01 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
            }
        }
    }
}

private struct MediaSelection: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// Native two-finger recognizers track scale AND the moving finger midpoint.
/// The marker does not intercept taps, play buttons, or single-finger swipes.
private struct PinchMotionSurface: UIViewRepresentable {
    struct Motion {
        let scale: CGFloat
        let anchor: UnitPoint
        let translation: CGSize
        var ended = false
    }

    let active: Bool
    let onMotion: (Motion) -> Void

    final class Marker: UIView {
        var hierarchyChanged: (() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); hierarchyChanged?() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); hierarchyChanged?() }
    }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.hierarchyChanged = { [weak coordinator = context.coordinator, weak marker] in
            if let marker { coordinator?.attach(marker) }
        }
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        let coordinator = context.coordinator
        coordinator.callback = onMotion
        coordinator.active = active
        coordinator.attach(marker)
        if !active { coordinator.finish() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleUIView(_ marker: Marker, coordinator: Coordinator) {
        coordinator.detach()
        marker.hierarchyChanged = nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var marker: Marker?
        weak var host: UIView?
        var callback: ((Motion) -> Void)?
        var active = false
        private var start: CGPoint?
        private var scale: CGFloat = 1
        private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(changed(_:)))
        private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(changed(_:)))

        func attach(_ marker: Marker) {
            self.marker = marker
            guard marker.window != nil, var candidate = marker.superview else { return }
            // Observe touches on the hosting view while keeping the marker transparent.
            while !(candidate.next is UIViewController), let parent = candidate.superview, !(parent is UIWindow) {
                candidate = parent
            }
            guard host !== candidate else { return }
            detach()
            self.marker = marker
            host = candidate
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            for gesture in [pinch as UIGestureRecognizer, pan] {
                gesture.delegate = self
                gesture.cancelsTouchesInView = false
                candidate.addGestureRecognizer(gesture)
            }
        }

        func detach() {
            finish()
            host?.removeGestureRecognizer(pinch)
            host?.removeGestureRecognizer(pan)
            host = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard active, let marker, marker.window != nil else { return false }
            return marker.bounds.contains(touch.location(in: marker))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func changed(_ gesture: UIGestureRecognizer) {
            guard active, let marker else { finish(); return }
            switch gesture.state {
            case .began, .changed:
                guard gesture.numberOfTouches >= 2 else { return }
                let point = gesture.location(in: marker)
                if start == nil { start = point; scale = 1 }
                if gesture === pinch { scale = pinch.scale }
                guard let start else { return }
                callback?(Motion(scale: scale,
                    anchor: UnitPoint(x: start.x / max(marker.bounds.width, 1), y: start.y / max(marker.bounds.height, 1)),
                    translation: CGSize(width: point.x - start.x, height: point.y - start.y)))
            case .ended, .cancelled:
                finish()
            // One recognizer can fail while the other is actively tracking;
            // that must not reset a valid two-finger session.
            default: break
            }
        }

        func finish() {
            guard start != nil else { return }
            start = nil
            scale = 1
            callback?(Motion(scale: 1, anchor: .center, translation: .zero, ended: true))
        }
    }
}

/// Shared zoom math for queue cards and the collection viewer.
private struct PhotoZoom {
    var scale: CGFloat = 1
    var offset: CGSize = .zero
    private var baseOffset: CGSize = .zero

    mutating func magnify(_ magnification: CGFloat, anchor: UnitPoint, in size: CGSize, translation: CGSize = .zero) {
        scale = min(5, max(0.5, magnification))
        // Scaling about the center plus this translation keeps the point under
        // the initial pinch midpoint fixed, for both enlarging and shrinking.
        offset = CGSize(width: (0.5 - anchor.x) * size.width * (scale - 1) + translation.width,
                        height: (0.5 - anchor.y) * size.height * (scale - 1) + translation.height)
        baseOffset = offset
    }

    mutating func pan(_ translation: CGSize, in size: CGSize) {
        let xLimit = max(0, size.width * (scale - 1) / 2)
        let yLimit = max(0, size.height * (scale - 1) / 2)
        offset = CGSize(width: min(xLimit, max(-xLimit, baseOffset.width + translation.width)),
                        height: min(yLimit, max(-yLimit, baseOffset.height + translation.height)))
    }

    mutating func finishPan() { baseOffset = offset }

    mutating func resize(from oldSize: CGSize, to newSize: CGSize) {
        guard oldSize.width > 0, oldSize.height > 0 else { return }
        offset = CGSize(width: offset.width * newSize.width / oldSize.width,
                        height: offset.height * newSize.height / oldSize.height)
        baseOffset = offset
    }
}

private struct SwipeCaptureDate: View, Equatable {
    @Environment(\.locale) private var locale
    let date: Date?
    let scope: OnThisDayScope
    let week: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.date == rhs.date && lhs.scope == rhs.scope && lhs.week == rhs.week
    }

    var body: some View {
        let _ = locale
        let label = Text(verbatim: scope.captureLabel(date)).fontWeight(.medium)
        Group {
            if week {
                let range = Text(verbatim: "(\(scope.previousWeekLabel))").foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { label; range }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) { label; range }
                }
            } else { label }
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct MediaCard: View {
    @Environment(\.locale) private var appLanguageLocale
    let asset: PHAsset
    let size: CGSize
    var zoom = PhotoZoom()
    var favorite = false
    var livePlaybackEnabled = true
    let favoriteTap: () -> Void
    let play: () -> Void

    var body: some View {
        let _ = appLanguageLocale
        ZStack {
            Color(red: 0.08, green: 0.10, blue: 0.14)
            AssetThumbnail(asset: asset, target: CGSize(width: size.width * 2, height: size.height * 2), livePlaybackEnabled: livePlaybackEnabled)
                .frame(width: size.width, height: size.height)
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture(count: 2).onEnded { favoriteTap() })
            if asset.mediaType == .video {
                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .frame(width: 68, height: 68)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("Play video"))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.12)))
        .overlay(alignment: .topTrailing) {
            if favorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.pink)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(14)
                    .allowsHitTesting(false)
                    .accessibilityLabel(L10n.text("Favorite in Apple Photos"))
            }
        }
        .shadow(color: .black.opacity(0.22), radius: 16, y: 8)
        .accessibilityLabel(asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo"))
    }
}

/// Shared previews let grid thumbnails paint the detail view before Photos finishes
/// a larger request. Keys include modification time so edited images are refreshed.
private final class PhotoPreviewCache {
    static let shared = PhotoPreviewCache()
    let manager: PHCachingImageManager
    private final class Preview {
        let image: UIImage
        let complete: Bool
        init(image: UIImage, complete: Bool) { self.image = image; self.complete = complete }
    }
    private let previews = NSCache<NSString, Preview>()
    private let images = NSCache<NSString, UIImage>()
    private var warmRequests: [String: PHImageRequestID] = [:]
    private var warmKeys: Set<String> = []

    private init() {
        LaunchDiagnostics.mark("Photo image manager initialization started")
        manager = PHCachingImageManager()
        LaunchDiagnostics.mark("Photo image manager initialization returned")
        images.totalCostLimit = 48 * 1024 * 1024
        images.countLimit = 80
        previews.totalCostLimit = 48 * 1024 * 1024
        previews.countLimit = 80
    }

    func key(_ asset: PHAsset) -> String {
        "\(asset.localIdentifier)/\(asset.modificationDate?.timeIntervalSince1970 ?? 0)"
    }

    func preview(_ asset: PHAsset) -> UIImage? {
        previews.object(forKey: key(asset) as NSString)?.image
    }

    func rendered(_ asset: PHAsset, target: CGSize) -> UIImage? {
        images.object(forKey: renderKey(asset, target: target) as NSString)
    }

    func store(_ image: UIImage, asset: PHAsset, target: CGSize, final: Bool) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        let old = previews.object(forKey: key(asset) as NSString)
        let pixels = image.size.width * image.size.height * image.scale * image.scale
        let oldPixels = old.map { $0.image.size.width * $0.image.size.height * $0.image.scale * $0.image.scale } ?? 0
        // Quality outranks size: a large fast preview must not block a sharp result.
        if old == nil || (final && old?.complete == false) || (final == old?.complete && pixels >= oldPixels) {
            previews.setObject(Preview(image: image, complete: final), forKey: key(asset) as NSString, cost: cost)
        }
        if final { images.setObject(image, forKey: renderKey(asset, target: target) as NSString, cost: cost) }
    }

    /// Prepare just the first visible rows, without starting iCloud downloads.
    func prewarm(_ assets: [PHAsset]) {
        warmKeys = Set(assets.map { key($0) })
        let obsolete = warmRequests.keys.filter { !warmKeys.contains($0) }
        for id in obsolete {
            if let request = warmRequests.removeValue(forKey: id) { manager.cancelImageRequest(request) }
        }
        let target = CGSize(width: 400, height: 480)
        for asset in assets {
            let id = key(asset)
            guard preview(asset) == nil, warmRequests[id] == nil else { continue }
            let options = PHImageRequestOptions()
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            warmRequests[id] = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { [weak self] image, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.warmKeys.contains(id) else { return }
                    // fastFormat is only a placeholder, even when PhotoKit does
                    // not label its result degraded. Never fill the final cache.
                    if let image { self.store(image, asset: asset, target: target, final: false) }
                    self.warmRequests.removeValue(forKey: id)
                }
            }
        }
    }

    private func renderKey(_ asset: PHAsset, target: CGSize) -> String {
        "render/\(key(asset))/\(Int(target.width))x\(Int(target.height))"
    }
}

private final class ThumbnailLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var failed = false
    private var request: PHImageRequestID?
    private var generation = UUID()
    private var contentKey: String?
    private var assetID: String?
    private var hasLoaded = false
    private var resizeTask: Task<Void, Never>?

    init(asset: PHAsset) {
        let cache = PhotoPreviewCache.shared
        image = cache.preview(asset)
        contentKey = cache.key(asset)
        assetID = asset.localIdentifier
    }

    func load(asset: PHAsset, target: CGSize) {
        cancel()
        guard target.width > 0, target.height > 0 else { return }
        let cache = PhotoPreviewCache.shared
        let key = cache.key(asset)
        let sameContent = contentKey == key
        let sameAsset = assetID == asset.localIdentifier
        let resizingVisibleImage = hasLoaded && sameContent && image != nil
        hasLoaded = true
        // Metadata writes (favorite/unfavorite/location) can change the content
        // key. Keep the current frame while fetching; never reuse another photo.
        if !sameAsset || image == nil { image = cache.preview(asset) }
        assetID = asset.localIdentifier
        contentKey = key
        if let rendered = cache.rendered(asset, target: target) {
            image = rendered
            failed = false
            return
        }
        failed = false
        if resizingVisibleImage {
            // Initial opens stay immediate. Only an already-visible image waits
            // briefly, coalescing the intermediate sizes generated by rotation.
            resizeTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self else { return }
                self.resizeTask = nil
                self.requestImage(asset: asset, target: target)
            }
        } else {
            requestImage(asset: asset, target: target)
        }
    }

    private func requestImage(asset: PHAsset, target: CGSize) {
        let cache = PhotoPreviewCache.shared
        let token = generation
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        request = cache.manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { image, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, !cancelled else { return }
                if let image {
                    cache.store(image, asset: asset, target: target, final: !degraded)
                    // Do not replace the cached preview with a smaller interim image.
                    if degraded {
                        let candidate = cache.preview(asset) ?? image
                        let currentPixels = self.image.map { $0.size.width * $0.size.height } ?? 0
                        if candidate.size.width * candidate.size.height > currentPixels { self.image = candidate }
                    } else {
                        self.image = image
                    }
                    self.failed = false
                } else if !degraded { self.failed = self.image == nil }
                if !degraded { self.request = nil }
            }
        }
    }

    func cancel() {
        resizeTask?.cancel(); resizeTask = nil
        generation = UUID()
        if let request { PhotoPreviewCache.shared.manager.cancelImageRequest(request) }
        request = nil
    }
}

/// The still preview remains visible until a deliberate hold requests motion.
/// No Live Photo data or native player is created while merely browsing a grid.
private struct LivePhotoPlaybackSurface: UIViewRepresentable {
    let asset: PHAsset
    let target: CGSize
    var enabled = true
    var fillsBounds = false

    func makeUIView(context: Context) -> LivePhotoPressView { LivePhotoPressView() }
    func updateUIView(_ view: LivePhotoPressView, context: Context) {
        view.configure(asset: asset, target: target, enabled: enabled, fillsBounds: fillsBounds)
    }
    static func dismantleUIView(_ view: LivePhotoPressView, coordinator: ()) { view.stop() }
}

private final class LivePhotoPressView: UIView, UIGestureRecognizerDelegate {
    private var asset: PHAsset?
    private var target = CGSize.zero
    private var fillsBounds = false
    private var playbackEnabled = true
    private var holding = false
    private var generation = UUID()
    private var request: PHImageRequestID?
    private var liveView: PHLivePhotoView?
    private var inactiveObserver: NSObjectProtocol?
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let message = UILabel()
    private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 12
        hold.numberOfTouchesRequired = 1
        // A completed hold consumes the tap, while movement before recognition
        // fails the hold and lets normal scrolling/swiping proceed.
        hold.cancelsTouchesInView = true
        hold.delegate = self
        addGestureRecognizer(hold)
        indicator.hidesWhenStopped = true
        indicator.isUserInteractionEnabled = false
        addSubview(indicator)
        message.font = .preferredFont(forTextStyle: .caption1)
        message.textColor = .white
        message.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        message.textAlignment = .center
        message.numberOfLines = 2
        message.isUserInteractionEnabled = false
        message.isHidden = true
        addSubview(message)
        isAccessibilityElement = false
        inactiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stop()
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver) }
        if let request { PHImageManager.default().cancelImageRequest(request) }
    }

    func configure(asset: PHAsset, target: CGSize, enabled: Bool, fillsBounds: Bool) {
        if self.asset?.localIdentifier != asset.localIdentifier || !enabled { stop() }
        self.asset = asset
        self.target = target
        self.fillsBounds = fillsBounds
        playbackEnabled = enabled
        isUserInteractionEnabled = enabled
        hold.isEnabled = enabled
        liveView?.contentMode = fillsBounds ? .scaleAspectFill : .scaleAspectFit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        liveView?.frame = bounds
        indicator.center = CGPoint(x: bounds.midX, y: bounds.midY)
        message.frame = CGRect(x: 8, y: max(0, bounds.midY - 22), width: max(0, bounds.width - 16), height: 44)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: begin()
        case .ended, .cancelled, .failed: stop()
        default: break
        }
    }

    private func begin() {
        guard playbackEnabled, let asset, window != nil else { return }
        stop()
        holding = true
        let token = generation
        let player = PHLivePhotoView(frame: bounds)
        player.contentMode = fillsBounds ? .scaleAspectFill : .scaleAspectFit
        player.isUserInteractionEnabled = false
        player.isMuted = false
        player.alpha = 0
        insertSubview(player, at: 0)
        liveView = player
        indicator.startAnimating()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true // Only after an intentional hold.
        let size = CGSize(width: max(1, target.width), height: max(1, target.height))
        request = PHImageManager.default().requestLivePhoto(for: asset, targetSize: size,
            contentMode: fillsBounds ? .aspectFill : .aspectFit, options: options) { [weak self] photo, info in
            let degraded = (info?[PHLivePhotoInfoIsDegradedKey] as? Bool) == true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.holding, self.generation == token, self.window != nil, self.request != nil else { return }
                guard !degraded else { return }
                self.request = nil
                self.indicator.stopAnimating()
                if let photo {
                    self.liveView?.livePhoto = photo
                    self.liveView?.alpha = 1
                    self.liveView?.startPlayback(with: .full)
                } else {
                    self.message.text = L10n.text("Live Photo unavailable")
                    self.message.isHidden = false
                }
            }
        }
    }

    func stop() {
        holding = false
        generation = UUID()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        liveView?.stopPlayback()
        liveView?.livePhoto = nil
        liveView?.removeFromSuperview()
        liveView = nil
        indicator.stopAnimating()
        message.isHidden = true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Preserve the existing two-finger zoom/pan gestures.
        if other is UIPinchGestureRecognizer { return true }
        if let pan = other as? UIPanGestureRecognizer { return pan.minimumNumberOfTouches >= 2 }
        return false
    }
}

private struct AssetThumbnail: View {
    @Environment(\.locale) private var appLanguageLocale
    let asset: PHAsset
    let target: CGSize
    let livePlaybackEnabled: Bool
    private let opening: Bool
    @State private var waitingForUpgrade = false
    @StateObject private var loader: ThumbnailLoader

    init(asset: PHAsset, target: CGSize, livePlaybackEnabled: Bool = true, opening: Bool = false) {
        self.opening = opening
        self.asset = asset
        self.target = target
        self.livePlaybackEnabled = livePlaybackEnabled
        _loader = StateObject(wrappedValue: ThumbnailLoader(asset: asset))
    }

    var body: some View {
        let _ = appLanguageLocale
        ZStack {
            if let image = loader.image {
                Image(uiImage: image).resizable().scaledToFit()
                    .transaction { $0.animation = nil }
            } else if loader.failed {
                Label(L10n.text("Unable to load from iCloud"), systemImage: "icloud.slash")
                    .font(.caption).foregroundStyle(.secondary).padding()
            } else { ProgressView().tint(.white) }
        }
        .overlay {
            if asset.mediaSubtypes.contains(.photoLive) {
                LivePhotoPlaybackSurface(asset: asset, target: target, enabled: livePlaybackEnabled)
            }
        }
        .overlay(alignment: .topLeading) {
            if asset.mediaSubtypes.contains(.photoLive) {
                Image(systemName: "livephoto").font(.caption.weight(.semibold))
                    .foregroundStyle(.white).padding(6)
                    .background(.black.opacity(0.45), in: Circle()).padding(8)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .accessibilityHint(asset.mediaSubtypes.contains(.photoLive) && livePlaybackEnabled ? L10n.text("Touch and hold to play Live Photo") : "")
        .onAppear {
            // Animate the same bitmap the grid just displayed. A cache miss
            // must still start loading immediately, even during the zoom.
            waitingForUpgrade = opening && loader.image != nil
            if !waitingForUpgrade { loader.load(asset: asset, target: target) }
        }
        .onChange(of: opening) { _, active in
            guard !active, waitingForUpgrade else { return }
            waitingForUpgrade = false
            loader.load(asset: asset, target: target)
        }
        .onChange(of: PhotoPreviewCache.shared.key(asset)) { _, _ in loader.load(asset: asset, target: target) }
        .onChange(of: target) { _, size in loader.load(asset: asset, target: size) }
        .onDisappear { loader.cancel() }
    }
}

/// All video entry points share a full-window AVKit player. Keeping the
/// controller and AVPlayer stable across size changes preserves the playhead.
private struct VideoPlayback: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.dismiss) private var dismiss
    let asset: PHAsset
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        let _ = appLanguageLocale
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                FullScreenVideoSurface(player: player).ignoresSafeArea()
            } else if failed {
                Text(L10n.text("This video could not be loaded. Check your iCloud connection."))
                    .multilineTextAlignment(.center).padding(32)
            } else {
                ProgressView(L10n.text("Loading video…"))
            }
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.white)
            .accessibilityLabel(L10n.text("Done"))
            .padding(12)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .task(id: asset.localIdentifier) {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            let item: AVPlayerItem? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    continuation.resume(returning: item)
                }
            }
            guard !Task.isCancelled else { return }
            if let item {
                let loaded = AVPlayer(playerItem: item)
                player = loaded
                loaded.play()
            } else { failed = true }
        }
        .onDisappear { player?.pause(); player = nil }
    }
}

private struct FullScreenVideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.view.backgroundColor = .black
        controller.showsPlaybackControls = true
        // Fill the window while preserving the video's aspect ratio.
        controller.videoGravity = .resizeAspect
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
        controller.player = nil
    }
}

private final class PhotoSlotFrames: ObservableObject {
    // Geometry is sampled by the grid and read only when closing a photo.
    // It deliberately does not publish scrolling updates through the whole app.
    var frames: [String: CGRect] = [:]
    var viewport: CGRect = .zero
}

/// Gradually clip a partially visible destination at the grid toolbar.
private struct PhotoGridClip: Shape {
    var top: CGFloat
    var bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: top, width: rect.width, height: max(0, bottom - top)))
    }
}

private struct CollectionDetail: View {
    @State private var viewerID = UUID()
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let section: LibrarySection
    let album: AlbumViewerContext?
    let slots: PhotoSlotFrames
    let screenInsets: EdgeInsets
    let onPage: (String) -> Void
    let onClose: () -> Void
    @State private var currentID: String
    @State private var albumHasMore = false
    @State private var albumFetching = false
    @State private var albumBusy = false
    @State private var albumReconciling = false
    @State private var viewerVisible = true
    @State private var albumRemovedIDs: Set<String> = []
    @State private var albumPendingRemovals: Set<String> = []
    @State private var albumRefreshNeeded = false
    @State private var playing: MediaSelection?
    @State private var infoTarget: MediaSelection?
    @State private var confirmation: MediaSelection?
    @State private var isDeleting = false
    @State private var isRestoring = false
    @State private var queueReturn: QueueReturnRequest?
    @State private var confirmedReturn: QueueReturnRequest?
    @AppStorage(AppPreferences.confirmQueueReturn) private var askBeforeQueueReturn = true
    @State private var isUpdatingMedia = false
    @State private var albumSelection: AlbumSelection?
    @State private var favoriteFeedback: HeartFeedback?
    @StateObject private var sharing = MediaSharePreparation()
    @State private var deletionError: String?
    @State private var pageDrag: CGFloat = 0
    @State private var returnDrag: CGSize = .zero
    @State private var viewportFrame: CGRect = .zero
    @State private var thumbnailFrame: CGRect?
    @State private var opening = false
    @State private var closing = false
    @State private var dragAxis: Axis?
    @GestureState private var dragging = false
    @State private var zoom = PhotoZoom()
    @State private var pinching = false
    @State private var pinchEnded = Date.distantPast
    @State private var items: [PHAsset]
    @State private var itemIndices: [String: Int]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(library: PhotoLibrary, section: LibrarySection, initialID: String, slots: PhotoSlotFrames, screenInsets: EdgeInsets, album: AlbumViewerContext? = nil, onPage: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.library = library
        self.section = section
        self.album = album
        _albumHasMore = State(initialValue: album?.hasMore ?? false)
        self.slots = slots
        self.screenInsets = screenInsets
        self.onPage = onPage
        self.onClose = onClose
        _currentID = State(initialValue: initialID)
        let index: AlbumViewerIndex
        if let album {
            index = album.index
        } else { index = AlbumViewerIndex(library.items(in: section)) }
        _items = State(initialValue: index.assets)
        _itemIndices = State(initialValue: index.positions)
        if !UIAccessibility.isReduceMotionEnabled,
           let source = slots.frames[initialID], slots.viewport.intersects(source),
           !source.isEmpty, index.positions[initialID] != nil {
            _thumbnailFrame = State(initialValue: source)
            _opening = State(initialValue: true)
        }
    }

    private var current: PHAsset? {
        guard let index = itemIndices[currentID], items.indices.contains(index) else { return nil }
        return items[index]
    }
    private var transitioning: Bool { opening || closing }
    private var progress: CGFloat {
        min(1, max(0, returnDrag.height / max(180, viewportFrame.height * 0.55)))
    }
    private var chromeOpacity: Double {
        thumbnailFrame != nil || closing ? 0 : Double(max(0, 1 - progress * 3))
    }
    private var backdropOpacity: Double {
        thumbnailFrame != nil || closing ? 0 : Double(1 - progress * 0.88)
    }
    private var chromeVisible: Bool { !transitioning && returnDrag.height == 0 }

    private var position: String {
        guard let index = itemIndices[currentID] else { return "" }
        return L10n.text("\(index + 1) of \(items.count)") + (albumHasMore ? "+" : "")
    }

    private var detailContent: some View {
        ZStack {
            Color.black.opacity(backdropOpacity).ignoresSafeArea()
            VStack(spacing: 16) {
                HStack(spacing: 8) {
                    Button(L10n.text("Done")) { returnToSlot() }
                        .font(.subheadline.weight(.medium))
                        .frame(width: 48, height: 48)
                        .disabled(isDeleting || isRestoring || albumInteractionBusy)
                    if let current {
                        PhotoDateHeader(library: library, asset: current) { infoTarget = MediaSelection(asset: current) }
                            .disabled(albumInteractionBusy)
                            .id(current.localIdentifier)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(L10n.key(section.rawValue)).font(.headline).frame(maxWidth: .infinity)
                    }
                    if section == .kept {
                        // Balance Done so the tappable place/date pill stays centered.
                        Color.clear.frame(width: 48, height: 48).accessibilityHidden(true)
                    } else {
                        PhotoInfoButton {
                            if let current { infoTarget = MediaSelection(asset: current) }
                        }
                        .disabled(current == nil)
                    }
                }.padding(.horizontal, 20)
                    .opacity(chromeOpacity)
                    .allowsHitTesting(chromeVisible)
                if items.isEmpty && album != nil {
                    ProgressView(L10n.text("Loading photos…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    ContentUnavailableView(L10n.text("Returned to Swipe Queue"), systemImage: "checkmark.circle",
                        description: Text(L10n.text("No items remain in this collection. Tap Done to return.")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.identity)
                } else {
                    pager.allowsHitTesting(!albumInteractionBusy)
                }
                viewerActions
                .opacity(chromeOpacity)
                .allowsHitTesting(chromeVisible)
            }
            .padding(.top, screenInsets.top + 16)
            .padding(.bottom, screenInsets.bottom + 16)
            .padding(.leading, screenInsets.leading)
            .padding(.trailing, screenInsets.trailing)
            .disabled(isDeleting || isRestoring || isUpdatingMedia || sharing.isPreparing || transitioning)
            .overlay { if isDeleting { ProgressView(L10n.text("Deleting…")).padding().background(.regularMaterial, in: Capsule()) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: currentID) { _, id in
            zoom = PhotoZoom(); returnDrag = .zero; favoriteFeedback = nil; onPage(id)
            if albumHasMore { Task { await prefetchAlbum() } }
            if let current { UtilityActivity.recordView(current) }
        }
        .onChange(of: pinching) { _, active in
            guard !active else { return }
            pinchEnded = Date()
            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86)) {
                zoom = PhotoZoom()
            }
        }
        .onChange(of: library.reviewRevision) { _, _ in
            guard album == nil, section != .all, !isRestoring else { return }
            items = library.items(in: section)
            itemIndices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.localIdentifier, $0.offset) })
            if itemIndices[currentID] == nil, let first = items.first {
                currentID = first.localIdentifier
            }
        }
    }

    var body: some View {
        let _ = appLanguageLocale
        detailContent
        .onAppear {
            viewerVisible = true
            Task { await PhotoAnalysisGate.shared.setViewer(viewerID, active: true) }
            if let current { UtilityActivity.recordView(current) }
            if albumHasMore { Task { await prefetchAlbum() } }
        }
        .onDisappear {
            viewerVisible = false
            Task { await PhotoAnalysisGate.shared.setViewer(viewerID, active: false) }
        }
        .onChange(of: library.deletionRevision) { old, _ in
            guard album != nil else { return }
            let ids = library.deletedIDs(since: old)
            if albumCanUpdate { removeAlbumItems(ids) } else { albumPendingRemovals.formUnion(ids) }
        }
        .onChange(of: library.libraryChangeRevision) { _, _ in
            if album != nil { albumRefreshNeeded = true }
        }
        .task(id: albumRefreshKey) { await refreshViewerPhotos() }
        .onChange(of: albumCanUpdate) { _, ready in
            if ready && !albumPendingRemovals.isEmpty {
                let ids = albumPendingRemovals; albumPendingRemovals.removeAll(); removeAlbumItems(ids)
            }
        }
        .onChange(of: library.authorization) { _, _ in if album != nil { onClose() } }
        .sheet(item: $infoTarget) { PhotoInformation(library: library, asset: $0.asset) }
        .sheet(item: $queueReturn, onDismiss: {
            if let request = confirmedReturn {
                confirmedReturn = nil
                guard request.assets.first?.localIdentifier == currentID else { return }
                restoreCurrentAndAdvance()
            }
        }) { request in
            QueueReturnConfirmation(count: request.assets.count, isReturnAll: request.isReturnAll) {
                confirmedReturn = request
                queueReturn = nil
            }
        }
        .sheet(item: $albumSelection) { AlbumPicker(library: library, assets: $0.assets) }
        .sheet(item: $sharing.payload, onDismiss: { sharing.cleanUp() }) { payload in
            SystemMediaShare(urls: payload.urls, assetIDs: payload.assetIDs) { sharing.payload = nil }
        }
        .alert(L10n.text("Couldn’t share"), isPresented: Binding(get: { sharing.error != nil }, set: { if !$0 { sharing.error = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { sharing.error = nil }
        } message: { Text(sharing.error ?? L10n.text("Please try again.")) }
        .overlay { if sharing.isPreparing { ProgressView(L10n.text("Preparing to share…")).padding(20).background(.regularMaterial, in: Capsule()) } }
        .fullScreenCover(item: $playing) { VideoPlayback(asset: $0.asset) }
        .confirmationDialog(L10n.text("Delete from Apple Photos?"), isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { selection in
            Button(L10n.text("Delete"), role: .destructive) { deleteItem(selection.asset) }
            Button(L10n.text("Cancel"), role: .cancel) { confirmation = nil }
        } message: { _ in
            Text(L10n.text("This item will be deleted from your iPhone library and synced devices. Apple Photos normally keeps it in Recently Deleted for 30 days."))
        }
        .alert(L10n.text("Couldn’t update item"), isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button(L10n.text("OK"), role: .cancel) { deletionError = nil }
        } message: { Text(deletionError ?? L10n.text("Please try again.")) }
    }

    private var viewerActions: some View {
        VStack(spacing: 10) {
            if section != .all { Text(position).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if album != nil {
                albumActions
            } else if let current {
                HStack(spacing: 4) {
                    if section != .all {
                        Button {
                            requestCurrentReturn()
                        } label: {
                            Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Return to Swipe Queue"))
                        Spacer(minLength: 8)
                    }
                    if section != .removed {
                        Button { toggleViewerFavorite() } label: {
                            Image(systemName: library.isFavorite(current) ? "heart.fill" : "heart")
                                .foregroundStyle(library.isFavorite(current) ? Color.pink : Color.primary)
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(library.isFavorite(current) ? L10n.text("Remove from Favorites") : L10n.text("Add to Favorites"))
                        Spacer(minLength: 8)
                        Button { openAlbumControl() } label: {
                            Image(systemName: "rectangle.stack").frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Manage Albums"))
                        Spacer(minLength: 8)
                        Button { sharing.prepare([current]) } label: {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Share item"))
                        if section == .kept { Spacer(minLength: 8) }
                    }
                    if section != .all {
                        Button(role: .destructive) { confirmation = MediaSelection(asset: current) } label: {
                            Image(systemName: "trash").foregroundStyle(.red).frame(width: 44, height: 44)
                        }.accessibilityLabel(L10n.text("Delete item"))
                    }
                }
                .font(.system(size: 19, weight: .medium)).buttonStyle(.plain).tint(.mint)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .modifier(FloatingTabGlass())
                .frame(maxWidth: section == .kept ? 380 : 180)
            }
        }.padding(.horizontal, 20)
    }

    private func requestCurrentReturn() {
        guard let current, !isRestoring, !isDeleting, !isUpdatingMedia, !sharing.isPreparing else { return }
        if askBeforeQueueReturn { queueReturn = QueueReturnRequest(assets: [current]) }
        else { restoreCurrentAndAdvance() }
    }

    private func restoreCurrentAndAdvance() {
        guard let asset = current, !isRestoring, !isDeleting, !isUpdatingMedia,
              !sharing.isPreparing, !transitioning, confirmation == nil else { return }
        let index = currentIndex
        let nextIndex = index + 1 < items.count ? index + 1 : (index > 0 ? index - 1 : nil)
        let nextID = nextIndex.map { items[$0].localIdentifier }
        let direction: CGFloat = nextIndex.map { $0 < index ? 1 : -1 } ?? -1
        isRestoring = true
        favoriteFeedback = nil
        zoom = PhotoZoom()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22), completionCriteria: .logicallyComplete) {
            pageDrag = direction * max(1, viewportFrame.width)
        } completion: {
            // Keep the outgoing item until its slide finishes, then refresh the
            // collection and pin the viewer to the captured next/previous ID.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                library.restore(asset)
                items = library.items(in: section)
                itemIndices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.localIdentifier, $0.offset) })
                if let nextID, itemIndices[nextID] != nil { currentID = nextID }
                else { currentID = items.first?.localIdentifier ?? "" }
                pageDrag = 0
                returnDrag = .zero
                isRestoring = false
                }
            UIAccessibility.post(notification: .announcement, argument: L10n.text("Returned to Swipe Queue"))
        }
    }

    private func openAlbumControl() {
        guard let current else { return }
        albumSelection = AlbumSelection(assets: [current])
    }

    private func toggleViewerFavorite() {
        guard !albumInteractionBusy, section != .removed, let current, !isUpdatingMedia, !isDeleting, !isRestoring, !sharing.isPreparing, !transitioning,
              returnDrag == .zero, abs(pageDrag) < 1, !pinching else { return }
        isUpdatingMedia = true
        Task { @MainActor in
            do {
                let favorite = try await library.toggleFavorite(current)
                favoriteFeedback = HeartFeedback(favorite: favorite)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { deletionError = error.localizedDescription }
            isUpdatingMedia = false
        }
    }

    private var currentIndex: Int {
        itemIndices[currentID] ?? 0
    }

    private struct Page: Identifiable {
        let asset: PHAsset
        let index: Int
        var id: String { asset.localIdentifier }
    }

    private var nearbyPages: [Page] {
        let media = items
        guard !media.isEmpty else { return [] }
        // Do not compete with the opening animation for PhotoKit or GPU time.
        let radius = opening ? 0 : 1
        let lower = max(0, currentIndex - radius)
        let upper = min(media.count - 1, currentIndex + radius)
        guard lower <= upper else { return [] }
        return (lower...upper).map { Page(asset: media[$0], index: $0) }
    }

    private var pager: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                ForEach(nearbyPages) { entry in
                    detailPage(entry.asset, size: geometry.size)
                        .frame(width: width, height: geometry.size.height)
                        .offset(x: CGFloat(entry.index - currentIndex) * width + pageDrag)
                        .allowsHitTesting(entry.index == currentIndex)
                        .accessibilityHidden(entry.index != currentIndex)
                        .transition(.identity)
                }
            }
            .frame(width: width, height: geometry.size.height)
            // Clip adjacent pages before moving the pager. The image and its
            // overlays stay mounted at a fixed resolution through both gestures.
            .clipped()
            .scaleEffect(photoScale(in: geometry.size))
            .offset(photoOffset(in: geometry.frame(in: .global)))
            .clipShape(gridClip(in: geometry.frame(in: .global)))
            .opacity(closing && thumbnailFrame == nil ? 0 : 1)
            .frame(width: width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onChange(of: dragging) { _, active in
                if !active && dragAxis != nil { resetDrag() }
            }
            .onAppear {
                viewportFrame = geometry.frame(in: .global)
                animateOpening()
            }
            .onChange(of: geometry.frame(in: .global)) { _, frame in
                viewportFrame = frame
                animateOpening()
            }
            .onChange(of: geometry.size) { oldSize, newSize in
                // Keep the current asset and zoomed region, independent of the
                // changed page width. Normal rotation never reopens the viewer.
                zoom.resize(from: oldSize, to: newSize)
                if !isRestoring && !transitioning {
                    pageDrag = 0
                    returnDrag = .zero
                }
            }
            .coordinateSpace(name: "detailViewport")
            .simultaneousGesture(pageGesture(size: geometry.size))
            .simultaneousGesture(TapGesture(count: 2).onEnded { toggleViewerFavorite() })
            .overlay {
                if let favoriteFeedback {
                    HeartCelebration(favorite: favoriteFeedback.favorite).id(favoriteFeedback.id)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay {
                PinchMotionSurface(active: !albumInteractionBusy && !isDeleting && !isRestoring && !isUpdatingMedia && !sharing.isPreparing && !transitioning && confirmation == nil && playing == nil) { motion in
                    if motion.ended { pinching = false }
                    else {
                        pinching = true
                        pageDrag = 0
                        returnDrag = .zero
                        zoom.magnify(motion.scale, anchor: motion.anchor, in: geometry.size, translation: motion.translation)
                    }
                }
            }
            .accessibilityAction(named: Text(L10n.text("Reset zoom"))) { withAnimation { zoom = PhotoZoom() } }
            .accessibilityAction(named: Text(L10n.text("Close photo viewer"))) { returnToSlot() }
            .accessibilityAction(named: Text(L10n.text("Next item"))) { pageBy(1) }
            .accessibilityAction(named: Text(L10n.text("Previous item"))) { pageBy(-1) }
        }
    }

    private func gridClip(in frame: CGRect) -> PhotoGridClip {
        if thumbnailFrame != nil && !slots.viewport.isEmpty {
            return PhotoGridClip(top: slots.viewport.minY - frame.minY, bottom: slots.viewport.maxY - frame.minY)
        }
        return PhotoGridClip(top: -frame.height, bottom: frame.height * 2)
    }

    private func photoScale(in size: CGSize) -> CGFloat {
        guard !reduceMotion else { return 1 }
        guard let slot = thumbnailFrame, let asset = current else {
            return 1 - 0.24 * progress
        }
        // Both grid and viewer aspect-fit the original into different boxes.
        let w = CGFloat(max(1, asset.pixelWidth))
        let h = CGFloat(max(1, asset.pixelHeight))
        let full = min(max(1, size.width - 32) / w, max(1, size.height) / h)
        return min(slot.width / w, slot.height / h) / full
    }

    private func photoOffset(in frame: CGRect) -> CGSize {
        guard !reduceMotion else { return .zero }
        guard let slot = thumbnailFrame else { return returnDrag }
        return CGSize(width: slot.midX - frame.midX, height: slot.midY - frame.midY)
    }

    private func resetDrag() {
        dragAxis = nil
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) {
            pageDrag = 0
            returnDrag = .zero
        }
    }

    private func pageGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("detailViewport"))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard !albumInteractionBusy, !isDeleting, !isRestoring, !isUpdatingMedia, !sharing.isPreparing, !transitioning, confirmation == nil, !pinching, Date().timeIntervalSince(pinchEnded) > 0.12 else { return }
                if zoom.scale > 1.01 { zoom.pan(value.translation, in: size); return }
                let delta = value.translation
                if dragAxis == nil {
                    dragAxis = abs(delta.height) > abs(delta.width) ? .vertical : .horizontal
                }
                if dragAxis == .vertical {
                    let down = max(0, delta.height)
                    returnDrag = CGSize(width: delta.width * min(1, down / 60), height: down)
                } else {
                    let beyondEdge = (currentIndex == 0 && delta.width > 0) || (currentIndex == items.count - 1 && delta.width < 0)
                    pageDrag = beyondEdge ? delta.width * 0.2 : delta.width
                }
            }
            .onEnded { value in
                let axis = dragAxis
                dragAxis = nil
                guard !albumInteractionBusy, !isDeleting, !isRestoring, !isUpdatingMedia, !sharing.isPreparing, !transitioning, confirmation == nil, !pinching, Date().timeIntervalSince(pinchEnded) > 0.12 else { resetDrag(); return }
                if zoom.scale > 1.01 { zoom.finishPan(); return }
                let delta = value.translation
                let predicted = value.predictedEndTranslation
                if axis == .vertical, delta.height > 0, value.velocity.height > -100,
                   progress >= 0.36 || (delta.height > 16 && predicted.height > 155) {
                    returnToSlot()
                } else if axis == .horizontal,
                          abs(delta.width) > 45 || (abs(delta.width) > 20 && abs(predicted.width) > 130) {
                    animatePage(delta.width < 0 ? 1 : -1)
                } else {
                    resetDrag()
                }
            }
    }

    private func animateOpening() {
        guard opening, thumbnailFrame != nil, viewportFrame.width > 32, viewportFrame.height > 0 else { return }
        DispatchQueue.main.async {
            guard opening, thumbnailFrame != nil else { return }
            LaunchDiagnostics.mark("Photo viewer zoom started")
            withAnimation(.smooth(duration: 0.32)) {
                thumbnailFrame = nil
            } completion: {
                opening = false
                LaunchDiagnostics.mark("Photo viewer zoom finished")
            }
        }
    }

    private func returnToSlot() {
        guard !albumInteractionBusy, !isDeleting, !isRestoring, !isUpdatingMedia, !sharing.isPreparing, !transitioning, confirmation == nil else { return }
        Task { await PhotoAnalysisGate.shared.yieldToInteraction() }
        let target: CGRect? = slots.frames[currentID].flatMap { frame in
            !reduceMotion && !frame.isEmpty && slots.viewport.intersects(frame) ? frame : nil
        }
        LaunchDiagnostics.mark(target == nil ? "Photo viewer fade started" : "Photo viewer return started")
        // Animate from the live drag transform. Missing cells and Reduce Motion
        // use a crossfade, including when a lazy grid hasn't laid out a page yet.
        withAnimation(target == nil ? .easeOut(duration: 0.18) : .smooth(duration: 0.31)) {
            closing = true
            thumbnailFrame = target
        } completion: { onClose() }
    }

    private func animatePage(_ step: Int) {
        let next = currentIndex + step
        guard items.indices.contains(next), !albumInteractionBusy, !isDeleting, !isRestoring, !transitioning, confirmation == nil else {
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.92)) { pageDrag = 0 }
            return
        }
        // Commit immediately. The retained page IDs animate their new positions,
        // and a new drag may interrupt this spring without waiting for completion.
        withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.28, dampingFraction: 0.92, blendDuration: 0.08)) {
            currentID = items[next].localIdentifier
            pageDrag = 0
            returnDrag = .zero
        }
    }

    private func pageBy(_ step: Int) {
        animatePage(step)
    }

    private func detailPage(_ asset: PHAsset, size: CGSize) -> some View {
        ZStack {
            AssetThumbnail(asset: asset, target: CGSize(width: 1200, height: 1600), livePlaybackEnabled: asset.localIdentifier == currentID && !transitioning && !pinching && !albumInteractionBusy && !isDeleting && !isRestoring && !isUpdatingMedia && !sharing.isPreparing && infoTarget == nil && albumSelection == nil && confirmation == nil && playing == nil, opening: opening)
                .frame(width: max(0, size.width - 32), height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .scaleEffect(asset.localIdentifier == currentID ? zoom.scale : 1)
                .offset(asset.localIdentifier == currentID ? zoom.offset : .zero)
            if asset.mediaType == .video {
                Button { playing = MediaSelection(asset: asset) } label: {
                    Image(systemName: "play.fill").font(.title)
                        .frame(width: 68, height: 68).background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("Play video"))
            }
        }
    }

    private var albumRefreshKey: Int? {
        guard albumRefreshNeeded, albumCanUpdate, dragAxis == nil, !pinching,
              !albumFetching, !selectingAlbumAction else { return nil }
        return library.libraryChangeRevision
    }

    private var selectingAlbumAction: Bool {
        albumSelection != nil || confirmation != nil || sharing.isPreparing
    }

    @MainActor private func refreshViewerPhotos() async {
        guard let revision = albumRefreshKey, library.hasAccess else { return }
        let ids = items.map(\.localIdentifier)
        let refreshed = await library.utilities.worker.assets(ids)
        guard !Task.isCancelled, albumRefreshKey == revision, library.hasAccess else { return }
        albumRefreshNeeded = false
        let remaining = Set(refreshed.map(\.localIdentifier))
        let missing = Set(ids).subtracting(remaining)
        // Preserve the viewing order even when Photos changes album membership.
        if !missing.isEmpty { removeAlbumItems(missing) }
        if items.map(\.localIdentifier) == refreshed.map(\.localIdentifier) { items = refreshed }
    }

    private var albumInteractionBusy: Bool { albumBusy || albumReconciling }
    private var albumCanUpdate: Bool {
        !albumInteractionBusy && !isUpdatingMedia && infoTarget == nil && playing == nil && !transitioning
    }
    @ViewBuilder private var albumActions: some View {
        if let album, let current {
            HStack(spacing: 12) {
                Button { toggleViewerFavorite() } label: {
                    Image(systemName: library.isFavorite(current) ? "heart.fill" : "heart")
                        .foregroundStyle(library.isFavorite(current) ? Color.pink : Color.primary)
                        .frame(width: 48, height: 48).modifier(FloatingTabGlass())
                }
                .buttonStyle(.plain).disabled(isUpdatingMedia || albumInteractionBusy)
                .accessibilityLabel(library.isFavorite(current) ? L10n.text("Remove from Favorites") : L10n.text("Add to Favorites"))
                LibraryMediaActionBar(library: library, assets: [current], manageMemberships: true, sourceAlbum: album.sourceAlbum,
                    busyChanged: { albumBusy = $0 }, deleted: removeAlbumItems,
                    albumsChanged: { Task { await reconcileAlbumSource() } }, removedFromAlbum: removeAlbumItems)
                    .id(current.localIdentifier).disabled(isUpdatingMedia || albumReconciling)
            }
        }
    }
    @MainActor private func prefetchAlbum() async {
        guard let album, !albumFetching, viewerVisible, library.hasAccess else { return }
        albumFetching = true
        defer { albumFetching = false }
        while albumHasMore && viewerVisible && (items.isEmpty || currentIndex >= items.count - 4) {
            let page = await album.loadMore()
            guard library.hasAccess else { onClose(); return }
            var known = Set(items.map(\.localIdentifier))
            let additions = page.assets.filter { !albumRemovedIDs.contains($0.localIdentifier) && known.insert($0.localIdentifier).inserted }
            items.append(contentsOf: additions)
            itemIndices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.localIdentifier, $0.offset) })
            albumHasMore = page.hasMore
            if itemIndices[currentID] == nil, let first = items.first { currentID = first.localIdentifier }
            if additions.isEmpty && albumHasMore {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        if items.isEmpty && !albumHasMore { onClose() }
    }
    private func removeAlbumItems(_ ids: Set<String>) {
        guard let album else { return }
        let fresh = ids.subtracting(albumRemovedIDs)
        guard !fresh.isEmpty else { return }
        let oldIndex = currentIndex
        albumRemovedIDs.formUnion(fresh); album.sourceRemoved(fresh)
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            items.removeAll { fresh.contains($0.localIdentifier) }
            itemIndices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.localIdentifier, $0.offset) })
            if itemIndices[currentID] == nil, !items.isEmpty { currentID = items[min(oldIndex, items.count - 1)].localIdentifier }
            pageDrag = 0; returnDrag = .zero; zoom = PhotoZoom()
        }
        if items.isEmpty && !albumHasMore { onClose() }
        else { Task { await prefetchAlbum() } }
    }
    @MainActor private func reconcileAlbumSource() async {
        guard let source = album?.sourceAlbum, !albumReconciling else { return }
        albumReconciling = true
        defer { albumReconciling = false }
        let snapshot = items
        let members = await AlbumContentsPager().currentMembers(snapshot, in: source)
        removeAlbumItems(Set(snapshot.map(\.localIdentifier)).subtracting(members))
    }

    private func deleteItem(_ asset: PHAsset) {
        guard !isDeleting, section == .kept || section == .removed else { return }
        isDeleting = true
        confirmation = nil
        Task { @MainActor in
            do {
                try await library.deleteReviewed([asset], from: section)
                onClose()
            } catch { deletionError = error.localizedDescription }
            isDeleting = false
        }
    }
}

private enum PhotoPlaceNames {
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        return cache
    }()

    static func key(_ location: CLLocation) -> String {
        String(format: "%.5f,%.5f", location.coordinate.latitude, location.coordinate.longitude)
    }

    static func cached(_ location: CLLocation) -> String? {
        cache.object(forKey: key(location) as NSString).map { $0 as String }
    }

    static func name(_ location: CLLocation) async -> String? {
        if let cached = cached(location) { return cached }
        let geocoder = CLGeocoder()
        let places = try? await geocoder.reverseGeocodeLocation(location)
        guard !Task.isCancelled, let place = places?.first else { return nil }
        let name = place.subLocality ?? place.locality ?? place.administrativeArea ?? place.country
        if let name { cache.setObject(name as NSString, forKey: key(location) as NSString) }
        return name
    }
}

/// Compact information action used on the card and collection viewer.
private struct PhotoInfoButton: View {
    @Environment(\.locale) private var appLanguageLocale
    let action: () -> Void
    var body: some View {
        let _ = appLanguageLocale
        Button(action: action) {
            Image(systemName: "info.circle")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 48, height: 48)
                .modifier(FloatingTabGlass())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Photo information"))
        .accessibilityHint(L10n.text("Show file details, date, camera and location"))
    }
}

private struct PhotoDateHeader: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let asset: PHAsset
    let showInfo: () -> Void
    @State private var place: String?

    private var location: CLLocation? { library.location(for: asset) }
    private var lookupID: String { asset.localIdentifier + (location.map(PhotoPlaceNames.key) ?? "none") }
    private var dateLabel: String {
        guard let date = asset.creationDate else { return L10n.text("Date unavailable") }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    var body: some View {
        let _ = appLanguageLocale
        Button(action: showInfo) {
            VStack(spacing: 3) {
                Text(place ?? (asset.mediaType == .video ? L10n.text("Video") : L10n.text("Photo")))
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(dateLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .modifier(FloatingTabGlass())
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .accessibilityHint(L10n.text("Show photo information"))
        .task(id: lookupID) {
            place = location.flatMap(PhotoPlaceNames.cached)
            if let location {
                let result = await PhotoPlaceNames.name(location)
                if !Task.isCancelled { place = result }
            }
        }
    }
}

private struct PhotoMetadata {
    var filename: String
    var format: String
    var kind: String
    var camera: String?
    var lens: String?
    var exposure: String?
    var bytes: Int64?
    var loadWarning: String?

    static func load(_ asset: PHAsset) async -> PhotoMetadata {
        let resource = PHAssetResource.assetResources(for: asset).first { $0.type == .photo || $0.type == .video }
        let format = resource.flatMap { UTType($0.uniformTypeIdentifier)?.preferredFilenameExtension }?.uppercased() ?? L10n.text("Unknown")
        let kind: String
        if asset.mediaType == .video { kind = L10n.text("Video") }
        else if asset.mediaSubtypes.contains(.photoScreenshot) { kind = L10n.text("Screenshot") }
        else if asset.mediaSubtypes.contains(.photoLive) { kind = L10n.text("Live Photo") }
        else if asset.mediaSubtypes.contains(.photoPanorama) { kind = L10n.text("Panorama") }
        else { kind = L10n.text("Photo") }
        var info = PhotoMetadata(filename: resource?.originalFilename ?? L10n.text("Unnamed item"), format: format, kind: kind)
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { _ in false }
        let input: PHContentEditingInput? = await withCheckedContinuation { continuation in
            asset.requestContentEditingInput(with: options) { input, _ in continuation.resume(returning: input) }
        }
        guard !Task.isCancelled else { return info }
        guard let input else {
            info.loadWarning = L10n.text("Some file details could not be loaded. iCloud media may need an Internet connection.")
            return info
        }
        if let url = input.fullSizeImageURL {
            let detail = await Task.detached(priority: .userInitiated) { readImage(url) }.value
            info.camera = detail.camera
            info.lens = detail.lens
            info.exposure = detail.exposure
            info.bytes = detail.bytes
        } else if let video = input.audiovisualAsset {
            if let url = (video as? AVURLAsset)?.url {
                info.bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            }
            let metadata = (try? await video.load(.metadata)) ?? []
            var make: String?
            var model: String?
            for item in metadata {
                let identifier = item.identifier?.rawValue ?? ""
                if identifier == "mdta/com.apple.quicktime.make" { make = try? await item.load(.stringValue) }
                if identifier == "mdta/com.apple.quicktime.model" { model = try? await item.load(.stringValue) }
            }
            let camera = [make, model].compactMap { $0 }.joined(separator: " ")
            info.camera = camera.isEmpty ? nil : camera
        }
        return info
    }

    private static func readImage(_ url: URL) -> PhotoMetadata {
        var detail = PhotoMetadata(filename: "", format: "", kind: "")
        detail.bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return detail }
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let camera = [tiff[kCGImagePropertyTIFFMake as String] as? String, tiff[kCGImagePropertyTIFFModel as String] as? String]
            .compactMap { $0 }.joined(separator: " ")
        detail.camera = camera.isEmpty ? nil : camera
        detail.lens = exif[kCGImagePropertyExifLensModel as String] as? String
        var settings: [String] = []
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first { settings.append("ISO \(iso)") }
        if let aperture = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { settings.append(String(format: "ƒ/%.1f", aperture.doubleValue)) }
        if let seconds = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber, seconds.doubleValue > 0 {
            settings.append(seconds.doubleValue < 1 ? String(format: "1/%.0f s", 1 / seconds.doubleValue) : String(format: "%.1f s", seconds.doubleValue))
        }
        if let focal = exif[kCGImagePropertyExifFocalLength as String] as? NSNumber { settings.append(String(format: "%.1f mm", focal.doubleValue)) }
        detail.exposure = settings.isEmpty ? nil : settings.joined(separator: " · ")
        return detail
    }
}

private struct PhotoInformation: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let asset: PHAsset
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: PhotoMetadata?
    @State private var showLocationEditor = false
    @State private var place: String?
    private var location: CLLocation? { library.location(for: asset) }
    private var locationKey: String { location.map(PhotoPlaceNames.key) ?? "none" }

    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            List {
                Section(L10n.text("Date & File")) {
                    if let date = asset.creationDate {
                        Text(date.formatted(Date.FormatStyle(date: .complete, time: .shortened).locale(L10n.locale))).font(.subheadline)
                    } else { Text(L10n.text("Date unavailable")).foregroundStyle(.secondary) }
                    if let metadata {
                        LabeledContent(L10n.text("Filename"), value: metadata.filename)
                        LabeledContent(L10n.text("Type"), value: metadata.kind)
                        LabeledContent(L10n.text("Format"), value: metadata.format)
                        if let bytes = metadata.bytes {
                            LabeledContent(L10n.text("File size"), value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        }
                    } else { ProgressView(L10n.text("Reading file details…")) }
                    LabeledContent(L10n.text("Dimensions"), value: "\(asset.pixelWidth) × \(asset.pixelHeight)")
                    LabeledContent("Resolution", value: String(format: "%.1f MP", Double(asset.pixelWidth) * Double(asset.pixelHeight) / 1_000_000))
                    if asset.mediaType == .video {
                        LabeledContent("Duration", value: String(format: "%d:%02d", Int(asset.duration) / 60, Int(asset.duration) % 60))
                    }
                }
                Section(L10n.text("Camera")) {
                    Text(metadata?.camera ?? L10n.text("Camera information unavailable")).font(.subheadline)
                    Text(metadata?.lens ?? L10n.text("No lens information")).font(.subheadline).foregroundStyle(.secondary)
                    if let exposure = metadata?.exposure { Text(exposure).font(.caption.monospacedDigit()) }
                }
                Section {
                    if let location {
                        if let place { Text(place).font(.subheadline.weight(.medium)) }
                        PhotoLocationMap(location: location, title: place ?? L10n.text("Photo location")).frame(height: 180)
                        Text(String(format: "%.5f, %.5f", location.coordinate.latitude, location.coordinate.longitude))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button(location == nil ? L10n.text("Add a Location") : L10n.text("Change Location"), systemImage: "mappin.and.ellipse") {
                        showLocationEditor = true
                    }
                } header: { Text(L10n.text("Location")) }
                  footer: { Text(L10n.text("Saving changes the location of this item in Apple Photos, including its synced library. It does not use your current device location.")) }
                if let warning = metadata?.loadWarning {
                    Section { Text(warning).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.text("Information")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .task(id: asset.localIdentifier) { metadata = await PhotoMetadata.load(asset) }
        .task(id: locationKey) {
            place = location.flatMap(PhotoPlaceNames.cached)
            if let location {
                let name = await PhotoPlaceNames.name(location)
                if !Task.isCancelled { place = name }
            }
        }
        .sheet(isPresented: $showLocationEditor) { PhotoLocationEditor(library: library, asset: asset) }
    }
}

private struct PhotoLocationMap: View {
    @Environment(\.locale) private var appLanguageLocale
    let location: CLLocation
    let title: String
    var body: some View {
        let _ = appLanguageLocale
        Map(initialPosition: .region(MKCoordinateRegion(center: location.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))) {
            Marker(title, coordinate: location.coordinate)
        }
        .id(PhotoPlaceNames.key(location)).allowsHitTesting(false)
    }
}

private struct PhotoLocationEditor: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let asset: PHAsset
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var selected: MKMapItem?
    @State private var isSearching = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        let _ = appLanguageLocale
        NavigationStack {
            List {
                if let selected {
                    Section(L10n.text("Selected Place")) {
                        Text(selected.name ?? L10n.text("Location")).font(.headline)
                        if let address = selected.placemark.title { Text(address).font(.caption).foregroundStyle(.secondary) }
                        PhotoLocationMap(location: CLLocation(latitude: selected.placemark.coordinate.latitude, longitude: selected.placemark.coordinate.longitude), title: selected.name ?? L10n.text("Location"))
                            .frame(height: 180)
                        Button(L10n.text("Save Location to Photo")) { save(selected) }.fontWeight(.semibold)
                    }
                }
                if isSearching { ProgressView(L10n.text("Searching…")) }
                Section(L10n.text("Search Results")) {
                    ForEach(Array(results.enumerated()), id: \.offset) { entry in
                        Button { selected = entry.element } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.element.name ?? L10n.text("Place")).foregroundStyle(.primary)
                                Text(entry.element.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if results.isEmpty && !isSearching {
                        Text(query.isEmpty ? L10n.text("Search for a city, street, or place.") : L10n.text("No results yet. Try a different place name."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $query, prompt: L10n.text("Search for a place"))
            .navigationTitle(L10n.text("Photo Location")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(isSaving) } }
            .disabled(isSaving)
            .overlay { if isSaving { ProgressView(L10n.text("Saving location…")).padding(20).background(.regularMaterial, in: Capsule()) } }
        }
        .interactiveDismissDisabled(isSaving)
        .preferredColorScheme(.dark)
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2 else { results = []; isSearching = false; return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            selected = nil
            isSearching = true
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = [.address, .pointOfInterest]
            if let location = library.location(for: asset) {
                request.region = MKCoordinateRegion(center: location.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5))
            }
            do {
                let response = try await MKLocalSearch(request: request).start()
                if !Task.isCancelled { results = response.mapItems; isSearching = false }
            } catch {
                if !Task.isCancelled { results = []; isSearching = false; errorMessage = error.localizedDescription }
            }
        }
        .alert(L10n.text("Couldn’t update location"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? L10n.text("Please try again.")) }
    }

    private func save(_ item: MKMapItem) {
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            do {
                let coordinate = item.placemark.coordinate
                try await library.setLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), for: asset)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
            isSaving = false
        }
    }
}

private struct QueueReturnRequest: Identifiable {
    let id = UUID()
    let assets: [PHAsset]
    var isReturnAll = false
}

private struct QueueReturnConfirmation: View {
    @Environment(\.locale) private var appLanguageLocale
    let count: Int
    var isReturnAll = false
    var collectionTitle: String? = nil
    let onConfirm: () -> Void
    @AppStorage(AppPreferences.confirmQueueReturn) private var askBeforeQueueReturn = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var dontShowNextTime = false

    var body: some View {
        let _ = appLanguageLocale
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 28, weight: .medium)).foregroundStyle(.mint)
                if let collectionTitle {
                    Text(collectionTitle).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Text(isReturnAll ? L10n.text("Return all \(count) items?") : (count == 1 ? L10n.text("Return to Swipe Queue?") : L10n.text("Return \(count) items to Swipe Queue?")))
                    .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                Text(L10n.text("You can review \(count == 1 ? L10n.text("this item") : L10n.text("these items")) again. Albums, Favorites, and originals in Apple Photos stay unchanged."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Toggle(L10n.text("Don’t show next time"), isOn: $dontShowNextTime)
                    .font(.subheadline).tint(.mint)
                Button {
                    if dontShowNextTime { askBeforeQueueReturn = false }
                    onConfirm()
                } label: {
                    Text(isReturnAll ? L10n.text("Return All to Queue") : L10n.text("Return to Swipe Queue")).font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 50).padding(.horizontal, 12)
                        .foregroundStyle(.black).background(Color.mint, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(count == 0)
                Button(L10n.text("Cancel"), role: .cancel) { dismiss() }.font(.subheadline)
            }.padding(24)
        }
        .presentationDetents(typeSize.isAccessibilitySize || verticalSizeClass == .compact ? [.large] : [.fraction(0.65), .large])
        .presentationBackground(.ultraThinMaterial)
        .presentationCornerRadius(32)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}

private struct AlbumSelection: Identifiable {
    let id = UUID()
    let assets: [PHAsset]
}

private struct MediaSharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
    let assetIDs: [String]
}

@MainActor
private final class MediaSharePreparation: ObservableObject {
    @Published var payload: MediaSharePayload?
    @Published var isPreparing = false
    @Published var error: String?
    private var directory: URL?

    func prepare(_ assets: [PHAsset]) {
        guard !isPreparing, payload == nil, !assets.isEmpty else { return }
        cleanUp()
        error = nil
        isPreparing = true
        var ids: Set<String> = []
        let unique = assets.filter { ids.insert($0.localIdentifier).inserted }
        Task { @MainActor in
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoCleaner-Share-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                directory = folder
                var urls: [URL] = []
                for (index, asset) in unique.enumerated() {
                    let resources = PHAssetResource.assetResources(for: asset)
                    let preferred: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
                    let fallback: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
                    guard let resource = resources.first(where: { $0.type == preferred }) ?? resources.first(where: { $0.type == fallback }) else {
                        throw NSError(domain: "PhotoCleaner", code: 10, userInfo: [NSLocalizedDescriptionKey: L10n.text("One of these items could not be prepared for sharing.")])
                    }
                    let name = URL(fileURLWithPath: resource.originalFilename).lastPathComponent
                    let url = folder.appendingPathComponent("\(index)-\(name)")
                    let options = PHAssetResourceRequestOptions()
                    options.isNetworkAccessAllowed = true
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                            if let error { continuation.resume(throwing: error) }
                            else { continuation.resume(returning: ()) }
                        }
                    }
                    urls.append(url)
                }
                payload = MediaSharePayload(urls: urls, assetIDs: unique.map(\.localIdentifier))
            } catch {
                cleanUp()
                self.error = error.localizedDescription
            }
            isPreparing = false
        }
    }

    func cleanUp() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
}

private struct SystemMediaShare: UIViewControllerRepresentable {
    let urls: [URL]
    let assetIDs: [String]
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            DispatchQueue.main.async {
                if completed && error == nil {
                    NotificationCenter.default.post(name: UtilityActivity.shared, object: nil, userInfo: ["ids": assetIDs])
                }
                onFinish()
            }
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct AlbumDestination: Identifiable {
    let album: PHAssetCollection
    var id: String { album.localIdentifier }
}

private struct AlbumOverview {
    let albums: [PHAssetCollection]
    let counts: [String: Int]

    static func load(assetIDs: Set<String>) async -> AlbumOverview {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]
            let fetched = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options)
            var albums: [PHAssetCollection] = []
            var counts: [String: Int] = [:]
            fetched.enumerateObjects { album, _, stop in
                guard !Task.isCancelled else { stop.pointee = true; return }
                albums.append(album)
                if !assetIDs.isEmpty {
                    let members = PHAsset.fetchAssets(in: album, options: nil)
                    var count = 0
                    members.enumerateObjects { asset, _, stop in
                        if assetIDs.contains(asset.localIdentifier) { count += 1 }
                        if count == assetIDs.count { stop.pointee = true }
                    }
                    counts[album.localIdentifier] = count
                }
            }
            return AlbumOverview(albums: albums, counts: counts)
        }.value
    }
}

private struct AlbumAddConfirmation: View {
    @Environment(\.locale) private var appLanguageLocale
    let name: String
    let count: Int
    let confirm: () -> Void
    @AppStorage(AppPreferences.confirmAlbumAdd) private var askBeforeAlbumAdd = true
    @Environment(\.dismiss) private var dismiss
    @State private var dontShowNextTime = false

    var body: some View {
        let _ = appLanguageLocale
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "rectangle.stack.badge.plus").font(.title).foregroundStyle(.mint)
                Text(L10n.text("Add to “\(name)”?")).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                Text(L10n.text("Add \(count) selected item(s). Items already in this album will be skipped. Other albums stay unchanged."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Toggle(L10n.text("Don’t show next time"), isOn: $dontShowNextTime).font(.subheadline).tint(.mint)
                Button {
                    if dontShowNextTime { askBeforeAlbumAdd = false }
                    confirm()
                } label: {
                    Text(L10n.text("Add to Album")).font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                Button(L10n.text("Cancel"), role: .cancel) { dismiss() }
            }.padding(24)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}

// Keep the row padding inside the button so the margins and spacer accept taps.
private struct AlbumRowLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
    }
}

private struct AlbumPicker: View {
    @Environment(\.locale) private var appLanguageLocale
    @ObservedObject var library: PhotoLibrary
    let assets: [PHAsset]
    let markKept: Bool
    let manageMemberships: Bool
    @AppStorage(AppPreferences.confirmAlbumAdd) private var askBeforeAlbumAdd = true
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [PHAssetCollection] = []
    @State private var counts: [String: Int] = [:]
    @State private var isLoading = true
    @State private var creating = false
    @State private var title = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var addRequest: AlbumDestination?
    @State private var confirmedAdd: AlbumDestination?
    @State private var removeRequest: AlbumDestination?

    init(library: PhotoLibrary, asset: PHAsset) {
        self.library = library
        self.assets = [asset]
        self.markKept = true
        self.manageMemberships = false
    }

    init(library: PhotoLibrary, assets: [PHAsset], manageMemberships: Bool = true) {
        self.library = library
        var ids: Set<String> = []
        let unique = assets.filter { ids.insert($0.localIdentifier).inserted }
        self.assets = unique
        self.markKept = false
        self.manageMemberships = manageMemberships && unique.count == 1
    }

    private var savedAlbums: [PHAssetCollection] {
        albums.filter { (counts[$0.localIdentifier] ?? 0) > 0 }
    }
    private var availableAlbums: [PHAssetCollection] {
        albums.filter { $0.canPerform(.addContent) && (!manageMemberships || (counts[$0.localIdentifier] ?? 0) == 0) }
    }

    var body: some View {
        let _ = appLanguageLocale
        albumList
            .sheet(item: $addRequest, onDismiss: {
                if let request = confirmedAdd {
                    confirmedAdd = nil
                    save(to: request.album)
                }
            }) { request in
                AlbumAddConfirmation(name: request.album.localizedTitle ?? L10n.text("Album"), count: assets.count) {
                    confirmedAdd = request
                    addRequest = nil
                }
            }
            .confirmationDialog(L10n.text("Remove from album?"), isPresented: Binding(
                get: { removeRequest != nil }, set: { if !$0 { removeRequest = nil } }
            ), titleVisibility: .visible, presenting: removeRequest) { request in
                Button(L10n.text("Remove from Album"), role: .destructive) { remove(from: request.album) }
                Button(L10n.text("Cancel"), role: .cancel) { removeRequest = nil }
            } message: { request in
                Text(L10n.text("Remove this item from “\(request.album.localizedTitle ?? L10n.text("Album"))”? It will remain in Kept, Apple Photos, and its other albums."))
            }
            .alert(L10n.text("New Album"), isPresented: $creating) {
                TextField(L10n.text("Album name"), text: $title)
                Button(L10n.text("Create & Add")) { save(to: nil) }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: { Text(L10n.text("Create a uniquely named album and add the selected items. Capitalization does not make a name unique.")) }
            .alert(L10n.text("Couldn’t update album"), isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button(L10n.text("OK"), role: .cancel) { errorMessage = nil }
            } message: { Text(errorMessage ?? L10n.text("Please try again.")) }
    }

    private var albumList: some View {
        NavigationStack {
            List {
                if manageMemberships {
                    Section(L10n.text("Saved Albums")) {
                        if savedAlbums.isEmpty && !isLoading {
                            Text(L10n.text("Not saved to an album yet")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(savedAlbums, id: \.localIdentifier) { album in
                            HStack(spacing: 14) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                                Text(album.localizedTitle ?? L10n.text("Untitled Album"))
                                Spacer()
                                Button(role: .destructive) { removeRequest = AlbumDestination(album: album) } label: {
                                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain).foregroundStyle(.red)
                                .disabled(!album.canPerform(.removeContent))
                                .accessibilityLabel(L10n.text("Remove from \(album.localizedTitle ?? L10n.text("album"))"))
                            }
                        }
                    }
                }
                Section {
                    Button { title = ""; creating = true } label: {
                        Label(L10n.text("New Album"), systemImage: "plus")
                            .foregroundStyle(.mint)
                            .modifier(AlbumRowLabel())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                }
                Section(manageMemberships ? L10n.text("Other Albums") : L10n.text("Albums")) {
                    ForEach(availableAlbums, id: \.localIdentifier) { album in
                        Button { requestAdd(to: album) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.stack").foregroundStyle(.secondary)
                                Text(album.localizedTitle ?? L10n.text("Untitled Album")).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus").font(.caption).foregroundStyle(.mint)
                            }
                            .modifier(AlbumRowLabel())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                    }
                    if availableAlbums.isEmpty && !isLoading {
                        Text(L10n.text("Create an album to add your items.")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(manageMemberships ? L10n.text("Albums") : L10n.text("Add to Album"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() }.disabled(isSaving) } }
            .disabled(isSaving || isLoading)
            .overlay {
                if isSaving || (isLoading && albums.isEmpty) {
                    ProgressView(isSaving ? L10n.text("Saving…") : L10n.text("Loading albums…"))
                        .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let notice {
                    Label(notice, systemImage: "checkmark")
                        .font(.caption.weight(.medium)).multilineTextAlignment(.center)
                        .padding(14).frame(maxWidth: .infinity)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(16)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isSaving)
        .task { await reloadAlbums() }
        .task(id: notice) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            notice = nil
        }
    }

    private func reloadAlbums() async {
        isLoading = true
        // Selection mode never loads or exposes individual photo memberships.
        let overview = await AlbumOverview.load(assetIDs: manageMemberships ? Set(assets.map(\.localIdentifier)) : [])
        guard !Task.isCancelled else { return }
        albums = overview.albums
        counts = overview.counts
        isLoading = false
    }

    private func requestAdd(to album: PHAssetCollection) {
        guard !isSaving, !isLoading else { return }
        if askBeforeAlbumAdd { addRequest = AlbumDestination(album: album) }
        else { save(to: album) }
    }

    private func save(to album: PHAssetCollection?) {
        guard !isSaving else { return }
        let name = album?.localizedTitle ?? title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isSaving = true
        Task { @MainActor in
            do {
                let added: Int
                if let album { added = try await library.add(assets, to: album, recordReviewUndo: markKept) }
                else {
                    try await library.createAlbum(named: name, adding: assets, recordReviewUndo: markKept)
                    added = assets.count
                }
                if markKept { for asset in assets { library.decide(asset, section: .kept) } }
                let skipped = assets.count - added
                notice = added == 0 ? L10n.text("Already in \(name)") : L10n.text("Added to \(name)") + (skipped > 0 ? L10n.text(" · \(skipped) already there") : "")
                await reloadAlbums()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if markKept {
                    try? await Task.sleep(for: .milliseconds(650))
                    dismiss()
                }
            } catch { errorMessage = error.localizedDescription }
            isSaving = false
        }
    }

    private func remove(from album: PHAssetCollection) {
        guard manageMemberships, !isSaving else { return }
        isSaving = true
        removeRequest = nil
        Task { @MainActor in
            do {
                _ = try await library.remove(assets, from: album)
                notice = L10n.text("Removed from \(album.localizedTitle ?? L10n.text("Album"))")
                await reloadAlbums()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { errorMessage = error.localizedDescription }
            isSaving = false
        }
    }
}

private struct HeartFeedback: Identifiable {
    let id = UUID()
    let favorite: Bool
}

private struct HeartCelebration: View {
    @Environment(\.locale) private var appLanguageLocale
    let favorite: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var faded = false

    var body: some View {
        let _ = appLanguageLocale
        VStack(spacing: 12) {
            ZStack {
                if favorite && !reduceMotion {
                    ForEach(0..<6) { index in
                        Image(systemName: "sparkle")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.pink.opacity(0.8))
                            .offset(x: appeared ? cos(Double(index) * .pi / 3) * 75 : 0,
                                    y: appeared ? sin(Double(index) * .pi / 3) * 75 : 0)
                    }
                }
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.system(size: 76, weight: .semibold))
                    .foregroundStyle(favorite ? Color.pink : Color.mint)
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
            Text(favorite ? L10n.text("Added to Favorites") : L10n.text("Favorite removed"))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .scaleEffect(reduceMotion ? 1 : (appeared ? (faded && !favorite ? 0.8 : 1) : 0.35))
        .offset(y: reduceMotion ? 0 : (faded ? -32 : 0))
        .opacity(appeared && !faded ? 1 : 0)
        .task {
            withAnimation(reduceMotion ? .easeIn(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.6)) {
                appeared = true
            }
            do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
            withAnimation(.easeOut(duration: 0.3)) { faded = true }
        }
    }
}

struct TabPageTitle: View {
    @Environment(\.locale) private var appLanguageLocale
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let title: String
    var body: some View {
        let _ = appLanguageLocale
        Text(title)
            .font(.system(verticalSizeClass == .compact ? .title2 : .largeTitle, design: .rounded, weight: .semibold))
            .tracking(-0.8)
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct FloatingTabGlass: ViewModifier {
    @Environment(\.locale) private var appLanguageLocale
    var interactive = false
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive { content.glassEffect(.regular.interactive(), in: Capsule()) }
            else { content.glassEffect(.regular, in: Capsule()) }
        } else { fallback(content) }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content.background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
    }
}
