import Foundation
import Observation
import Security
import WebKit

@Observable
@MainActor
final class WeiboAccountStore {
    private static let accountsService = "com.weibo.ios.client.accounts"
    private static let accountsAccount = "saved_accounts_v1"
    private static let activeUidKey = "active_account_uid"

    var accounts: [SavedAccount] = []
    var activeUid: String?
    /// Increments whenever the active session changes (login, switch, logout) so views reset cleanly.
    var sessionEpoch: Int = 0

    var activeAccount: SavedAccount? {
        guard let activeUid, !activeUid.isEmpty else { return nil }
        return accounts.first { $0.uid == activeUid }
    }

    var isLoggedIn: Bool {
        guard let cookie = activeAccount?.cookieHeader else { return false }
        return Self.hasAuthenticatedCookie(cookie)
    }

    init() {
        load()
    }

    static func hasAuthenticatedCookie(_ cookie: String) -> Bool {
        cookie
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .contains { $0.hasPrefix("SUB=") && $0.count > 4 }
    }

    static func hasAnyWeiboSessionCookie(in cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            let domain = cookie.domain.lowercased()
            guard domain.contains("weibo.com") || domain.contains("weibo.cn") || domain.contains("sina.com.cn") else {
                return false
            }
            let name = cookie.name.uppercased()
            return (name == "SUB" || name == "SUBP" || name == "ALF" || name == "SSOLoginState".uppercased())
                && !cookie.value.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    static func hasWeiboComSubCookie(in cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            let domain = cookie.domain.lowercased()
            return domain.contains("weibo.com") && cookie.name == "SUB" && cookie.value.count > 4
        }
    }

    static func extractCookieValue(_ cookie: String, name: String) -> String? {
        let prefix = "\(name)="
        for part in cookie.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(prefix) {
                let value = String(trimmed.dropFirst(prefix.count))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    static func buildCookieHeader(from cookies: [HTTPCookie], forHost targetHost: String = "weibo.com") -> String {
        let lowerHost = targetHost.lowercased()
        let preferCn = lowerHost.contains("weibo.cn")
        var latest: [String: String] = [:]

        // Put fallback domain first, then target domain last so target domain wins on duplicate keys like SUB / XSRF-TOKEN
        let sorted = cookies.sorted { lhs, rhs in
            let lDom = lhs.domain.lowercased()
            let rDom = rhs.domain.lowercased()
            let lScore = preferCn ? (lDom.contains("weibo.cn") ? 1 : 0) : (lDom.contains("weibo.com") ? 1 : 0)
            let rScore = preferCn ? (rDom.contains("weibo.cn") ? 1 : 0) : (rDom.contains("weibo.com") ? 1 : 0)
            return lScore < rScore
        }
        for cookie in sorted {
            let domain = cookie.domain.lowercased()
            if domain.contains("weibo.com") || domain.contains("weibo.cn") {
                latest[cookie.name] = cookie.value
            }
        }
        return latest
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    func upsertAccount(uid: String, screenName: String, avatarUrl: String?, cookieHeader: String) async {
        guard !uid.isEmpty else { return }
        if let index = accounts.firstIndex(where: { $0.uid == uid }) {
            accounts[index].screenName = screenName.isEmpty ? accounts[index].screenName : screenName
            accounts[index].avatarUrl = avatarUrl ?? accounts[index].avatarUrl
            accounts[index].cookieHeader = cookieHeader
            accounts[index].updatedAt = Date()
        } else {
            accounts.insert(
                SavedAccount(
                    uid: uid,
                    screenName: screenName.isEmpty ? "微博用户" : screenName,
                    avatarUrl: avatarUrl,
                    cookieHeader: cookieHeader,
                    updatedAt: Date()
                ),
                at: 0
            )
        }
        activeUid = uid
        sessionEpoch += 1
        save()
        await syncCookieHeaderToWKWebView(cookieHeader)
    }

    func updateActiveCookie(_ cookieHeader: String) {
        guard Self.hasAuthenticatedCookie(cookieHeader) else { return }
        guard let uid = activeUid,
              let index = accounts.firstIndex(where: { $0.uid == uid }) else {
            return
        }
        accounts[index].cookieHeader = cookieHeader
        accounts[index].updatedAt = Date()
        save()
    }

    /// Merges refreshed cookies (e.g. XSRF-TOKEN, WBPSESS, SUB) returned via Set-Cookie
    /// without bumping `sessionEpoch` so views stay stable.
    func mergeResponseCookies(from response: HTTPURLResponse, url: URL?) {
        guard let targetURL = response.url ?? url else {
            return
        }
        var headerFields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let k = key as? String, let v = value as? String {
                headerFields[k] = v
            }
        }
        guard !headerFields.isEmpty else { return }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: targetURL)
        guard !parsed.isEmpty,
              let uid = activeUid,
              let index = accounts.firstIndex(where: { $0.uid == uid }) else {
            return
        }

        var cookieMap: [String: String] = [:]
        for part in accounts[index].cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { cookieMap[key] = val }
        }

        var changed = false
        for cookie in parsed {
            let name = cookie.name.trimmingCharacters(in: .whitespaces)
            let value = cookie.value.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty, value.lowercased() != "deleted" else { continue }
            if cookieMap[name] != value {
                cookieMap[name] = value
                changed = true
            }
        }
        guard changed else { return }

        let merged = cookieMap
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
        guard Self.hasAuthenticatedCookie(merged) else { return }
        accounts[index].cookieHeader = merged
        accounts[index].updatedAt = Date()
        save()
    }

