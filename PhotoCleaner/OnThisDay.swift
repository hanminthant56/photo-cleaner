import Foundation

enum SwipeMediaType: Equatable { case photo, video, other }

enum SwipeModeGroup: String, CaseIterable, Identifiable {
    case browse = "Browse", revisit = "Revisit"
    var id: String { rawValue }
    var modes: [SwipeReviewMode] { SwipeReviewMode.allCases.filter { $0.group == self } }
}

enum SwipeReviewMode: String, CaseIterable, Identifiable {
    case all = "All Photos"
    case photos = "Photos"
    case videos = "Videos"
    case screenCaptures = "Screen Captures"
    case onThisDay = "Date Rewind"
    case weekAgo = "Week Rewind"
    var id: String { rawValue }
    var usesDateScope: Bool { self == .onThisDay || self == .weekAgo }
    var group: SwipeModeGroup { usesDateScope ? .revisit : .browse }
    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .photos: return "photo"
        case .videos: return "play.rectangle"
        case .screenCaptures: return "viewfinder"
        case .onThisDay: return "calendar"
        case .weekAgo: return "clock.arrow.circlepath"
        }
    }
    var detail: String {
        switch self {
        case .all: return L10n.text("Everything waiting to be reviewed.")
        case .photos: return L10n.text("Photos, including Live Photos.")
        case .videos: return L10n.text("Videos, including screen recordings.")
        case .screenCaptures: return L10n.text("Screenshots and screen recordings.")
        case .onThisDay: return L10n.text("Revisit this date across the years, with a fresh review each year.")
        case .weekAgo: return L10n.text("Review the previous seven days, excluding today.")
        }
    }

    func includes(media: SwipeMediaType, isScreenshot: Bool = false, isScreenRecording: Bool = false) -> Bool {
        switch self {
        case .photos: return media == .photo
        case .videos: return media == .video
        case .screenCaptures: return (media == .photo && isScreenshot) || (media == .video && isScreenRecording)
        case .all, .onThisDay, .weekAgo: return media == .photo || media == .video
        }
    }

    func reviewKey(for today: OnThisDayScope, captureDate: Date? = nil) -> String? {
        switch self {
        case .all, .photos, .videos, .screenCaptures: return nil
        case .onThisDay: return today.key // Existing saved progress remains valid.
        case .weekAgo:
            guard let captureDate, today.matchesPreviousWeek(captureDate) else { return nil }
            return OnThisDayScope(now: captureDate, timeZone: today.timeZone).key + "/week"
        }
    }

    func needsReview(id: String, captureDate: Date?, today: OnThisDayScope, history: [String: Set<String>]) -> Bool {
        guard let key = reviewKey(for: today, captureDate: captureDate) else { return false }
        let matches = self == .weekAgo ? today.matchesPreviousWeek(captureDate) : today.matches(captureDate)
        return matches && !(history[key]?.contains(id) ?? false)
    }
}

/// The review key uses today's year, not the capture year. Gregorian month/day
/// matching uses the phone's time zone, including DST and leap-day validation.
struct OnThisDayScope: Equatable {
    let year: Int
    let month: Int
    let day: Int
    let timeZone: TimeZone

    init(now: Date = Date(), timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        year = parts.year!; month = parts.month!; day = parts.day!
        self.timeZone = timeZone
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
    var startOfDay: Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
    /// The previous seven complete local calendar days; today is excluded.
    var previousWeek: DateInterval {
        DateInterval(start: calendar.date(byAdding: .day, value: -7, to: startOfDay)!, end: startOfDay)
    }
    func matchesPreviousWeek(_ date: Date?) -> Bool {
        guard let date else { return false }
        let range = previousWeek
        return date >= range.start && date < range.end
    }
    var previousWeekLabel: String {
        let formatter = DateIntervalFormatter()
        formatter.locale = L10n.locale
        formatter.calendar = calendar; formatter.timeZone = timeZone
        formatter.dateStyle = .medium; formatter.timeStyle = .none
        let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfDay)!
        return formatter.string(from: previousWeek.start, to: yesterday)
    }

