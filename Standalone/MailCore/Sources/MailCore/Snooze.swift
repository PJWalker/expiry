import Foundation

/// A time offered for snoozing.
public struct SnoozeTime: Identifiable, Hashable, Sendable {
    public var title: String
    public var date: Date
    public var id: String { title }

    /// The hour at which mail comes back on a later day.
    public static let morning = 8

    public static func choices(now: Date = Date(), calendar: Calendar = .current) -> [SnoozeTime] {
        var out: [SnoozeTime] = []
        // Three hours from now, on the quarter hour.
        let quarter: TimeInterval = 15 * 60
        let later = Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate + 3 * 3600) / quarter).rounded(.up) * quarter)
        if calendar.isDate(later, inSameDayAs: now) { out.append(.init(title: "Later Today", date: later)) }

        func morning(_ day: Date) -> Date? { calendar.date(bySettingHour: Self.morning, minute: 0, second: 0, of: day) }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return out }
        if let d = morning(tomorrow) { out.append(.init(title: "Tomorrow", date: d)) }
        // Left out when they are tomorrow, or the weekend has begun.
        let today = calendar.component(.weekday, from: now)   // 1 = Sunday
        func next(_ weekday: Int) -> Date? {
            calendar.date(byAdding: .day, value: (weekday - today + 7) % 7, to: calendar.startOfDay(for: now)).flatMap(morning)
        }
        if (2...5).contains(today), let d = next(7) { out.append(.init(title: "This Weekend", date: d)) }
        if today != 1, let d = today == 2 ? calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: now)).flatMap(morning) : next(2) {
            out.append(.init(title: "Next Week", date: d))
        }
        return out
    }
}
