import Foundation

enum CodexUsageTimeline {
    /// Account date keys use the Gregorian calendar regardless of the user's
    /// preferred display calendar. Keep local time zones (including DST) while
    /// sharing that date-key convention across every usage source.
    static func calendar(timeZone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func lastHoursIncludingCurrent(count: Int, now: Date, calendar: Calendar) -> [Date] {
        guard count > 0, let current = calendar.dateInterval(of: .hour, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap {
            calendar.date(byAdding: .hour, value: -$0, to: current)
        }
    }

    static func lastDaysIncludingToday(
        from buckets: [DailyUsageBucket],
        todayTokens: Int64? = nil,
        localDailyBuckets: [DailyUsageBucket] = [],
        count: Int = 30,
        now: Date = Date(),
        calendar inputCalendar: Calendar = .autoupdatingCurrent
    ) -> [DailyUsageBucket] {
        guard count > 0 else { return [] }

        let calendar = Self.calendar(timeZone: inputCalendar.timeZone)
        let today = calendar.startOfDay(for: now)
        guard let firstDay = calendar.date(
            byAdding: .day,
            value: -(count - 1),
            to: today
        ) else {
            return []
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        var tokenByDate = buckets.reduce(into: [String: Int64]()) { result, bucket in
            let (total, overflow) = result[bucket.startDate, default: 0]
                .addingReportingOverflow(max(0, bucket.tokens))
            result[bucket.startDate] = overflow ? .max : total
        }

        // Account history can be delayed or temporarily truncated. Merge the
        // locally reconstructed message-level totals for every retained date.
        // `max` avoids double counting once the account bucket catches up.
        for bucket in localDailyBuckets where bucket.tokens > 0 {
            tokenByDate[bucket.startDate] = max(
                tokenByDate[bucket.startDate] ?? 0,
                bucket.tokens
            )
        }
        if let todayTokens {
            tokenByDate[formatter.string(from: today)] = max(0, todayTokens)
        }

        return (0..<count).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: firstDay) else {
                return nil
            }
            let dateKey = formatter.string(from: date)
            return DailyUsageBucket(
                startDate: dateKey,
                tokens: tokenByDate[dateKey] ?? 0
            )
        }
    }
}