    /// Capture-day keys preserve progress as the rolling window advances.
    /// Retain week marks across January's boundary but discard expired days.
    func retainedHistory<Value>(_ history: [String: Value]) -> [String: Value] {
        let weekKeys = Set((1...7).map { offset in
            let date = calendar.date(byAdding: .day, value: -offset, to: startOfDay)!
            return OnThisDayScope(now: date, timeZone: timeZone).key + "/week"
        })
        return history.filter { key, _ in
            key.hasSuffix("/week") ? weekKeys.contains(key) : key.hasPrefix(yearPrefix)
        }
    }

    var key: String { String(format: "%04d-%02d-%02d", year, month, day) }
    var yearPrefix: String { String(format: "%04d-", year) }
    func captureLabel(_ date: Date?) -> String {
        guard let date else { return L10n.text("Date unavailable") }
        let capture = OnThisDayScope(now: date, timeZone: timeZone)
        return "\(capture.displayDate) · \(capture.year)"
    }

    var displayDate: String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.calendar = calendar; formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMd")
        return formatter.string(from: startOfDay)
    }

    func matches(_ date: Date?) -> Bool {
        guard let date else { return false }
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == month && parts.day == day
    }

    func intervals(earliest: Date, latest: Date) -> [DateInterval] {
        let first = calendar.component(.year, from: earliest)
        let last = calendar.component(.year, from: latest)
        guard first <= last else { return [] }
        return (first...last).compactMap { captureYear in
            guard let start = calendar.date(from: DateComponents(year: captureYear, month: month, day: day)),
                  calendar.component(.month, from: start) == month,
                  calendar.component(.day, from: start) == day,
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return DateInterval(start: start, end: end)
        }
    }

    func needsReview(id: String, captureDate: Date?, history: [String: Set<String>]) -> Bool {
        matches(captureDate) && !(history[key]?.contains(id) ?? false)
    }
}

/// Applies only the changed edge of a range. Reversal restores the original
/// selection, supporting both selecting and deselecting without full-grid scans.
enum GridSelectionPolicy {
    static func paint(current: Set<String>, baseline: Set<String>, ids: [String], anchor: Int,
                      previous: Int?, end: Int, adding: Bool) -> Set<String> {
        guard ids.indices.contains(anchor), ids.indices.contains(end) else { return current }
        let range = min(anchor, end)...max(anchor, end)
        let old = previous.map { min(anchor, $0)...max(anchor, $0) }
        let lower = min(previous ?? anchor, end), upper = max(previous ?? anchor, end)
        var result = current
        for index in lower...upper where ids.indices.contains(index) {
            let id = ids[index]
            let now = range.contains(index), before = old?.contains(index) ?? false
            if now && !before {
                if adding { result.insert(id) } else { result.remove(id) }
            } else if before && !now {
                if baseline.contains(id) { result.insert(id) } else { result.remove(id) }
            }
        }
        return result
    }
}

/// Coarse local-preview matching only proposes candidates; Vision must verify
/// each proposed pair before it can enter a visible Similar Shots group.
enum SimilarShotCandidatePolicy {
    static func canReuse(previous: Data?, current: Data?, groupIntact: Bool) -> Bool {
        guard let previous, let current else { return false }
        return groupIntact && previous == current
    }

    static func bandKeys(_ hash: UInt64) -> [UInt64] {
        (0..<8).map { UInt64($0 * 256) | ((hash >> ($0 * 8)) & 255) }
    }
    static func accepts(hash: UInt64, ratio: Double, screenshot: Bool,
                        otherHash: UInt64, otherRatio: Double, otherScreenshot: Bool) -> Bool {
        screenshot == otherScreenshot && ratio.isFinite && otherRatio.isFinite &&
        abs(ratio - otherRatio) < 0.15 && (hash ^ otherHash).nonzeroBitCount <= 16
    }
}

/// A photo has one group even when two previously separate groups connect.
struct SimilarShotClusters {
    private(set) var groups: [Set<String>] = []
    private var membership: [String: Int] = [:]
    init(_ seed: [[String]] = []) {
        for ids in seed {
            guard let first = ids.first else { continue }
            for id in ids.dropFirst() { _ = link(first, id) }
        }
    }
    func containsPair(_ first: String, _ second: String) -> Bool {
        guard let group = membership[first] else { return false }
        return membership[second] == group
    }

