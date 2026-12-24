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

    var activeAccount: SavedAccount? {
        guard let activeUid else { return accounts.first }
        return accounts.first { $0.uid == activeUid } ?? accounts.first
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

    static func buildCookieHeader(from cookies: [HTTPCookie]) -> String {
        var latest: [String: String] = [:]
        for cookie in cookies {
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

    func upsertAccount(uid: String, screenName: String, avatarUrl: String?, cookieHeader: String) {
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
                    screenName: screenName.isEmpty ? "用户 \(uid)" : screenName,
                    avatarUrl: avatarUrl,
                    cookieHeader: cookieHeader,
                    updatedAt: Date()
                ),
                at: 0
            )
        }
        activeUid = uid
        save()
    }

    func updateActiveCookie(_ cookieHeader: String) {
        guard Self.hasAuthenticatedCookie(cookieHeader) else { return }
        guard let uid = activeUid ?? accounts.first?.uid,
              let index = accounts.firstIndex(where: { $0.uid == uid }) else {
            return
        }
        accounts[index].cookieHeader = cookieHeader
        accounts[index].updatedAt = Date()
        save()
    }

    func switchAccount(to uid: String) async {
        guard let target = accounts.first(where: { $0.uid == uid }) else { return }
        activeUid = uid
        save()
        await syncCookieHeaderToWKWebView(target.cookieHeader)
    }

    func removeAccount(uid: String) async {
        accounts.removeAll { $0.uid == uid }
        if activeUid == uid {
            activeUid = accounts.first?.uid
        }
        save()
        if let next = activeAccount {
            await syncCookieHeaderToWKWebView(next.cookieHeader)
        } else {
            await clearWKWebViewCookies()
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

    func clearWKWebViewCookies() async {
        let dataStore = WKWebsiteDataStore.default()
        let cookies = await dataStore.httpCookieStore.allCookies()
        for cookie in cookies where cookie.domain.contains("weibo") {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
    }

    // MARK: - Persistence (Keychain with UserDefaults active UID)

    private func load() {
        activeUid = UserDefaults.standard.string(forKey: Self.activeUidKey)
        guard let data = readKeychain() else { return }
        if let decoded = try? JSONDecoder().decode([SavedAccount].self, from: data) {
            accounts = decoded
        }
    }

    private func save() {
        UserDefaults.standard.set(activeUid, forKey: Self.activeUidKey)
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
