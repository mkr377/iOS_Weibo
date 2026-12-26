import Foundation

// MARK: - Full-Channel Timeline Cache & Search History Persistence

final class TimelineCacheStore {
    static let shared = TimelineCacheStore()

    private let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("WeiboTimelineCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func read(uid: String, selection: TimelineSelection) -> TimelinePage? {
        guard !uid.isEmpty else { return nil }
        let url = fileURL(uid: uid, selection: selection)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TimelinePage.self, from: data) else {
            return nil
        }
        return TimelinePage(
            items: decoded.items.map { $0.normalizedForDisplay() },
            nextCursor: decoded.nextCursor
        )
    }

    func write(_ page: TimelinePage, uid: String, selection: TimelineSelection) {
        guard !uid.isEmpty else { return }
        let trimmed = TimelinePage(items: Array(page.items.prefix(60)), nextCursor: page.nextCursor)
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        let url = fileURL(uid: uid, selection: selection)
        try? data.write(to: url, options: .atomic)
    }

    func readGroups(uid: String) -> [TimelineGroup] {
        guard !uid.isEmpty else { return [] }
        let url = directory.appendingPathComponent("groups_\(sanitizeKey(uid)).json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([TimelineGroup].self, from: data) else {
            return []
        }
        return decoded
    }

    func writeGroups(_ groups: [TimelineGroup], uid: String) {
        guard !uid.isEmpty else { return }
        let url = directory.appendingPathComponent("groups_\(sanitizeKey(uid)).json")
        if let data = try? JSONEncoder().encode(groups) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func readProfile(uid: String) -> UserProfile? {
        guard !uid.isEmpty else { return nil }
        let url = directory.appendingPathComponent("profile_\(sanitizeKey(uid)).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UserProfile.self, from: data)
    }

    func writeProfile(_ profile: UserProfile) {
        let url = directory.appendingPathComponent("profile_\(sanitizeKey(profile.id)).json")
        if let data = try? JSONEncoder().encode(profile) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func diskSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(uid: String, selection: TimelineSelection) -> URL {
        let safeUid = sanitizeKey(uid)
        let safeSel = sanitizeKey(selection.cacheKey)
        return directory.appendingPathComponent("tl_v2_\(safeUid)_\(safeSel).json")
    }

    private func sanitizeKey(_ raw: String) -> String {
        raw.replacingOccurrences(of: "[^A-Za-z0-9_\\-]", with: "_", options: .regularExpression)
    }
}

final class SearchHistoryStore {
    static let shared = SearchHistoryStore()
    private let key = "weibo_search_history_v1"

    func read() -> [SearchHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SearchHistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    func touchQuery(_ query: String) -> [SearchHistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return read() }
        let entry = SearchHistoryEntry(key: "q:\(trimmed)", label: trimmed, userId: nil, avatarUrl: nil)
        return upsert(entry)
    }

    @discardableResult
    func touchUser(_ user: SearchUserItem) -> [SearchHistoryEntry] {
        let entry = SearchHistoryEntry(key: "u:\(user.id)", label: user.screenName, userId: user.id, avatarUrl: user.avatarUrl)
        return upsert(entry)
    }

    @discardableResult
    func remove(key targetKey: String) -> [SearchHistoryEntry] {
        var list = read()
        list.removeAll { $0.key == targetKey }
        save(list)
        return list
    }

    @discardableResult
    func clear() -> [SearchHistoryEntry] {
        UserDefaults.standard.removeObject(forKey: key)
        return []
    }

    private func upsert(_ entry: SearchHistoryEntry) -> [SearchHistoryEntry] {
        var list = read().filter { $0.key != entry.key }
        list.insert(entry, at: 0)
        if list.count > 20 { list = Array(list.prefix(20)) }
        save(list)
        return list
    }

    private func save(_ list: [SearchHistoryEntry]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