    @discardableResult
    mutating func link(_ leftID: String, _ rightID: String) -> Bool {
        guard leftID != rightID else { return false }
        let left = membership[leftID], right = membership[rightID]
        if let left, let right {
            guard left != right else { return false }
            let moved = groups[right]
            groups[left].formUnion(moved); groups[right].removeAll()
            for id in moved { membership[id] = left }
        } else if let index = left ?? right {
            groups[index].formUnion([leftID, rightID])
            membership[leftID] = index; membership[rightID] = index
        } else {
            membership[leftID] = groups.count; membership[rightID] = groups.count
            groups.append([leftID, rightID])
        }
        return true
    }
}

/// Stable app-owned utility keys; these do not claim access to Apple's private
/// classifications or Photos viewing/sharing history.
enum PhotoUtility: String, CaseIterable, Identifiable, Codable, Sendable {
    case food, pets, nature, vehicles, buildings, people, flowers, beaches
    static let smart: [Self] = [.food, .pets, .nature, .vehicles, .buildings, .people, .flowers, .beaches]
    var isSmart: Bool { Self.smart.contains(self) }
    case receipts, documents, handwriting, qrCodes, recentlyViewed, recentlyShared, cameraPhotos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .food: return "Food"
        case .pets: return "Pets"
        case .nature: return "Nature"
        case .vehicles: return "Vehicles"
        case .buildings: return "Buildings"
        case .people: return "People"
        case .flowers: return "Flowers"
        case .beaches: return "Beaches"
        case .receipts: return "Receipts"
        case .documents: return "Documents"
        case .handwriting: return "Handwriting"
        case .qrCodes: return "QR Codes"
        case .recentlyViewed: return "Recently Viewed"
        case .recentlyShared: return "Recently Shared"
        case .cameraPhotos: return "Camera Photos"
        }
    }
    var symbol: String {
        switch self {
        case .food: return "fork.knife"
        case .pets: return "pawprint.fill"
        case .nature: return "leaf.fill"
        case .vehicles: return "car.fill"
        case .buildings: return "building.2.fill"
        case .people: return "person.2.fill"
        case .flowers: return "camera.macro"
        case .beaches: return "beach.umbrella.fill"
        case .receipts: return "receipt"
        case .documents: return "doc.text"
        case .handwriting: return "pencil.tip"
        case .qrCodes: return "qrcode"
        case .recentlyViewed: return "eye"
        case .recentlyShared: return "square.and.arrow.up"
        case .cameraPhotos: return "camera"
        }
    }
    var analyzesPhotos: Bool {
        switch self {
        case .recentlyViewed, .recentlyShared: return false
        default: return true
        }
    }
}

/// Camera metadata indicates capture hardware, never the photographer's identity.
/// Screenshots and missing/placeholder values provide no positive evidence.
enum CameraPhotoPolicy {
    static func matches(make: String?, model: String?, isScreenshot: Bool) -> Bool {
        guard !isScreenshot else { return false }
        return [make, model].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .contains { !$0.isEmpty && !["unknown", "n/a", "none"].contains($0.lowercased()) }
    }
}

