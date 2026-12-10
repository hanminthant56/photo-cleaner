import Foundation

enum SwipeReviewMode: String, CaseIterable, Identifiable {
    case all = "All Photos"
    case onThisDay = "Date Rewind"
    var id: String { rawValue }
    var symbol: String { self == .all ? "photo.on.rectangle" : "calendar" }
    var detail: String {
        self == .all ? "Review the photos and videos waiting in your queue." : "Revisit this date across the years, with a fresh review each year."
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
    var key: String { String(format: "%04d-%02d-%02d", year, month, day) }
    var yearPrefix: String { String(format: "%04d-", year) }
    var displayDate: String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMd")
        return formatter.string(from: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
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
