import Foundation

enum TimeUtils {
    private static let weiboTimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current

    private static let weiboDateParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = weiboTimeZone
        f.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = weiboTimeZone
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = weiboTimeZone
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static let yearDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = weiboTimeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let weiboMidEpochOffset: Int64 = 515_483_463

    static func parseWeiboDateMillis(_ rawCreatedAt: String?) -> Int64? {
        guard let raw = rawCreatedAt?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard let date = weiboDateParser.date(from: raw) else {
            return nil
        }
        return Int64(date.timeIntervalSince1970 * 1000.0)
    }

    static func weiboStatusIdToMillis(_ rawId: String) -> Int64? {
        guard let numericId = Int64(rawId.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        let seconds = (numericId >> 22) + weiboMidEpochOffset
        guard seconds >= 1_000_000_000 && seconds <= 4_102_444_800 else {
            return nil
        }
        return seconds * 1000
    }

    static func feedItemSortKey(_ item: FeedItem) -> Int64 {
        if let createdMillis = parseWeiboDateMillis(item.createdAt) {
            return createdMillis
        }
        return weiboStatusIdToMillis(item.statusId)
            ?? weiboStatusIdToMillis(item.id)
            ?? 0
    }

    static func sortFeedTimelineItems(_ items: [FeedItem]) -> [FeedItem] {
        items.sorted { lhs, rhs in
            feedItemSortKey(lhs) > feedItemSortKey(rhs)
        }
    }

    static func formatWeiboTime(_ rawCreatedAt: String?) -> String {
        guard let raw = rawCreatedAt?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        guard let date = weiboDateParser.date(from: raw) else {
            return raw
        }

        let now = Date()
        let diffMinutes = Int(now.timeIntervalSince(date) / 60)

        if diffMinutes < 0 {
            return timeFormatter.string(from: date)
        }
        if diffMinutes < 60 {
            return diffMinutes <= 0 ? "刚刚" : "\(diffMinutes)分钟前"
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = weiboTimeZone

        if calendar.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(timeFormatter.string(from: date))"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return dateTimeFormatter.string(from: date)
        }
        return yearDateTimeFormatter.string(from: date)
    }
}