/// Conservative OCR/classifier evidence. Text is used transiently; only category
/// identifiers are persisted. A low OCR confidence alone never means handwriting.
enum UtilityClassificationPolicy {
    // Count each price once, including currency after an integer and grouped thousands.
    private static let pricePattern = try? NSRegularExpression(pattern:
        #"(?:[¥￥$€£]|\b(?:jpy|usd|mmk|ks|cny))\s*\p{Nd}+(?:[.,]\p{Nd}+)*|\p{Nd}+(?:[.,]\p{Nd}+)*\s*(?:円|元|ကျပ်|jpy\b|usd\b|mmk\b|ks\b|cny\b)|\p{Nd}+[.,]\p{Nd}{2}(?!\p{Nd})"#)

    static func categories(lines: [String], textRegions: Int, coverage: Double,
                           pageRectangle: Bool, labels: [String: Float], hasQR: Bool) -> Set<PhotoUtility> {
        var result: Set<PhotoUtility> = hasQR ? [.qrCodes] : []
        // Normalize full-width prices and OCR spaces such as "合 計" and "1,280 円".
        let text = lines.joined(separator: " ").precomposedStringWithCompatibilityMapping.lowercased()
        let compact = text.filter { !$0.isWhitespace }
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        let strong = !words.isDisjoint(with: ["receipt", "invoice"]) ||
            ["領収書", "領収証", "レシート", "收据", "收據", "发票", "發票", "ပြေစာ"].contains { compact.contains($0) }
        let total = words.contains("total") ||
            ["合計", "合计", "总计", "總計", "お会計", "စုစုပေါင်း"].contains { compact.contains($0) }
        let english = words.intersection(["subtotal", "tax", "cash", "tender", "change", "vat", "paid"])
        let other = ["税込", "税額", "消費税", "小計", "支払", "お預り", "お釣", "小计", "税额", "实付", "支付"]
        let markers = english.count + other.filter { compact.contains($0) }.count + (total ? 1 : 0)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let amounts = pricePattern?.numberOfMatches(in: text, range: range) ?? 0
        let receipt = labels.contains { $0.key.contains("receipt") && $0.value >= 0.65 } ||
            (strong && amounts >= 1) || (markers >= 2 && amounts >= 2) ||
            (total && markers >= 2 && amounts >= 1) ||
            (total && amounts >= 2 && (pageRectangle || lines.count >= 4))
        let handwritten = labels.contains {
            ($0.key.contains("handwrit") || $0.key.contains("handwritten") || $0.key.contains("calligraphy")) && $0.value >= 0.45
        }
        let document = labels.contains {
            ["document", "text_document", "form"].contains($0.key) && $0.value >= 0.65
        } || (pageRectangle && textRegions >= 3) || (lines.count >= 6 && coverage >= 0.12)
        if receipt { result.insert(.receipts) }
        if handwritten { result.insert(.handwriting) }
        if document || receipt { result.insert(.documents) }
        return result
    }
}

/// Device-local activity is bounded and deterministic, including batch shares.
enum UtilityHistoryPolicy {
    static func record(_ entries: [String: Double], ids: [String], at time: Double, limit: Int = 200) -> [String: Double] {
        var result = entries
        for id in ids { result[id] = time }
        return Dictionary(uniqueKeysWithValues: result.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.prefix(max(0, limit)).map { ($0.key, $0.value) })
    }
}


/// Album progress is independent of whole-library decisions, except staged
/// removals. Membership is checked before undo/restore may reinsert a card.
enum AlbumSwipeReviewPolicy {
    /// Explicit queue return makes these photos reviewable in every album,
    /// regardless of which source is selected when the user restores them.
    static func restore(_ ids: Set<String>, in history: inout [String: Set<String>]) {
        guard !ids.isEmpty else { return }
        for key in Array(history.keys) {
            history[key]?.subtract(ids)
            if history[key]?.isEmpty == true { history.removeValue(forKey: key) }
        }
    }

    static func needsReview(id: String, albumID: String, memberIDs: Set<String>, removed: Bool,
                            history: [String: Set<String>]) -> Bool {
        memberIDs.contains(id) && !removed && !(history[albumID]?.contains(id) ?? false)
    }
}


/// App-owned review sources use a namespace distinct from PhotoKit album IDs.
enum SwipeUtilitySource: Hashable, Identifiable {
    case similarShots
    case category(PhotoUtility)
    var isSmart: Bool {
        if case .category(let kind) = self { return kind.isSmart }
        return false
    }
    static var all: [Self] { [.similarShots] + PhotoUtility.allCases.map { .category($0) } }
    var id: String {
        switch self {
        case .similarShots: return "keepora-utility/similar-shots"
        case .category(let kind): return "keepora-utility/" + kind.rawValue
        }
    }
    var title: String {
        switch self {
        case .similarShots: return "Similar Shots"
        case .category(let kind): return kind.title
        }
    }
    var symbol: String {
        switch self {
        case .similarShots: return "square.on.square"
        case .category(let kind): return kind.symbol
        }
    }
    static func uniqueIDs(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }
}


/// Only explicit Return All clears all review modes for the scoped IDs.
enum CollectionQueueReturnPolicy {
    /// A confirmation covers the snapshot the user saw. Later additions remain
    /// unreviewed, and removed/inaccessible members cannot enter the operation.
    static func confirmedMembers(_ current: Set<String>, snapshot: Set<String>?) -> Set<String> {
        snapshot.map { current.intersection($0) } ?? current
    }
    static func restore(_ ids: Set<String>, decisions: inout [String: String], dates: inout [String: Double],
                        albumReviews: inout [String: Set<String>], dayReviews: inout [String: Set<String>]) {
        for id in ids { decisions.removeValue(forKey: id); dates.removeValue(forKey: id) }
        AlbumSwipeReviewPolicy.restore(ids, in: &albumReviews)
        AlbumSwipeReviewPolicy.restore(ids, in: &dayReviews)
    }
}


/// Gregorian capture months, with timezone-aware exclusive end boundaries.
struct PhotoMonth: Hashable, Identifiable {
    let year: Int
    let month: Int
    init?(year: Int, month: Int) {
        guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
        self.year = year; self.month = month
    }
    init?(containing date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.era, .year, .month], from: date)
        guard parts.era == 1, let year = parts.year, let month = parts.month else { return nil }
        self.init(year: year, month: month)
    }
    var id: String { String(format: "keepora-month/%04d-%02d", year, month) }
    func interval(timeZone: TimeZone = .current) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let start = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        return DateInterval(start: start, end: calendar.date(byAdding: .month, value: 1, to: start)!)
    }
}

