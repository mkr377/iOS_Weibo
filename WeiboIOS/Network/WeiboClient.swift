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
            return "未登录或登录态已失效，请在「我的 → 设置 → 账号管理」中登录"
        case .invalidURL:
            return "请求地址无效"
        case .httpError(let code, let detail):
            return "请求失败（\(code)）：\(detail)"
        case .htmlResponse:
            return "登录态可能已失效，请重新登录"
        case .serverError(let message):
            return message
        }
    }
}

@MainActor
final class WeiboClient {
    static let desktopUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private let accountStore: WeiboAccountStore
    private let session: URLSession

    init(accountStore: WeiboAccountStore) {
        self.accountStore = accountStore
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config)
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
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        if let xsrf = WeiboAccountStore.extractCookieValue(cookie, name: "XSRF-TOKEN"),
           let decoded = xsrf.removingPercentEncoding {
            request.setValue(decoded, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
    }

    private func perform(_ request: URLRequest) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WeiboClientError.serverError("网络响应异常")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(http.statusCode) else {
            throw WeiboClientError.httpError(http.statusCode, String(body.prefix(120)))
        }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            throw WeiboClientError.htmlResponse
        }
        return body
    }

    func fetchJson(
        path: String,
        params: [String: String] = [:],
        referer: String = WeiboEndpoints.home,
        overrideCookie: String? = nil
    ) async throws -> String {
        let cookie = try overrideCookie ?? requireCookie()
        var components = URLComponents(string: "https://weibo.com\(path)")
        if !params.isEmpty {
            components?.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw WeiboClientError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        applyHeaders(to: &request, cookie: cookie, referer: referer)
        return try await perform(request)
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

    // MARK: - Auth

    func fetchCurrentUserConfig(cookie: String? = nil) async throws -> (uid: String, screenName: String, avatarUrl: String?) {
        let raw = try await fetchJson(path: WeiboEndpoints.config, overrideCookie: cookie)
        guard let info = WeiboJsonParser.parseCurrentUserConfig(raw) else {
            throw WeiboClientError.serverError("未能读取当前账号信息，请确认已完成微博登录")
        }
        return info
    }

    // MARK: - Timeline

    func loadTimeline(kind: TimelineKind, cursor: String? = nil) async throws -> TimelinePage {
        switch kind {
        case .following:
            var params: [String: String] = [
                "list_id": "110001768015440",
                "refresh": "4",
                "count": "20",
                "fid": "110001768015440",
            ]
            if let cursor { params["max_id"] = cursor } else { params["since_id"] = "0" }
            let raw = try await fetchJson(path: WeiboEndpoints.following, params: params)
            return WeiboJsonParser.parseTimeline(raw)

        case .original:
            var params: [String: String] = [
                "list_id": "110001768015440",
                "refresh": cursor == nil ? "4" : "0",
                "count": "20",
                "fid": "110001768015440",
                "is_ori": "1",
            ]
            if let cursor { params["max_id"] = cursor } else { params["since_id"] = "0" }
            let raw = try await fetchJson(path: WeiboEndpoints.following, params: params)
            let parsed = WeiboJsonParser.parseTimeline(raw)
            let filtered = parsed.items.filter { !$0.isRepost }
            return TimelinePage(items: filtered, nextCursor: parsed.nextCursor)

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

    // MARK: - Detail, Long Text, Comments & Reposts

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

    func postStatus(content: String, visibility: WeiboPostVisibility) async throws {
        let cookie = try requireCookie()
        guard let configUrl = URL(string: "https://m.weibo.cn/api/config") else {
            throw WeiboClientError.invalidURL
        }
        var cfgReq = URLRequest(url: configUrl)
        applyHeaders(to: &cfgReq, cookie: cookie, referer: "https://m.weibo.cn/", origin: "https://m.weibo.cn")
        let cfgRaw = try await perform(cfgReq)
        var stToken = ""
        if let data = cfgRaw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let inner = json["data"] as? [String: Any],
           let st = inner["st"] as? String {
            stToken = st
        }
        if stToken.isEmpty {
            stToken = WeiboAccountStore.extractCookieValue(cookie, name: "XSRF-TOKEN")?.removingPercentEncoding ?? ""
        }
        guard !stToken.isEmpty else {
            throw WeiboClientError.serverError("无法获取发布令牌，请稍后重试")
        }

        guard let postUrl = URL(string: "https://m.weibo.cn/api/statuses/update") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: postUrl)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/compose/", origin: "https://m.weibo.cn")
        let params: [String: String] = [
            "content": content.trimmingCharacters(in: .whitespacesAndNewlines),
            "visible": String(visibility.rawValue),
            "st": stToken,
        ]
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
        guard let profile = WeiboJsonParser.parseUserProfile(raw) else {
            throw WeiboClientError.serverError("无法解析用户资料")
        }
        return profile
    }

    func loadUserTimeline(uid: String, page: Int = 1) async throws -> TimelinePage {
        let raw = try await fetchJson(
            path: WeiboEndpoints.userTimeline,
            params: ["uid": uid, "page": String(page), "feature": "0"],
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

    func loadHotSearch() async throws -> [HotSearchItem] {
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

    func searchStatusesViaMweibo(query: String, page: Int = 1) async throws -> TimelinePage {
        let cookie = try requireCookie()
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let url = URL(string: "https://m.weibo.cn/api/container/getIndex?containerid=100103type%3D1%26q%3D\(encoded)&page_type=searchall&page=\(page)") else {
            throw WeiboClientError.invalidURL
        }
        var req = URLRequest(url: url)
        applyHeaders(to: &req, cookie: cookie, referer: "https://m.weibo.cn/search?containerid=100103type%3D1%26q%3D\(encoded)", origin: "https://m.weibo.cn")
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
}
