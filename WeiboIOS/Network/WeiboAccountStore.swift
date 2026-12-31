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
    /// Stores the `SUB` token of a session confirmed expired by Weibo servers so `isLoggedIn`
    /// reflects server-side revocation while preserving `activeAccount` for relogin UX.
    private(set) var invalidatedSubToken: String?
    /// Temporarily suppresses global auth-expiry marking/notifications during interactive login verification.
    @ObservationIgnored var suppressAuthExpiredNotifications: Bool = false
    /// Called on the main actor when the active account's session is confirmed expired.
    @ObservationIgnored var onAuthExpired: (@MainActor (String) -> Void)?

    var activeAccount: SavedAccount? {
        guard let activeUid, !activeUid.isEmpty else { return nil }
        return accounts.first { $0.uid == activeUid }
    }

    var activeSubToken: String? {
        guard let cookie = activeAccount?.cookieHeader else { return nil }
        return Self.extractCookieValue(cookie, name: "SUB")
    }

    var isCurrentSessionInvalidated: Bool {
        guard let activeSub = activeSubToken, let invalidated = invalidatedSubToken else {
            return false
        }
        return activeSub == invalidated
    }

    var isLoggedIn: Bool {
        guard let cookie = activeAccount?.cookieHeader else { return false }
        guard Self.hasAuthenticatedCookie(cookie) else { return false }
        return !isCurrentSessionInvalidated
    }

    func markCurrentSessionAuthExpired(reason: String, expectedSessionEpoch: Int? = nil) {
        guard !suppressAuthExpiredNotifications else { return }
        if let expectedSessionEpoch, expectedSessionEpoch != sessionEpoch {
            return
        }
        guard let activeSub = activeSubToken, !activeSub.isEmpty else { return }
        if invalidatedSubToken != activeSub {
            invalidatedSubToken = activeSub
        }
        onAuthExpired?(reason)
    }

    func clearInvalidatedSessionState() {
        invalidatedSubToken = nil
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

    static func hasAnySubCookie(in cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            let domain = cookie.domain.lowercased()
            return (domain.contains("weibo.com") || domain.contains("weibo.cn"))
                && cookie.name == "SUB"
                && cookie.value.count > 4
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

    private static let mobileOnlyCookieNames: Set<String> = [
        "MLOGIN",
        "M_WEIBOCN_PARAMS",
        "WEIBOCN_FROM",
        "M_WEIBOCN_FEATURE",
    ]

    /// `m.weibo.cn` issues short 6-character hex `XSRF-TOKEN` values, whereas desktop `weibo.com`
    /// issues longer (~24-char) URL-safe base64 tokens. Sending a mobile token to `weibo.com`
    /// causes `/ajax/feed/friendstimeline` to reject or return empty results.
    static func isLikelyMobileXsrfToken(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return trimmed.count <= 8
    }

    static func extractDesktopXsrfToken(_ cookie: String) -> String? {
        guard let raw = extractCookieValue(cookie, name: "XSRF-TOKEN") else {
            return nil
        }
        let decoded = raw.removingPercentEncoding ?? raw
        guard !isLikelyMobileXsrfToken(decoded) else {
            return nil
        }
        return decoded
    }

    static func hasWeiboDesktopSessionTokens(_ cookie: String) -> Bool {
        guard hasAuthenticatedCookie(cookie) else { return false }
        let hasXsrf = extractDesktopXsrfToken(cookie) != nil
        let hasSession = extractCookieValue(cookie, name: "WBPSESS") != nil
        return hasXsrf && hasSession
    }

    static func sanitizeWeiboComCookieHeader(_ cookie: String) -> String {
        var cookieMap: [String: String] = [:]
        for part in cookie.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !val.isEmpty, val.lowercased() != "deleted" else { continue }
            if mobileOnlyCookieNames.contains(key.uppercased()) { continue }
            if key == "XSRF-TOKEN" && isLikelyMobileXsrfToken(val) { continue }
            cookieMap[key] = val
        }
        return cookieMap
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    static func buildCookieHeader(from cookies: [HTTPCookie], forHost targetHost: String = "weibo.com") -> String {
        let lowerHost = targetHost.lowercased()
        let preferCn = lowerHost.contains("weibo.cn")
        var latest: [String: String] = [:]

        if !preferCn {
            // Strictly isolate `.weibo.com` cookies when `.weibo.com` already carries `SUB`,
            // so `.weibo.cn` tokens (`XSRF-TOKEN`, `MLOGIN`, `M_WEIBOCN_PARAMS`) never poison desktop calls.
            let weiboComCookies = cookies.filter { $0.domain.lowercased().contains("weibo.com") }
            let hasDesktopSub = weiboComCookies.contains { $0.name == "SUB" && $0.value.count > 4 }
            if hasDesktopSub {
                for cookie in weiboComCookies {
                    let name = cookie.name.trimmingCharacters(in: .whitespaces)
                    let value = cookie.value.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty, !value.isEmpty, value.lowercased() != "deleted" else { continue }
                    if mobileOnlyCookieNames.contains(name.uppercased()) { continue }
                    if name == "XSRF-TOKEN" && isLikelyMobileXsrfToken(value) { continue }
                    latest[name] = value
                }
                return latest
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: "; ")
            }
        }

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
        let joined = latest
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
        return preferCn ? joined : sanitizeWeiboComCookieHeader(joined)
    }

    func upsertAccount(
        uid: String,
        screenName: String,
        avatarUrl: String?,
        cookieHeader: String,
        webCookiesToSync: [HTTPCookie]? = nil
    ) async {
        guard !uid.isEmpty else { return }
        let cleanHeader = Self.sanitizeWeiboComCookieHeader(cookieHeader)
        let finalHeader = Self.hasAuthenticatedCookie(cleanHeader) ? cleanHeader : cookieHeader
        if let index = accounts.firstIndex(where: { $0.uid == uid }) {
            accounts[index].screenName = screenName.isEmpty ? accounts[index].screenName : screenName
            accounts[index].avatarUrl = avatarUrl ?? accounts[index].avatarUrl
            accounts[index].cookieHeader = finalHeader
            accounts[index].updatedAt = Date()
        } else {
            accounts.insert(
                SavedAccount(
                    uid: uid,
                    screenName: screenName.isEmpty ? "微博用户" : screenName,
                    avatarUrl: avatarUrl,
                    cookieHeader: finalHeader,
                    updatedAt: Date()
                ),
                at: 0
            )
        }
        // Clear previous account's default WKWebView cookies and seed the new account's cookies
        // BEFORE bumping sessionEpoch so ContentView/HomeTimelineView never race with cookie cleanup.
        await clearWKWebViewSessionData()
        if let webCookiesToSync, !webCookiesToSync.isEmpty {
            await syncRawCookiesToWKWebView(webCookiesToSync)
        }
        await syncCookieHeaderToWKWebView(finalHeader)
        invalidatedSubToken = nil
        activeUid = uid
        sessionEpoch += 1
        save()
    }

    func updateActiveCookie(_ cookieHeader: String) {
        let cleanHeader = Self.sanitizeWeiboComCookieHeader(cookieHeader)
        guard Self.hasAuthenticatedCookie(cleanHeader) else { return }
        guard let uid = activeUid,
              let index = accounts.firstIndex(where: { $0.uid == uid }) else {
            return
        }
        if let newSub = Self.extractCookieValue(cleanHeader, name: "SUB"),
           let invalidated = invalidatedSubToken,
           newSub != invalidated {
            invalidatedSubToken = nil
        }
        accounts[index].cookieHeader = cleanHeader
        accounts[index].updatedAt = Date()
        save()
    }

    /// Merges refreshed desktop `.weibo.com` cookies (e.g. XSRF-TOKEN, WBPSESS, SUB) returned via Set-Cookie
    /// without bumping `sessionEpoch` so views stay stable. Strictly ignores non-`weibo.com` responses
    /// (such as `m.weibo.cn`) so mobile tokens never corrupt desktop `weibo.com` requests.
    func mergeResponseCookies(from response: HTTPURLResponse, url: URL?) {
        guard let targetURL = response.url ?? url,
              let host = targetURL.host?.lowercased(),
              host == "weibo.com" || host.hasSuffix(".weibo.com") else {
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
        mergeWeiboComCookies(parsed)
    }

    /// Merges `.weibo.com` cookies harvested from WKWebsiteDataStore or HTTP responses into the active account.
    func mergeWeiboComCookies(_ cookies: [HTTPCookie]) {
        guard !cookies.isEmpty,
              let uid = activeUid,
              let index = accounts.firstIndex(where: { $0.uid == uid }) else {
            return
        }

        let desktopCookies = cookies.filter { cookie in
            let dom = cookie.domain.lowercased()
            return dom == "weibo.com" || dom.hasSuffix(".weibo.com")
        }
        guard !desktopCookies.isEmpty else { return }

        var cookieMap: [String: String] = [:]
        for part in Self.sanitizeWeiboComCookieHeader(accounts[index].cookieHeader).split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { cookieMap[key] = val }
        }

        var changed = false
        for cookie in desktopCookies {
            let name = cookie.name.trimmingCharacters(in: .whitespaces)
            let value = cookie.value.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty, value.lowercased() != "deleted" else { continue }
            if Self.mobileOnlyCookieNames.contains(name.uppercased()) { continue }
            if name == "XSRF-TOKEN" && Self.isLikelyMobileXsrfToken(value) { continue }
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
        if let newSub = Self.extractCookieValue(merged, name: "SUB"),
           let invalidated = invalidatedSubToken,
           newSub != invalidated {
            invalidatedSubToken = nil
        }
        accounts[index].cookieHeader = merged
        accounts[index].updatedAt = Date()
        save()
    }

    func switchAccount(to uid: String) async {
        guard let target = accounts.first(where: { $0.uid == uid }) else { return }
        await clearWKWebViewSessionData()
        await syncCookieHeaderToWKWebView(target.cookieHeader)
        invalidatedSubToken = nil
        activeUid = uid
        sessionEpoch += 1
        save()
    }

    /// Sign out of the active account while keeping saved accounts list intact unless removed.
    func logoutCurrentAccount() async {
        invalidatedSubToken = nil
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
            invalidatedSubToken = nil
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

    func syncDesktopCookieHeaderToWKWebView(_ header: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let domains = [".weibo.com", "weibo.com"]
        let pairs = Self.sanitizeWeiboComCookieHeader(header)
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

    func syncRawCookiesToWKWebView(_ cookies: [HTTPCookie]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            guard domain.contains("weibo.com") || domain.contains("weibo.cn") || domain.contains("sina.com.cn") else {
                continue
            }
            let name = cookie.name.trimmingCharacters(in: .whitespaces)
            let value = cookie.value.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty, value.lowercased() != "deleted" else { continue }
            if domain.contains("weibo.com") &&
                (Self.mobileOnlyCookieNames.contains(name.uppercased()) || (name == "XSRF-TOKEN" && Self.isLikelyMobileXsrfToken(value))) {
                continue
            }
            await store.setCookie(cookie)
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
                // Never copy desktop XSRF-TOKEN to `.weibo.cn` or mobile-only cookies to `.weibo.com`
                if domain.contains("weibo.com") && (Self.mobileOnlyCookieNames.contains(name.uppercased()) || (name == "XSRF-TOKEN" && Self.isLikelyMobileXsrfToken(value))) {
                    continue
                }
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
        if var decoded = try? JSONDecoder().decode([SavedAccount].self, from: data) {
            var sanitizedAny = false
            for idx in decoded.indices {
                let cleaned = Self.sanitizeWeiboComCookieHeader(decoded[idx].cookieHeader)
                if Self.hasAuthenticatedCookie(cleaned) && cleaned != decoded[idx].cookieHeader {
                    decoded[idx].cookieHeader = cleaned
                    sanitizedAny = true
                }
            }
            accounts = decoded
            if sanitizedAny {
                save()
            }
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