enum SwipeAlbumCategory: String, CaseIterable, Identifiable {
    case albums = "Albums", fromPhotos = "From Photos", utilities = "Utilities", months = "Months", smart = "Smart Albums"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .albums: return "rectangle.stack"
        case .fromPhotos: return "photo.on.rectangle"
        case .smart: return "sparkles"
        case .utilities: return "square.grid.2x2"
        case .months: return "calendar"
        }
    }
}

/// One silent daily visit reminder. Week Rewind changes that day's destination
/// and wording rather than creating an additional notification.
enum RewindReminderRoute: String, Codable, Sendable {
    case date, week
    var mode: SwipeReviewMode { self == .date ? .onThisDay : .weekAgo }
}

struct RewindReminderPlan: Sendable {
    let id: String
    let fireDate: Date
    let route: RewindReminderRoute
}

enum RewindReminderPolicy {
    static let prefix = "keepora.rewind.v1."
    static func dayID(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    static func plans(now: Date, lastOpened: Date?, hour: Int, minute: Int,
                      includeWeek: Bool, weekday: Int, calendar: Calendar, limit: Int = 60) -> [RewindReminderPlan] {
        let hour = min(23, max(0, hour)), minute = min(59, max(0, minute))
        let weekday = (1...7).contains(weekday) ? weekday : 1
        let visitedToday = lastOpened.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        let start = calendar.startOfDay(for: now)
        var result: [RewindReminderPlan] = []
        for offset in 0...60 {
            if result.count >= min(60, max(0, limit)) { break }
            if offset == 0 && visitedToday { continue }
            guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                  let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                    matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
                  calendar.isDate(fire, inSameDayAs: day), fire > now else { continue }
            let route: RewindReminderRoute = includeWeek && calendar.component(.weekday, from: day) == weekday ? .week : .date
            result.append(RewindReminderPlan(id: prefix + dayID(day, calendar: calendar), fireDate: fire, route: route))
        }
        return result
    }
}


struct PhotoPreparationProgress: Equatable, Sendable {
    var checked = 0
    var total = 0
    var unavailable = 0
    var pendingDetails = 0
    var checkingText = false
    var advanced = false
    var smart = false
}

enum ScanPacing: Equatable {
    case normal, reduced, lowPower, cooling