    func switchAccount(to uid: String) async {
        guard let target = accounts.first(where: { $0.uid == uid }) else { return }
        activeUid = uid
        sessionEpoch += 1
        save()
        await clearWKWebViewSessionData()
        await syncCookieHeaderToWKWebView(target.cookieHeader)
    }

    /// Sign out of the active account while keeping saved accounts list intact unless removed.
    func logoutCurrentAccount() async {
        activeUid = nil
        sessionEpoch += 1
        save()
        TimelineCacheStore.shared.clearAll()
        await clearWKWebViewSessionData()
    }

    func removeAccount(uid: String) async {
        let wasActive = (activeUid == uid)
        accounts.removeAll { $0.uid == uid }
        if wasActive {
            activeUid = accounts.first?.uid
            sessionEpoch += 1
        }
        save()
        if wasActive {
            TimelineCacheStore.shared.clearAll()
            await clearWKWebViewSessionData()
            if let next = activeAccount {
                await syncCookieHeaderToWKWebView(next.cookieHeader)
            }
        }
    }

    func syncCookieHeaderToWKWebView(_ header: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let domains = [".weibo.com", ".weibo.cn", "weibo.com", "m.weibo.cn"]
        let pairs = header
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { entry -> (String, String)? in
                guard let eq = entry.firstIndex(of: "=") else { return nil }
                let k = String(entry[..<eq]).trimmingCharacters(in: .whitespaces)
                let v = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                return k.isEmpty ? nil : (k, v)
            }

        for domain in domains {
            for (name, value) in pairs {
                let props: [HTTPCookiePropertyKey: Any] = [
                    .name: name,
                    .value: value,
                    .domain: domain,
                    .path: "/",
                    .secure: "TRUE",
                ]
                if let cookie = HTTPCookie(properties: props) {
                    await store.setCookie(cookie)
                }
            }
        }
    }

    func clearWKWebViewSessionData() async {
        let dataStore = WKWebsiteDataStore.default()
        let cookies = await dataStore.httpCookieStore.allCookies()
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            if domain.contains("weibo") || domain.contains("sina") {
                await dataStore.httpCookieStore.deleteCookie(cookie)
            }
        }
        let types: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeWebSQLDatabases,
        ]
        await dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    // MARK: - Persistence (Keychain + UserDefaults active UID)

    private func load() {
        activeUid = UserDefaults.standard.string(forKey: Self.activeUidKey)
        guard let data = readKeychain() else { return }
        if let decoded = try? JSONDecoder().decode([SavedAccount].self, from: data) {
            accounts = decoded
        }
        if let activeUid, !accounts.contains(where: { $0.uid == activeUid }) {
            self.activeUid = nil
        }
    }

    private func save() {
        if let activeUid {
            UserDefaults.standard.set(activeUid, forKey: Self.activeUidKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.activeUidKey)
        }
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        writeKeychain(data)
    }

    private func readKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.accountsService,
            kSecAttrAccount as String: Self.accountsAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func writeKeychain(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.accountsService,
            kSecAttrAccount as String: Self.accountsAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }
}
