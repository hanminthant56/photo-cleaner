import Foundation

enum SwipeReviewMode: String, CaseIterable, Identifiable {
    case all = "All Photos"
    case onThisDay = "Date Rewind"
    case weekAgo = "Week Rewind"
    var id: String { rawValue }
    var usesDateScope: Bool { self != .all }
    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .onThisDay: return "calendar"
        case .weekAgo: return "clock.arrow.circlepath"
        }
    }
    var detail: String {
        switch self {
        case .all: return "Review the photos and videos waiting in your queue."
        case .onThisDay: return "Revisit this date across the years, with a fresh review each year."
        case .weekAgo: return "Review photos and videos taken exactly one week ago."
        }
    }

    func displayScope(for today: OnThisDayScope) -> OnThisDayScope {
        self == .weekAgo ? today.weekAgo : today
    }

    func reviewKey(for today: OnThisDayScope) -> String? {
        switch self {
        case .all: return nil
        case .onThisDay: return today.key // Existing saved progress remains valid.
        case .weekAgo: return today.key + "/week"
        }
    }

    func needsReview(id: String, captureDate: Date?, today: OnThisDayScope, history: [String: Set<String>]) -> Bool {
        guard let key = reviewKey(for: today) else { return false }
        let matches = self == .weekAgo ? today.weekAgo.matchesExactDay(captureDate) : today.matches(captureDate)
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
    var interval: DateInterval {
        DateInterval(start: startOfDay, end: calendar.date(byAdding: .day, value: 1, to: startOfDay)!)
    }
    var weekAgo: OnThisDayScope {
        OnThisDayScope(now: calendar.date(byAdding: .day, value: -7, to: startOfDay)!, timeZone: timeZone)
    }
    func matchesExactDay(_ date: Date?) -> Bool {
        guard let date else { return false }
        return date >= interval.start && date < interval.end
    }

    var key: String { String(format: "%04d-%02d-%02d", year, month, day) }
    var yearPrefix: String { String(format: "%04d-", year) }
    var displayDate: String {
        let formatter = DateFormatter()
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