    static func current(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Self {
        if lowPower { return .lowPower }
        switch thermal {
        case .nominal: return .normal
        case .fair: return .reduced
        case .serious, .critical: return .cooling
        @unknown default: return .cooling
        }
    }

    var canRun: Bool { self == .normal || self == .reduced }
    func allowsIdleRecognition(foreground: Bool, source: SwipeUtilitySource?) -> Bool {
        self == .normal && foreground && source == nil
    }
    var delayMilliseconds: Int { self == .reduced ? 200 : 0 }
    func capacity(metadata: Bool) -> Int { self == .normal ? (metadata ? 3 : 2) : 1 }
}

enum PhotoPreparationPolicy {
    static func shouldStart(running: Bool, finished: Bool, unavailable: Int, allowRetry: Bool,
                            lastFinished: Date?, now: Date) -> Bool {
        guard !running else { return false }
        if !finished { return true }
        guard allowRetry, unavailable > 0 else { return false }
        return lastFinished.map { now.timeIntervalSince($0) >= 30 } ?? true
    }
}


/// Background scans can publish after newer activity/correction snapshots.
/// Accept independent category versions so late results cannot erase a visit.
struct PhotoUtilitySnapshotVersions {
    private var versions: [PhotoUtility: Int] = [:]
    mutating func accept(_ version: Int, for kinds: [PhotoUtility]) -> Set<PhotoUtility> {
        var accepted: Set<PhotoUtility> = []
        for kind in kinds where version >= (versions[kind] ?? -1) {
            versions[kind] = version; accepted.insert(kind)
        }
        return accepted
    }
}

/// Two strongest distinct Vision labels per topic, in the model's topic order.
enum SmartTopics {
    static let terms: [PhotoUtility: Set<String>] = [
        .food: ["food","meal","dish","cuisine","breakfast","lunch","dinner","dessert","cake","pizza","ramen","noodle","noodles","bread","fruit","vegetable","sushi","salad","sandwich","meat","seafood","pasta","drink","coffee","beverage","soup","rice","ice_cream"],
        .pets: ["pet","dog","puppy","canine","cat","kitten","feline","hamster","rabbit","parrot","domestic_cat","domestic_dog"],
        .nature: ["nature","landscape","forest","mountain","tree","waterfall","lake","river","ocean","sea","beach","sunset","sunrise","scenery","flower","grassland","meadow","desert","valley","wildflower","jungle"],
        .vehicles: ["vehicle","car","automobile","truck","bus","motorcycle","bicycle","train","airplane","aircraft","boat","ship","scooter","taxi","van","sports_car"],
        .buildings: ["building","architecture","house","skyscraper","tower","church","castle","temple","cathedral","palace","cityscape","apartment","office_building"],
        .people: ["people","person","human","face","portrait","selfie","baby","child","man","woman","crowd","bride","family","human_face"],
        .flowers: ["flower","blossom","rose","tulip","orchid","sunflower","bouquet","daisy","lily","wildflower","cherry_blossom","floral"],
        .beaches: ["beach","seashore","coast","coastline","shore","seaside","sandy_beach","shoreline"]
    ]
    static func evidence(_ labels: [String: Float]) -> [Float] {
        PhotoUtility.smart.flatMap { topic -> [Float] in
            var top: Float = 0, second: Float = 0
            for key in terms[topic] ?? [] {
                guard let value = labels[key] else { continue }
                if value > top { second = top; top = value }
                else if value > second { second = value }
            }
            return [top, second]
        }
    }
}

/// Search only visual concepts and category names. Never retain OCR text or QR data.
struct PhotoConceptQuery {
    private static let filler: Set<String> = ["a","an","the","my","of","me","show","find","all","pictures","photos","photo","picture","images","image","with","at","in","on","and","near","wearing","from","by","some","please","for","that","are","is"]
    private static let aliases = ["dogs":"dog","cats":"cat","kittens":"kitten","puppies":"puppy","sunsets":"sunset","cars":"car","headphones":"headphone","receipts":"receipt","documents":"document","flowers":"flower","trees":"tree","mountains":"mountain","beaches":"beach","pets":"pet","buildings":"building","vehicles":"vehicle","seashore":"beach","seaside":"beach","coast":"beach","puppy":"dog","kitten":"cat","automobile":"car","noodles":"noodle","codes":"code","ramen":"noodle",
        "猫":"cat", "ねこ":"cat", "犬":"dog", "狗":"dog", "花":"flower", "海":"sea",
        "夕日":"sunset", "夕焼け":"sunset", "日落":"sunset", "ラーメン":"noodle", "拉面":"noodle",
        "ヘッドホン":"headphone", "耳机":"headphone", "レシート":"receipt", "收据":"receipt",
        "日本語":"japanese", "餐厅":"restaurant", "レストラン":"restaurant", "ペット":"pet", "宠物":"pet"]
    static func tokens(_ value: String) -> Set<String> {
        let words = value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.filter { !filler.contains($0) }.map { aliases[$0] ?? $0 })
    }
    let words: Set<String>
    init(_ text: String) { words = Self.tokens(text) }

