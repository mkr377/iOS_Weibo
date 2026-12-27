import Foundation

enum WeiboClientError: LocalizedError {
    case notLoggedIn
    case invalidURL
    case httpError(Int, String)
    case htmlResponse
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "请先登录微博账号"
        case .invalidURL:
            return "请求异常，请稍后重试"
        case .httpError(let code, _):
            if code == 401 || code == 403 {
                return "登录状态已失效，请重新登录"
            }
            return "网络请求异常，请稍后重试"
        case .htmlResponse:
            return "登录状态已失效，请重新登录"
        case .serverError(let message):
            return message
        }
    }
}

/// Blocks HTTP 3xx auto-redirects on AJAX API calls (mirrors Android `instanceFollowRedirects = false`)
/// so a redirect to a visitor/login page is immediately caught as HTTP 302 instead of silently returning HTML.
private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
final class WeiboClient {
    static let desktopUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private enum FollowingFeedSource: Equatable {
        case desktop(
            path: String,
            listId: String?,
            fid: String?,
            referer: String,
            omitSinceId: Bool = false,
            fastRefresh: Bool = false,
            forceBridge: Bool = false
        )
    }

    static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private let accountStore: WeiboAccountStore
    private let session: URLSession
    private let noRedirectDelegate = NoRedirectSessionDelegate()
    let desktopBridge: WeiboDesktopBridge
    private var specialFollowGid: String?
    private var latestTimelineGid: String?
    private var latestTimelineApiPath: String?
    private var allFollowingGid: String?
    private var allFollowingApiPath: String?
    private var activeFollowingSource: FollowingFeedSource?
    private var activeOriginalSource: FollowingFeedSource?