    /// Coarse concepts only. Never index user-specific numbers, addresses or names.
    static func receiptConcepts(_ lines: [String]) -> Set<String> {
        let text = lines.joined(separator: " ").lowercased()
        var result = Set<String>()
        if text.unicodeScalars.contains(where: { (0x3040...0x30ff).contains($0.value) }) {
            result.insert("japanese")
        }
        if ["restaurant", "cafe", "diner", "レストラン", "お食事", "飲食", "餐厅", "餐饮"].contains(where: { text.contains($0) }) {
            result.insert("restaurant")
        }
        return result
    }
    func score(_ tags: Set<String>, related: [String: Set<String>]) -> Int {
        words.reduce(0) { total, word in
            if tags.contains(word) { return total + 3 }
            return total + (tags.isDisjoint(with: related[word] ?? []) ? 0 : 1)
        }
    }
}

/// Only preview jobs advance this window. Interleaved OCR jobs leave it intact.
/// Cached indices consume no tasks and even a stalled first item bounds memory.
struct ScanReadAhead<Value: Sendable> {
    let capacity: Int
    private var nextIndex = 0
    private var jobs: [Int: Task<Value, Never>] = [:]

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    mutating func fill(from index: Int, count: Int, start: (Int) -> Task<Value, Never>?) {
        nextIndex = max(index, nextIndex)
        while nextIndex < min(count, index + capacity) {
            jobs[nextIndex] = start(nextIndex)
            nextIndex += 1
        }
    }

    mutating func take(_ index: Int) -> Task<Value, Never>? {
        jobs.removeValue(forKey: index)
    }

    func cancel() {
        for task in jobs.values { task.cancel() }
    }
}

/// Only the active album can opt into advanced recognition. Power sources never grant it.
enum ScanDemand: Equatable, Sendable {
    case metadata, smart, similar, advanced(AdvancedChecks)

    static func current(foreground: Bool, source: SwipeUtilitySource?) -> Self {
        guard foreground, let source else { return .metadata }
        if source == .similarShots { return .similar }
        if source.isSmart { return .smart }
        let checks = AdvancedChecks.requested(foreground: foreground, source: source)
        return checks.isEmpty ? .metadata : .advanced(checks)
    }

    var checks: AdvancedChecks {
        if case .advanced(let value) = self { return value }
        return []
    }
}

/// Plan the newest page first. All positions refer to the current fetch only.
struct UtilityResumePlan {
    static func pageEnd(start: Int, total: Int) -> Int {
        min(total, start + (start == 0 ? 64 : 512))
    }

    let checks: AdvancedChecks
    let smart: Bool
    private(set) var previews: [Int] = []
    private(set) var details: [Int] = []

    mutating func include(_ index: Int, smartReady: Bool, cameraReady: Bool,
                          completed: AdvancedChecks, pendingText: Bool) {
        if (smart && !smartReady) || !cameraReady || !completed.isSuperset(of: checks) {
            previews.append(index)
        } else if checks.contains(.text) && pendingText {
            details.append(index)
        }
    }

    /// A burst can occupy most of the newest page. Sample each capture
    /// group before working through its tail. Keep the fetch indices intact
    /// for OCR and let UtilityAlbumOrder maintain the display order.
    mutating func interleaveBursts(captured: (Int) -> TimeInterval?) {
        guard previews.count > 3 else { return }
        var groups: [ArraySlice<Int>] = []
        var start = 0
        var previous: TimeInterval?
        for (position, index) in previews.enumerated() {
            let date = captured(index)
            if position > 0, let date, let previous, previous - date > 2 {
                groups.append(previews[start..<position])
                start = position
            }
            previous = date
        }
        guard !groups.isEmpty else { return }
        groups.append(previews[start...])
        guard groups.contains(where: { $0.count > 3 }) else { return }
        var order: [Int] = []
        order.reserveCapacity(previews.count)
        while !groups.isEmpty {
            for i in groups.indices {
                let batch = groups[i].prefix(3)
                order.append(contentsOf: batch)
                groups[i].removeFirst(batch.count)
            }
            groups.removeAll { $0.isEmpty }
        }
        previews = order
    }

    init(checks: AdvancedChecks, smart: Bool = false) { self.checks = checks; self.smart = smart }

    func schedule() -> UtilityScanSchedule {
        var queue = UtilityScanSchedule(count: previews.count)
        for index in details { queue.deferDetail(index) }
        return queue
    }
}

/// Keep detailed work moving even if a user stays in a quick album all day.
/// Indices refer to one immutable PHFetchResult. Only pending flags persist.
struct UtilityScanSchedule {
    enum Job: Equatable {
        case preview(Int)
        case detail(Int)
    }
    let count: Int
    private(set) var visited = 0
    private var pending: [Int] = []
    private var head = 0
    private var previewsSinceDetail = 0
    var remainingDetails: Int { pending.count - head }
    var outstanding: Int { count - visited + remainingDetails }

    init(count: Int) { self.count = count }

    mutating func deferDetail(_ index: Int) { pending.append(index) }

    static func stableOrder(visible: [String], incoming: [String]) -> [String] {
        let available = Set(incoming)
        let shown = Set(visible)
        return visible.filter { available.contains($0) } + incoming.filter { !shown.contains($0) }
    }

    mutating func next(focus: PhotoUtility?) -> Job? {
        let stride: Int
        switch focus {
        case .receipts, .documents, .handwriting: stride = 1
        case .none: stride = 6
        default: stride = 16
        }
        if remainingDetails > 0 && (visited == count || previewsSinceDetail >= stride) {
            let index = pending[head]
            head += 1
            if head == pending.count { pending.removeAll(keepingCapacity: true); head = 0 }
            previewsSinceDetail = 0
            return .detail(index)
        }
        guard visited < count else { return nil }
        previewsSinceDetail += 1
        visited += 1
        return .preview(visited - 1)
    }
}

/// Publish actual matches promptly while the first screen fills. Once
/// populated, batch later additions to avoid rebuilding long lists per photo.
struct MatchPublication {
    private var shown: [PhotoUtility: Int] = [:]
    private(set) var fillingFirstScreen = false
    mutating func record(_ additions: Set<PhotoUtility>) -> Bool {
        var immediate = false
        for kind in additions {
            shown[kind, default: 0] += 1
            let count = shown[kind] ?? 0
            if count == 1 || (kind != .cameraPhotos && count <= 3) { immediate = true }
            if kind != .cameraPhotos && count <= 12 { fillingFirstScreen = true }
        }
        return immediate
    }
    mutating func published() { fillingFirstScreen = false }
    var interval: TimeInterval { fillingFirstScreen ? 0.16 : 1 }
}

enum UtilityAlbumOrder {
    /// Existing IDs outside the batch are already in capture order.
    static func merging(_ current: [String], changed: Set<String>,
                        date: (String) -> Double?) -> [String] {
        func earlier(_ a: String, _ b: String) -> Bool {
            let lhs = date(a) ?? 0, rhs = date(b) ?? 0
            return lhs == rhs ? a < b : lhs > rhs
        }
        let additions = changed.filter { date($0) != nil }.sorted(by: earlier)
        var output: [String] = []
        output.reserveCapacity(current.count + additions.count)
        var next = 0
        for id in current where !changed.contains(id) {
            while next < additions.count && earlier(additions[next], id) {
                output.append(additions[next])
                next += 1
            }
            output.append(id)
        }
        output.append(contentsOf: additions.dropFirst(next))
        return output
    }
}

/// Camera metadata and Smart Album predictions do not complete these checks.
struct AdvancedChecks: OptionSet, Sendable {
    let rawValue: Int
    static let text = Self(rawValue: 1)
    static let qr = Self(rawValue: 2)
    static let handwriting = Self(rawValue: 4)
    static let all: Self = [.text, .qr, .handwriting]

    static func required(for kind: PhotoUtility?) -> Self {
        switch kind {
        case .receipts, .documents: return .text
        case .qrCodes: return .qr
        case .handwriting: return .handwriting
        default: return []
        }
    }

    static func requested(foreground: Bool, source: SwipeUtilitySource?) -> Self {
        guard foreground, case .category(let kind) = source else { return [] }
        return required(for: kind)
    }

    /// Existing v3 records with no mask were created by the combined scanner.
    static func cached(currentVersion: Bool, mask: Int?) -> Self {
        guard currentVersion else { return [] }
        return mask.map { Self(rawValue: $0) } ?? .all
    }

    func covers(_ kind: PhotoUtility) -> Bool {
        let required = Self.required(for: kind)
        return !required.isEmpty && contains(required)
    }
}