    init(accountStore: WeiboAccountStore) {
        self.accountStore = accountStore
        self.desktopBridge = WeiboDesktopBridge(accountStore: accountStore)
        // Ephemeral config with nil URLCache ensures timeline pull-to-refresh never serves stale cached HTTP responses.
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config, delegate: noRedirectDelegate, delegateQueue: nil)
    }

    func resetSessionCache() {
        specialFollowGid = nil
        latestTimelineGid = nil
        latestTimelineApiPath = nil
        allFollowingGid = nil
        allFollowingApiPath = nil
        activeFollowingSource = nil
        activeOriginalSource = nil
        desktopBridge.resetSession()
    }

    private func requireCookie() throws -> String {
        guard let cookie = accountStore.activeAccount?.cookieHeader,
              WeiboAccountStore.hasAuthenticatedCookie(cookie) else {
            throw WeiboClientError.notLoggedIn
        }
        return cookie
    }

    private func applyHeaders(
        to request: inout URLRequest,
        cookie: String,
        referer: String,
        origin: String = "https://weibo.com"
    ) {
        let isDesktopWeibo = origin.lowercased().contains("weibo.com")
        let effectiveCookie = isDesktopWeibo ? WeiboAccountStore.sanitizeWeiboComCookieHeader(cookie) : cookie
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(isDesktopWeibo ? Self.desktopUserAgent : Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(effectiveCookie, forHTTPHeaderField: "Cookie")
        if isDesktopWeibo {
            if let xsrf = WeiboAccountStore.extractDesktopXsrfToken(effectiveCookie) {
                request.setValue(xsrf, forHTTPHeaderField: "X-XSRF-TOKEN")
            }
        } else if let xsrf = WeiboAccountStore.extractCookieValue(effectiveCookie, name: "XSRF-TOKEN"),
                  let decoded = xsrf.removingPercentEncoding {
            request.setValue(decoded, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
    }

    private func perform(_ request: URLRequest, mergeResponseCookies: Bool = true) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WeiboClientError.serverError("网络响应异常")
        }
        if mergeResponseCookies {
            accountStore.mergeResponseCookies(from: http, url: request.url)
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(http.statusCode) else {
            throw WeiboClientError.httpError(http.statusCode, String(body.prefix(80)))
        }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            throw WeiboClientError.htmlResponse
        }
        return body
    }

    private func ensureDesktopSessionTokensIfNeeded() async {
        guard let cookie = accountStore.activeAccount?.cookieHeader,
              WeiboAccountStore.hasAuthenticatedCookie(cookie) else {
            return
        }
        if WeiboAccountStore.hasWeiboDesktopSessionTokens(cookie) {
            return
        }
        // Load https://weibo.com/ in the guarded background WKWebView to harvest genuine
        // `.weibo.com` XSRF-TOKEN + WBPSESS cookies (same role as Android's background WebView).
        _ = await desktopBridge.ensureWeiboOriginReady(forceReload: false)
    }

    private func shouldFallbackToDesktopBridge(_ error: Error) -> Bool {
        if let clientError = error as? WeiboClientError {
            switch clientError {
            case .htmlResponse:
                return true
            case .httpError(let code, _):
                return code == 301 || code == 302 || code == 303 || code == 307 || code == 401 || code == 403
            default:
                return false
            }
        }
        return false
    }

    func fetchJson(
        path: String,
        params: [String: String] = [:],
        referer: String = WeiboEndpoints.home,
        overrideCookie: String? = nil,
        allowBridgeFallback: Bool = true
    ) async throws -> String {
        let cookie = try overrideCookie ?? requireCookie()
        var components = URLComponents(string: "https://weibo.com\(path)")
        if !params.isEmpty {
            var items = components?.queryItems ?? []
            let existing = Set(items.map(\.name))
            for key in params.keys.sorted() where !existing.contains(key) {
                items.append(URLQueryItem(name: key, value: params[key]))
            }
            components?.queryItems = items
        }
        guard let url = components?.url else { throw WeiboClientError.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        applyHeaders(to: &request, cookie: cookie, referer: referer)
        do {
            let raw = try await perform(request, mergeResponseCookies: overrideCookie == nil)
            if overrideCookie == nil && allowBridgeFallback,
               WeiboJsonParser.timelineRejectionReason(raw) != nil {
                if let bridgeRaw = try? await desktopBridge.fetchDesktopJson(path: path, params: params),
                   WeiboJsonParser.timelineRejectionReason(bridgeRaw) == nil {
                    return bridgeRaw
                }
            }
            return raw
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            if overrideCookie == nil && allowBridgeFallback && shouldFallbackToDesktopBridge(error) {
                if let bridgeRaw = try? await desktopBridge.fetchDesktopJson(path: path, params: params) {
                    return bridgeRaw
                }
            }
            throw error
        }
    }

    func postForm(
        path: String,
        params: [String: String],
        referer: String = WeiboEndpoints.home
    ) async throws -> String {
        let cookie = try requireCookie()
        guard let url = URL(string: "https://weibo.com\(path)") else { throw WeiboClientError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &request, cookie: cookie, referer: referer)

        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))
        let body = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        request.httpBody = body.data(using: .utf8)
        return try await perform(request)
    }

    func postJson(
        path: String,
        payload: [String: Any],
        referer: String = WeiboEndpoints.home
    ) async throws -> String {
        let cookie = try requireCookie()
        guard let url = URL(string: "https://weibo.com\(path)") else { throw WeiboClientError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &request, cookie: cookie, referer: referer)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await perform(request)
    }

    // MARK: - Auth & Groups

    func fetchCurrentUserConfig(
        cookie: String? = nil,
        mweiboCookie: String? = nil,
        webPageFallback: (uid: String, screenName: String, avatarUrl: String?)? = nil
    ) async throws -> (uid: String, screenName: String, avatarUrl: String?) {
        var resolved: (uid: String, screenName: String, avatarUrl: String?)? = nil

        // 1. Try desktop weibo.com/ajax/config
        if let raw = try? await fetchJson(path: WeiboEndpoints.config, overrideCookie: cookie),
           let info = WeiboJsonParser.parseCurrentUserConfig(raw) {
            resolved = info
        }

        // 2. Fallback to m.weibo.cn/api/config (exact same fallback as original Android WeiboWebSession)
        if resolved == nil {
            let mobileCookie = mweiboCookie ?? cookie ?? (try? requireCookie())
            if let mobileCookie,
               WeiboAccountStore.hasAuthenticatedCookie(mobileCookie),
               let url = URL(string: "https://m.weibo.cn/api/config") {
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                applyHeaders(to: &req, cookie: mobileCookie, referer: "https://m.weibo.cn/", origin: "https://m.weibo.cn")
                if let raw = try? await perform(req, mergeResponseCookies: false),
                   let info = WeiboJsonParser.parseCurrentUserConfig(raw) {
                    resolved = info
                }
            }
        }

        // 3. Fallback to window.$CONFIG extracted directly from the already-loaded weibo.com web page
        if resolved == nil, let fb = webPageFallback, !fb.uid.isEmpty, fb.uid != "0" {
            resolved = fb
        }

        guard var info = resolved else {
            throw WeiboClientError.serverError("未能读取当前账号信息，请确认已完成登录")
        }

        // 4. Enrich screenName & avatar via /ajax/profile/info when config only returned uid
        if info.screenName == "微博用户" || info.avatarUrl == nil {
            if let profileRaw = try? await fetchJson(
                path: WeiboEndpoints.profileInfo,
                params: ["uid": info.uid],
                referer: "https://weibo.com/u/\(info.uid)",
                overrideCookie: cookie
            ),
            let profile = WeiboJsonParser.parseUserProfile(profileRaw) {
                info = (
                    uid: info.uid,
                    screenName: profile.screenName.isEmpty ? info.screenName : profile.screenName,
                    avatarUrl: profile.avatarUrl ?? info.avatarUrl
                )
            }
        }

        return info
    }

    func loadTimelineGroups() async throws -> [TimelineGroup] {
        do {
            let raw = try await fetchJson(
                path: WeiboEndpoints.allGroups,
                params: ["is_new_segment": "1", "fetch_hot": "1"]
            )
            let parsed = WeiboJsonParser.parseTimelineGroups(raw)
            if let special = parsed.specialFollowGid { specialFollowGid = special }
            if let latest = parsed.latestTimelineGid { latestTimelineGid = latest }
            if let latestPath = parsed.latestTimelineApiPath { latestTimelineApiPath = latestPath }
            if let allFollowing = parsed.allFollowingGid { allFollowingGid = allFollowing }
            if let allPath = parsed.allFollowingApiPath { allFollowingApiPath = allPath }
            if !parsed.groups.isEmpty || latestTimelineGid != nil || allFollowingGid != nil {
                return parsed.groups
            }
        } catch {
            // Fall through to profile/getGroups
        }
        let fallbackRaw = try await fetchJson(
            path: WeiboEndpoints.profileGroups,
            params: ["showBilateral": "0"]
        )
        let fallback = WeiboJsonParser.parseTimelineGroups(fallbackRaw)
        if let special = fallback.specialFollowGid { specialFollowGid = special }
        if let latest = fallback.latestTimelineGid { latestTimelineGid = latest }
        if let latestPath = fallback.latestTimelineApiPath { latestTimelineApiPath = latestPath }
        if let allFollowing = fallback.allFollowingGid { allFollowingGid = allFollowing }
        if let allPath = fallback.allFollowingApiPath { allFollowingApiPath = allPath }
        return fallback.groups
    }

    private func resolvedLatestListId() -> String? {
        if let gid = latestTimelineGid, !gid.isEmpty {
            return gid
        }
        if let uid = accountStore.activeUid ?? accountStore.activeAccount?.uid, !uid.isEmpty {
            return "11000\(uid)"
        }
        return nil
    }

    private func resolvedAllFollowingListId() -> String? {
        if let gid = allFollowingGid, !gid.isEmpty {
            return gid
        }
        if let uid = accountStore.activeUid ?? accountStore.activeAccount?.uid, !uid.isEmpty {
            return "10001\(uid)"
        }
        return nil
    }

    private func normalizedDesktopApiPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("/ajax/") {
            return trimmed
        }
        if trimmed.hasPrefix("ajax/") {
            return "/" + trimmed
        }
        if let url = URL(string: trimmed), url.path.hasPrefix("/ajax/") {
            return url.path
        }
        return nil
    }

    private func fetchFollowingSourcePage(
        _ source: FollowingFeedSource,
        cursor: String?,
        originalOnly: Bool
    ) async throws -> TimelinePage {
        switch source {
        case .desktop(let path, let listId, let fid, let referer, let omitSinceId, let fastRefresh, let forceBridge):
            let refreshParam: String = {
                if cursor != nil {
                    return (path == WeiboEndpoints.following && !originalOnly) ? "4" : "0"
                }
                return omitSinceId ? "1" : "4"
            }()
            var params: [String: String] = [
                "refresh": refreshParam,
                "count": path == WeiboEndpoints.groupTimeline ? "25" : "20",
            ]
            if fastRefresh {
                params["fast_refresh"] = "1"
            }
            if let listId, !listId.isEmpty {
                params["list_id"] = listId
            }
            if let fid, !fid.isEmpty {
                params["fid"] = fid
            }
            if originalOnly {
                params["is_ori"] = "1"
            }
            if let cursor, !cursor.isEmpty {
                params["max_id"] = cursor
            } else if !omitSinceId {
                params["since_id"] = "0"
            }

            let raw: String
            if forceBridge {
                raw = try await desktopBridge.fetchDesktopJson(path: path, params: params)
            } else {
                raw = try await fetchJson(path: path, params: params, referer: referer)
            }
            if let reason = WeiboJsonParser.timelineRejectionReason(raw) {
                throw WeiboClientError.serverError(reason)
            }
            return WeiboJsonParser.parseTimeline(raw)
        }
    }

    /// Mirrors Android `loadOriginalFollowingTimeline`: loops up to 4 pages until >= 10 original
    /// (non-repost) items are collected so a repost-heavy page never looks empty.
    private func fetchFollowingSource(
        _ source: FollowingFeedSource,
        cursor: String?,
        originalOnly: Bool
    ) async throws -> TimelinePage {
        guard originalOnly else {
            return try await fetchFollowingSourcePage(source, cursor: cursor, originalOnly: false)
        }
        var collected: [FeedItem] = []
        var seenIds: Set<String> = []
        var currentCursor = cursor
        var latestNextCursor: String?
        let maxPages = 4
        let minItemsTarget = 10

        for _ in 0..<maxPages {
            let parsed = try await fetchFollowingSourcePage(source, cursor: currentCursor, originalOnly: true)
            for item in parsed.items where !item.isRepost {
                if seenIds.insert(item.id).inserted {
                    collected.append(item)
                }
            }
            let candidateNext = parsed.nextCursor.flatMap { !$0.isEmpty && $0 != currentCursor ? $0 : nil }
                ?? parsed.items.last.flatMap { !$0.id.isEmpty && $0.id != currentCursor ? $0.id : nil }
            latestNextCursor = candidateNext
            if collected.count >= minItemsTarget || parsed.items.isEmpty || candidateNext == nil {
                break
            }
            currentCursor = candidateNext
        }
        return TimelinePage(items: collected, nextCursor: latestNextCursor)
    }

    private func buildFollowingCandidates(cursor: String?) -> [FollowingFeedSource] {
        var sources: [FollowingFeedSource] = []
        func appendUnique(_ source: FollowingFeedSource) {
            if !sources.contains(source) {
                sources.append(source)
            }
        }

        let latestId = resolvedLatestListId()
        let allId = resolvedAllFollowingListId()

        // 1. Android-proven primary chronological endpoint (`/ajax/feed/friendstimeline`, list_id=110001768015440)
        appendUnique(.desktop(
            path: WeiboEndpoints.following,
            listId: WeiboEndpoints.legacyLatestListId,
            fid: WeiboEndpoints.legacyLatestListId,
            referer: WeiboEndpoints.home
        ))

        // 2. Account-specific chronological "最新微博" gid (`11000<uid>` or server-returned gid)
        if let latestId {
            appendUnique(.desktop(
                path: WeiboEndpoints.following,
                listId: latestId,
                fid: latestId,
                referer: WeiboEndpoints.home
            ))
        }

        // 3. Server-declared apipath for "最新微博" from allGroups (if distinct)
        if let apiPath = normalizedDesktopApiPath(latestTimelineApiPath), let latestId {
            let fid = apiPath == WeiboEndpoints.following ? latestId : nil
            appendUnique(.desktop(path: apiPath, listId: latestId, fid: fid, referer: WeiboEndpoints.home))
        }

        // 4. Refresh-without-since_id variant on friendstimeline (for accounts where since_id=0 returns empty)
        if cursor == nil {
            appendUnique(.desktop(
                path: WeiboEndpoints.following,
                listId: WeiboEndpoints.legacyLatestListId,
                fid: WeiboEndpoints.legacyLatestListId,
                referer: WeiboEndpoints.home,
                omitSinceId: true,
                fastRefresh: true
            ))
            if let latestId {
                appendUnique(.desktop(
                    path: WeiboEndpoints.following,
                    listId: latestId,
                    fid: latestId,
                    referer: WeiboEndpoints.home,
                    omitSinceId: true,
                    fastRefresh: true
                ))
            }
        }

        // 5. Same-origin WKWebView desktop fetch fallback (handles soft WBPSESS/XSRF/TLS empty-200 responses)
        appendUnique(.desktop(
            path: WeiboEndpoints.following,
            listId: WeiboEndpoints.legacyLatestListId,
            fid: WeiboEndpoints.legacyLatestListId,
            referer: WeiboEndpoints.home,
            forceBridge: true
        ))
        if let latestId {
            appendUnique(.desktop(
                path: WeiboEndpoints.following,
                listId: latestId,
                fid: latestId,
                referer: WeiboEndpoints.home,
                forceBridge: true
            ))
        }

        // 6. Desktop groupstimeline fallback with latest gid
        if let latestId {
            appendUnique(.desktop(
                path: WeiboEndpoints.groupTimeline,
                listId: latestId,
                fid: nil,
                referer: "https://weibo.com/mygroups?gid=\(latestId)",
                omitSinceId: cursor == nil,
                fastRefresh: true
            ))
        }

        // 7. Last-resort desktop unreadfriendstimeline via WKWebView bridge
        if let allId {
            appendUnique(.desktop(
                path: WeiboEndpoints.unreadFollowing,
                listId: allId,
                fid: nil,
                referer: WeiboEndpoints.home,
                omitSinceId: cursor == nil,
                forceBridge: true
            ))
        }

        return sources
    }

    // MARK: - Timeline

    func loadTimeline(selection: TimelineSelection, cursor: String? = nil) async throws -> TimelinePage {
        switch selection {
        case .customGroup(let group):
            var params: [String: String] = [
                "list_id": group.id,
                "refresh": cursor == nil ? "4" : "0",
                "count": "25",
            ]
            if let cursor { params["max_id"] = cursor } else { params["since_id"] = "0" }
            let raw = try await fetchJson(
                path: WeiboEndpoints.groupTimeline,
                params: params,
                referer: "https://weibo.com/mygroups?gid=\(group.id)"
            )
            return WeiboJsonParser.parseTimeline(raw)

        case .builtIn(let kind):
            return try await loadBuiltInTimeline(kind: kind, cursor: cursor)
        }
    }

    private func loadBuiltInTimeline(kind: TimelineKind, cursor: String? = nil) async throws -> TimelinePage {
        switch kind {
        case .following:
            if let cursor, let activeSource = activeFollowingSource {
                return try await fetchFollowingSource(activeSource, cursor: cursor, originalOnly: false)
            }
            if cursor == nil {
                await ensureDesktopSessionTokensIfNeeded()
                if latestTimelineGid == nil && allFollowingGid == nil {
                    _ = try? await loadTimelineGroups()
                }
            }
            let candidates = buildFollowingCandidates(cursor: cursor)
            var lastError: Error?
            var hadEmptySuccess = false
            for source in candidates {
                do {
                    let page = try await fetchFollowingSource(source, cursor: cursor, originalOnly: false)
                    if !page.items.isEmpty {
                        activeFollowingSource = source
                        return page
                    }
                    hadEmptySuccess = true
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled {
                        throw error
                    }
                    lastError = error
                }
            }
            if !hadEmptySuccess, let lastError {
                throw lastError
            }
            return TimelinePage(items: [], nextCursor: nil)

        case .original:
            if let cursor, let activeSource = activeOriginalSource {
                return try await fetchFollowingSource(activeSource, cursor: cursor, originalOnly: true)
            }
            if cursor == nil {
                await ensureDesktopSessionTokensIfNeeded()
                if latestTimelineGid == nil && allFollowingGid == nil {
                    _ = try? await loadTimelineGroups()
                }
            }
            let candidates = buildFollowingCandidates(cursor: cursor)
            var lastError: Error?
            var hadEmptySuccess = false
            for source in candidates {
                do {
                    let page = try await fetchFollowingSource(source, cursor: cursor, originalOnly: true)
                    if !page.items.isEmpty {
                        activeOriginalSource = source
                        return page
                    }
                    hadEmptySuccess = true
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled {
                        throw error
                    }
                    lastError = error
                }
            }
            if !hadEmptySuccess, let lastError {
                throw lastError
            }
            return TimelinePage(items: [], nextCursor: nil)

        case .friendsCircle:
            var params: [String: String] = [
                "list_id": WeiboEndpoints.friendsCircleGid,
                "refresh": "4",
                "fast_refresh": "1",
                "count": "25",
            ]
            if let cursor { params["max_id"] = cursor }
            let raw = try await fetchJson(
                path: WeiboEndpoints.groupTimeline,
                params: params,
                referer: "https://weibo.com/mygroups?gid=\(WeiboEndpoints.friendsCircleGid)"
            )
            return WeiboJsonParser.parseTimeline(raw)

        case .specialFollowing:
            if specialFollowGid == nil {
                _ = try? await loadTimelineGroups()
            }
            guard let gid = specialFollowGid, !gid.isEmpty else {
                throw WeiboClientError.serverError("尚未找到特别关注分组")
            }
            var params: [String: String] = [
                "list_id": gid,
                "refresh": "4",
                "fast_refresh": "1",
                "count": "25",
            ]
            if let cursor { params["max_id"] = cursor }
            let raw = try await fetchJson(
                path: WeiboEndpoints.groupTimeline,
                params: params,
                referer: "https://weibo.com/mygroups?gid=\(gid)"
            )
            return WeiboJsonParser.parseTimeline(raw)

        case .hot:
            let raw = try await fetchJson(
                path: WeiboEndpoints.hotTimeline,
                params: [
                    "group_id": "102803",
                    "containerid": "102803",
                    "extparam": "discover|new_feed",
                    "refresh": "0",
                    "count": "20",
                    "max_id": cursor ?? "0",
                ],
                referer: "https://weibo.com/hot/weibo/102803"
            )
            return WeiboJsonParser.parseTimeline(raw)

        case .favorites, .liked:
            guard let uid = accountStore.activeUid ?? accountStore.activeAccount?.uid else {
                throw WeiboClientError.notLoggedIn
            }
            let page = Int(cursor ?? "1") ?? 1
            let path = kind == .favorites ? WeiboEndpoints.favorites : WeiboEndpoints.likedStatuses
            var params = ["uid": uid, "page": String(page)]
            if kind == .liked { params["relate"] = "fans" }
            let raw = try await fetchJson(
                path: path,
                params: params,
                referer: kind == .favorites ? "https://weibo.com/fav" : WeiboEndpoints.home
            )
            return WeiboJsonParser.parsePersonalFeed(raw, page: page)
        }
    }

    // MARK: - Detail, Long Text, Comments, Reposts & Like Users

    func loadStatusDetail(statusId: String) async throws -> FeedItem? {
        let raw = try await fetchJson(
            path: WeiboEndpoints.statusDetail,
            params: ["id": statusId],
            referer: "https://weibo.com/detail/\(statusId)"
        )
        return WeiboJsonParser.parseStatusDetail(raw)
    }

    func expandLongText(statusId: String) async throws -> String? {
        let raw = try await fetchJson(
            path: WeiboEndpoints.statusLongText,
            params: ["id": statusId],
            referer: "https://weibo.com/detail/\(statusId)"
        )
        return WeiboJsonParser.parseLongText(raw)
    }

    func loadComments(item: FeedItem, sort: CommentSort, cursor: String? = nil) async throws -> CommentsPage {
        var params: [String: String] = [
            "id": item.id,
            "uid": item.authorId,
            "flow": sort.rawValue,
            "is_reload": cursor == nil ? "1" : "0",
            "is_show_bulletin": "2",
            "is_mix": "0",
            "count": "20",
            "fetch_level": "0",
            "locale": "zh",
        ]
        if let cursor { params["max_id"] = cursor }
        let raw = try await fetchJson(
            path: WeiboEndpoints.statusComments,
            params: params,
            referer: "https://weibo.com/detail/\(item.statusId)"
        )
        return WeiboJsonParser.parseComments(raw)
    }

    func loadReposts(item: FeedItem, page: Int = 1) async throws -> RepostsPage {
        let raw = try await fetchJson(
            path: WeiboEndpoints.statusRepostTimeline,
            params: [
                "id": item.id,
                "page": String(page),
                "moduleID": "feed",
                "count": "20",
            ],
            referer: "https://weibo.com/\(item.authorId)/\(item.statusId)"
        )
        return WeiboJsonParser.parseReposts(raw, page: page)
    }

    func loadLikeUsers(item: FeedItem, page: Int = 1) async throws -> LikeUsersPage {
        let cookie = try requireCookie()
        guard let url = URL(string: "https://m.weibo.cn/api/attitudes/show?id=\(item.id)&page=\(page)") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: url)
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/detail/\(item.id)", origin: "https://m.weibo.cn")
        let raw = try await perform(req)
        return WeiboJsonParser.parseLikeUsers(raw, page: page)
    }

    // MARK: - Actions

    func setLike(item: FeedItem, like: Bool) async throws {
        let path = like ? WeiboEndpoints.setLike : WeiboEndpoints.cancelLike
        let raw = try await postForm(
            path: path,
            params: ["id": item.id],
            referer: "https://weibo.com/detail/\(item.statusId)"
        )
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: like ? "点赞失败" : "取消点赞失败")
    }

    func setFavorite(item: FeedItem, favorite: Bool) async throws {
        let path = favorite ? WeiboEndpoints.statusFavoriteCreate : WeiboEndpoints.statusFavoriteDestroy
        let raw = try await postJson(
            path: path,
            payload: ["id": item.id],
            referer: "https://weibo.com/fav"
        )
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: favorite ? "收藏失败" : "取消收藏失败")
    }

    func postComment(item: FeedItem, text: String, replyToCommentId: String? = nil, alsoRepost: Bool = false) async throws {
        var params: [String: String] = [
            "id": item.id,
            "comment": text.trimmingCharacters(in: .whitespacesAndNewlines),
            "pic_id": "",
            "is_repost": alsoRepost ? "1" : "0",
            "comment_ori": "0",
            "is_comment": "0",
            "fp": "",
        ]
        let path: String
        if let cid = replyToCommentId, !cid.isEmpty {
            params["cid"] = cid
            path = WeiboEndpoints.commentReply
        } else {
            path = WeiboEndpoints.commentCreate
        }
        let raw = try await postForm(
            path: path,
            params: params,
            referer: "https://weibo.com/detail/\(item.statusId)"
        )
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "评论发布失败")
    }

    func repost(item: FeedItem, text: String, alsoComment: Bool) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let comment: String
        if item.retweetedStatus != nil {
            comment = "\(trimmed)//@\(item.authorName):\(item.text)"
        } else {
            comment = trimmed.isEmpty ? "转发微博" : trimmed
        }
        let raw = try await postForm(
            path: WeiboEndpoints.statusRepost,
            params: [
                "id": item.id,
                "comment": comment,
                "is_comment": alsoComment ? "1" : "0",
                "pic_id": "",
            ],
            referer: "https://weibo.com/detail/\(item.statusId)"
        )
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "转发失败")
    }

    func deleteStatus(statusId: String) async throws {
        let raw = try await postForm(
            path: WeiboEndpoints.statusDestroy,
            params: ["id": statusId],
            referer: "https://weibo.com/detail/\(statusId)"
        )
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "删除微博失败")
    }

    private func fetchMweiboStToken(cookie: String) async throws -> String {
        guard let configUrl = URL(string: "https://m.weibo.cn/api/config") else {
            throw WeiboClientError.invalidURL
        }
        var cfgReq = URLRequest(url: configUrl)
        applyHeaders(to: &cfgReq, cookie: cookie, referer: "https://m.weibo.cn/", origin: "https://m.weibo.cn")
        let cfgRaw = try await perform(cfgReq)
        if let data = cfgRaw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let inner = json["data"] as? [String: Any],
           let st = inner["st"] as? String, !st.isEmpty {
            return st
        }
        if let xsrf = WeiboAccountStore.extractCookieValue(cookie, name: "XSRF-TOKEN")?.removingPercentEncoding,
           !xsrf.isEmpty {
            return xsrf
        }
        throw WeiboClientError.serverError("无法获取发布凭据，请稍后重试")
    }

    func uploadStatusImage(_ jpegData: Data) async throws -> String {
        let cookie = try requireCookie()
        let st = try await fetchMweiboStToken(cookie: cookie)
        guard let url = URL(string: "https://m.weibo.cn/api/statuses/uploadPic") else {
            throw WeiboClientError.invalidURL
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/compose/", origin: "https://m.weibo.cn")

        var body = Data()
        func append(_ string: String) {
            if let d = string.data(using: .utf8) { body.append(d) }
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"type\"\r\n\r\njson\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"st\"\r\n\r\n\(st)\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"pic\"; filename=\"photo.jpg\"\r\n")
        append("Content-Type: image/jpeg\r\n\r\n")
        body.append(jpegData)
        append("\r\n--\(boundary)--\r\n")
        req.httpBody = body

        let raw = try await perform(req)
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let picId = json["pic_id"] as? String, !picId.isEmpty else {
            throw WeiboClientError.serverError("图片上传失败，请稍后重试")
        }
        return picId
    }

    func postStatus(content: String, visibility: WeiboPostVisibility, picIds: [String] = []) async throws {
        let cookie = try requireCookie()
        let stToken = try await fetchMweiboStToken(cookie: cookie)
        guard let postUrl = URL(string: "https://m.weibo.cn/api/statuses/update") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: postUrl)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/compose/", origin: "https://m.weibo.cn")
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [String: String] = [
            "content": trimmed.isEmpty && !picIds.isEmpty ? "分享图片" : trimmed,
            "visible": String(visibility.rawValue),
            "st": stToken,
        ]
        if !picIds.isEmpty {
            params["picId"] = picIds.joined(separator: ",")
        }
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))
        let body = params.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        req.httpBody = body.data(using: .utf8)
        let raw = try await perform(req)
        try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "微博发布失败")
    }

    // MARK: - Profile

    func loadUserProfile(uid: String) async throws -> UserProfile {
        let raw = try await fetchJson(
            path: WeiboEndpoints.profileInfo,
            params: ["uid": uid],
            referer: "https://weibo.com/u/\(uid)"
        )
        guard var profile = WeiboJsonParser.parseUserProfile(raw) else {
            throw WeiboClientError.serverError("无法读取用户资料")
        }
        if profile.ipLocation == nil,
           let detailRaw = try? await fetchJson(
                path: WeiboEndpoints.profileDetail,
                params: ["uid": uid],
                referer: "https://weibo.com/u/\(uid)"
           ),
           let ip = WeiboJsonParser.parseProfileDetailIp(detailRaw) {
            profile = UserProfile(
                id: profile.id,
                screenName: profile.screenName,
                avatarUrl: profile.avatarUrl,
                description: profile.description,
                location: profile.location,
                ipLocation: ip,
                verifiedReason: profile.verifiedReason,
                verification: profile.verification,
                followingCount: profile.followingCount,
                followersCount: profile.followersCount,
                statusesCount: profile.statusesCount,
                coverUrl: profile.coverUrl,
                following: profile.following,
                followMe: profile.followMe,
                specialFollowing: profile.specialFollowing,
                gender: profile.gender
            )
        }
        return profile
    }

    func loadUserTimeline(uid: String, page: Int = 1, originalOnly: Bool = false) async throws -> TimelinePage {
        if !originalOnly {
            let raw = try await fetchJson(
                path: WeiboEndpoints.userTimeline,
                params: ["uid": uid, "page": String(page), "feature": "0"],
                referer: "https://weibo.com/u/\(uid)"
            )
            return WeiboJsonParser.parseUserTimeline(raw, uid: uid, page: page)
        }
        // Mirrors Android `WeiboWebSession.loadUserTimeline(originalOnly = true)`:
        // fetches up to 3 pages when `feature=1` still contains reposts or sparse originals.
        var collected: [FeedItem] = []
        var seenIds: Set<String> = []
        var currentPage = page
        var latestNextCursor: String?
        let maxAttempts = 3

        for _ in 0..<maxAttempts {
            let raw = try await fetchJson(
                path: WeiboEndpoints.userTimeline,
                params: ["uid": uid, "page": String(currentPage), "feature": "1"],
                referer: "https://weibo.com/u/\(uid)"
            )
            let parsed = WeiboJsonParser.parseUserTimeline(raw, uid: uid, page: currentPage)
            for item in parsed.items where !item.isRepost {
                if seenIds.insert(item.id).inserted {
                    collected.append(item)
                }
            }
            latestNextCursor = parsed.nextCursor
            guard let nextNum = parsed.nextCursor.flatMap(Int.init),
                  collected.isEmpty,
                  !parsed.items.isEmpty,
                  nextNum > currentPage else {
                break
            }
            currentPage = nextNum
        }
        return TimelinePage(items: collected, nextCursor: latestNextCursor)
    }

    func searchUserPosts(uid: String, query: String, page: Int = 1) async throws -> TimelinePage {
        let raw = try await fetchJson(
            path: WeiboEndpoints.userSearch,
            params: ["uid": uid, "page": String(page), "feature": "0", "q": query],
            referer: "https://weibo.com/u/\(uid)"
        )
        return WeiboJsonParser.parseUserTimeline(raw, page: page)
    }

    func loadUserLiked(uid: String, page: Int = 1) async throws -> TimelinePage {
        let raw = try await fetchJson(
            path: WeiboEndpoints.likedStatuses,
            params: ["uid": uid, "relate": "fans", "page": String(page)],
            referer: "https://weibo.com/u/\(uid)"
        )
        return WeiboJsonParser.parsePersonalFeed(raw, page: page)
    }

    func loadImageWall(uid: String) async throws -> [FeedImage] {
        let raw = try await fetchJson(
            path: WeiboEndpoints.profileImageWall,
            params: ["uid": uid, "sinceid": "0", "has_album": "true"],
            referer: "https://weibo.com/u/\(uid)"
        )
        return WeiboJsonParser.parseImageWall(raw)
    }

    func setFollow(uid: String, follow: Bool) async throws {
        if follow {
            let raw = try await postJson(
                path: WeiboEndpoints.followCreate,
                payload: ["friend_uid": uid],
                referer: "https://weibo.com/u/\(uid)"
            )
            try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "关注失败")
        } else {
            let raw = try await postForm(
                path: WeiboEndpoints.followDestroy,
                params: ["uid": uid],
                referer: "https://weibo.com/u/\(uid)"
            )
            try WeiboJsonParser.assertMutationSuccess(raw, defaultError: "取消关注失败")
        }
    }

    func loadFriends(uid: String, followers: Bool, page: Int = 1) async throws -> RelationPage {
        var params: [String: String] = ["uid": uid, "page": String(page)]
        if followers { params["relate"] = "fans" }
        let raw = try await fetchJson(
            path: WeiboEndpoints.friends,
            params: params,
            referer: "https://weibo.com/u/\(uid)"
        )
        return WeiboJsonParser.parseFriendsPage(raw)
    }

    // MARK: - Search

    func loadHotSearch(personal: Bool = false) async throws -> [HotSearchItem] {
        if personal {
            let raw = try await fetchJson(
                path: WeiboEndpoints.searchBand,
                params: ["last_tab": "mine"]
            )
            let parsed = WeiboJsonParser.parseHotSearch(raw)
            if !parsed.isEmpty { return parsed }
        }
        let raw = try await fetchJson(
            path: WeiboEndpoints.searchBand,
            params: ["last_tab": "hot"]
        )
        return WeiboJsonParser.parseHotSearch(raw)
    }

    func loadSearchSuggest(query: String) async throws -> SearchSuggestResult {
        let raw = try await fetchJson(
            path: WeiboEndpoints.searchSide,
            params: ["q": query.trimmingCharacters(in: .whitespaces)]
        )
        return WeiboJsonParser.parseSearchSuggest(raw)
    }

    func searchStatuses(query: String, sort: SearchWeiboSort = .comprehensive, page: Int = 1) async throws -> TimelinePage {
        let cookie = try requireCookie()
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?#%+"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        let containerId = "100103type%3D\(sort.mweiboType)%26q%3D\(encoded)"
        guard let url = URL(string: "https://m.weibo.cn/api/container/getIndex?containerid=\(containerId)&page_type=searchall&page=\(page)") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: url)
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/search?containerid=\(containerId)", origin: "https://m.weibo.cn")
        let raw = try await perform(req)
        guard let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = root["data"] as? [String: Any],
              let cards = inner["cards"] as? [[String: Any]] else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        var items: [FeedItem] = []
        for card in cards {
            if let mblog = card["mblog"] as? [String: Any], let parsed = WeiboJsonParser.parseFeedItem(mblog) {
                items.append(parsed)
            }
            if let group = card["card_group"] as? [[String: Any]] {
                for sub in group {
                    if let mblog = sub["mblog"] as? [String: Any], let parsed = WeiboJsonParser.parseFeedItem(mblog) {
                        items.append(parsed)
                    }
                }
            }
        }
        return TimelinePage(items: items, nextCursor: items.isEmpty ? nil : String(page + 1))
    }

    func searchUsers(query: String, page: Int = 1) async throws -> [SearchUserItem] {
        let cookie = try requireCookie()
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?#%+"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        let containerId = "100103type%3D3%26q%3D\(encoded)"
        guard let url = URL(string: "https://m.weibo.cn/api/container/getIndex?containerid=\(containerId)&page_type=searchall&page=\(page)") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: url)
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/search?containerid=\(containerId)", origin: "https://m.weibo.cn")
        let raw = try await perform(req)
        guard let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = root["data"] as? [String: Any],
              let cards = inner["cards"] as? [[String: Any]] else {
            return []
        }
        var users: [SearchUserItem] = []
        var seen: Set<String> = []
        func appendUser(_ dict: [String: Any]) {
            let uid = (dict["idstr"] as? String) ?? (dict["id"] as? NSNumber)?.stringValue ?? (dict["id"] as? String) ?? ""
            guard !uid.isEmpty, !seen.contains(uid) else { return }
            seen.insert(uid)
            let avatar = (dict["avatar_large"] as? String) ?? (dict["profile_image_url"] as? String)
            let followers = (dict["followers_count_str"] as? String)
                ?? WeiboJsonParser.formatCount((dict["followers_count"] as? NSNumber)?.int64Value ?? 0)
            users.append(SearchUserItem(
                id: uid,
                screenName: (dict["screen_name"] as? String) ?? "用户",
                avatarUrl: avatar?.hasPrefix("//") == true ? "https:" + avatar! : avatar,
                description: (dict["description"] as? String) ?? "",
                followersCount: followers,
                verified: (dict["verified"] as? Bool) ?? ((dict["verified"] as? NSNumber)?.intValue != 0),
                verification: WeiboJsonParser.parseUserVerification(dict)
            ))
        }
        for card in cards {
            if let user = card["user"] as? [String: Any] { appendUser(user) }
            if let group = card["card_group"] as? [[String: Any]] {
                for sub in group {
                    if let user = sub["user"] as? [String: Any] { appendUser(user) }
                }
            }
        }
        return users
    }
}
