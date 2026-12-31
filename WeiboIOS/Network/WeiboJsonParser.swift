import Foundation

enum WeiboJsonParser {
    // MARK: - Helpers

    private static func jsonObject(from raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func dictArray(_ value: Any?) -> [[String: Any]]? {
        guard let arr = value as? [Any] else { return nil }
        let dicts = arr.compactMap { $0 as? [String: Any] }
        return dicts.isEmpty && !arr.isEmpty ? nil : dicts
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let s as String:
            return s.isEmpty || s == "null" ? nil : s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        default:
            return nil
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let n as NSNumber:
            return n.intValue
        case let s as String:
            return Int(s.trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        switch value {
        case let n as NSNumber:
            return n.int64Value
        case let s as String:
            return Int64(s.trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool {
        switch value {
        case let b as Bool:
            return b
        case let n as NSNumber:
            return n.intValue != 0
        case let s as String:
            let lower = s.trimmingCharacters(in: .whitespaces).lowercased()
            return lower == "true" || lower == "1"
        default:
            return false
        }
    }

    private static func normalizeUrl(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "null" else {
            return nil
        }
        if s.hasPrefix("//") {
            s = "https:" + s
        } else if s.hasPrefix("http://") {
            s = "https://" + s.dropFirst(7)
        }
        return s
    }

    static func parseUserVerification(_ user: [String: Any]?) -> UserVerification? {
        guard let user else { return nil }
        if user["verified"] != nil && !boolValue(user["verified"]) {
            return nil
        }
        let vType = intValue(user["verified_type"]) ?? -1
        let vExt = intValue(user["verified_type_ext"]) ?? 0
        switch vType {
        case 0:
            switch vExt {
            case 1: return .gold
            case 2: return .orange
            default: return .yellow
            }
        case 1...7:
            if vExt == -1 { return .grey }
            if vType == 3 && vExt == 53 { return .red }
            return .blue
        default:
            return nil
        }
    }

    static func formatCount(_ count: Int64) -> String {
        if count <= 0 { return "0" }
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000.0)
                .replacingOccurrences(of: ".0亿", with: "亿")
        }
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000.0)
                .replacingOccurrences(of: ".0万", with: "万")
        }
        return String(count)
    }

    static func bumpDisplayCount(_ current: String, delta: Int) -> String {
        if current.contains("万") || current.contains("亿") { return current }
        let base = Int64(current) ?? 0
        let next = max(0, base + Int64(delta))
        return formatCount(next)
    }

    static func stripHtml(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<img[^>]*alt=\"([^\"]*)\"[^>]*>", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "<img[^>]*alt='([^']*)'[^>]*>", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeHtmlEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHtmlEntities(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func extractEmoticons(from html: String) -> [String: String] {
        var map: [String: String] = [:]
        let pattern = "<img[^>]*alt=[\"'](\\[[^\\]]+\\])[\"'][^>]*src=[\"']([^\"']+)[\"'][^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return map
        }
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let phrase = ns.substring(with: match.range(at: 1))
            if let url = normalizeUrl(ns.substring(with: match.range(at: 2))) {
                map[phrase] = url
            }
        }
        return map
    }

    // MARK: - Mutation Validation

    static func assertMutationSuccess(_ raw: String, defaultError: String) throws {
        if let authReason = WeiboAuthDetection.detectAuthExpiredInJson(raw) {
            throw WeiboClientError.authExpired(authReason)
        }
        guard let root = jsonObject(from: raw) else {
            throw WeiboClientError.serverError(defaultError)
        }
        if let ok = intValue(root["ok"]), ok == 1 {
            return
        }
        let msg = stringValue(root["msg"])
            ?? stringValue(root["message"])
            ?? stringValue(root["error"])
            ?? defaultError
        if WeiboAuthDetection.isAuthHintMessage(msg) {
            throw WeiboClientError.authExpired(msg)
        }
        throw WeiboClientError.serverError(UserFriendlyMessages.sanitize(msg, fallback: defaultError))
    }

    // MARK: - User Config

    static func parseCurrentUserConfig(_ raw: String) -> (uid: String, screenName: String, avatarUrl: String?)? {
        guard let root = jsonObject(from: raw) else { return nil }
        let data = (root["data"] as? [String: Any]) ?? root
        let user = (data["user"] as? [String: Any])
            ?? (data["login_user"] as? [String: Any])
            ?? (data["userInfo"] as? [String: Any])
            ?? data

        let uid = stringValue(data["uid"])
            ?? stringValue(data["id"])
            ?? stringValue(data["idstr"])
            ?? stringValue(user["idstr"])
            ?? stringValue(user["id"])
        guard let uid, uid != "0" else { return nil }

        let screenName = stringValue(user["screen_name"])
            ?? stringValue(user["name"])
            ?? stringValue(data["screen_name"])
            ?? "微博用户"
        let avatar = normalizeUrl(
            stringValue(user["avatar_large"])
                ?? stringValue(user["profile_image_url"])
                ?? stringValue(user["avatar_hd"])
        )
        return (uid, screenName, avatar)
    }

    // MARK: - Timeline Groups (/ajax/feed/allGroups & /ajax/profile/getGroups)

    private static let customGroupSectionTitles: Set<String> = ["我的分组", "自定义分组"]
    private static let ignoredGroupSectionTitles: Set<String> = [
        "默认分组", "系统分组", "订阅分组", "智能分组", "推荐分组",
        "我的频道", "频道推荐", "热门微博", "发现"
    ]
    private static let reservedGroupNames: Set<String> = [
        "全部关注", "最新微博", "互相关注", "悄悄关注", "特别关注", "好友圈",
        "原创", "视频", "V+微博", "V+会员", "专属关注", "群微博", "超话",
        "未分组", "热门", "推荐", "同城", "实时", "榜单",
        "默认分组", "系统分组", "我的分组", "自定义分组", "订阅分组",
        "智能分组", "推荐分组", "我的频道", "频道推荐"
    ]
    private static let systemGroupTypes: Set<String> = [
        "1", "5", "9", "10", "20", "8888", "system", "sys", "smart", "recommend", "channel"
    ]

    struct ParsedTimelineGroups {
        let groups: [TimelineGroup]
        let specialFollowGid: String?
        let latestTimelineGid: String?
        let latestTimelineApiPath: String?
        let allFollowingGid: String?
        let allFollowingApiPath: String?
    }

    static func parseTimelineGroups(_ raw: String) -> ParsedTimelineGroups {
        guard let root = jsonObject(from: raw) else {
            return ParsedTimelineGroups(
                groups: [],
                specialFollowGid: nil,
                latestTimelineGid: nil,
                latestTimelineApiPath: nil,
                allFollowingGid: nil,
                allFollowingApiPath: nil
            )
        }
        var specialInfo: (gid: String, apiPath: String?)?
        var latestInfo: (gid: String, apiPath: String?)?
        var allFollowingInfo: (gid: String, apiPath: String?)?
        findNamedGroupInfo(in: root, targetNames: ["特别关注"], result: &specialInfo)
        findNamedGroupInfo(in: root, targetNames: ["最新微博"], result: &latestInfo)
        findNamedGroupInfo(in: root, targetNames: ["全部关注"], result: &allFollowingInfo)

        var collected: [TimelineGroup] = []
        var seenIds: Set<String> = []

        let topGroups = dictArray(root["groups"])
            ?? dictArray((root["data"] as? [String: Any])?["groups"])

        if let topGroups, hasCategorizedSections(topGroups) {
            for section in topGroups {
                let title = (stringValue(section["title"]) ?? "").trimmingCharacters(in: .whitespaces)
                guard customGroupSectionTitles.contains(title) else { continue }
                let list = dictArray(section["group"]) ?? dictArray(section["lists"]) ?? []
                collectCustomGroups(from: list, into: &collected, seenIds: &seenIds)
            }
            return ParsedTimelineGroups(
                groups: collected,
                specialFollowGid: specialInfo?.gid,
                latestTimelineGid: latestInfo?.gid,
                latestTimelineApiPath: latestInfo?.apiPath,
                allFollowingGid: allFollowingInfo?.gid,
                allFollowingApiPath: allFollowingInfo?.apiPath
            )
        }

        let data = root["data"] as? [String: Any]
        let candidates: [[String: Any]] =
            dictArray(data?["custom"])
            ?? dictArray(data?["lists"])
            ?? dictArray(data?["groups"])
            ?? dictArray(root["custom"])
            ?? dictArray(root["lists"])
            ?? topGroups
            ?? []
        collectCustomGroups(from: candidates, into: &collected, seenIds: &seenIds)
        return ParsedTimelineGroups(
            groups: collected,
            specialFollowGid: specialInfo?.gid,
            latestTimelineGid: latestInfo?.gid,
            latestTimelineApiPath: latestInfo?.apiPath,
            allFollowingGid: allFollowingInfo?.gid,
            allFollowingApiPath: allFollowingInfo?.apiPath
        )
    }

    private static func findNamedGroupInfo(
        in node: Any,
        targetNames: Set<String>,
        result: inout (gid: String, apiPath: String?)?
    ) {
        if result != nil { return }
        if let dict = node as? [String: Any] {
            let titles = [stringValue(dict["title"]), stringValue(dict["name"]), stringValue(dict["name_cn"])]
                .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            if titles.contains(where: { targetNames.contains($0) }) {
                if let gid = stringValue(dict["gid"])
                    ?? stringValue(dict["list_id"])
                    ?? stringValue(dict["group_id"])
                    ?? stringValue(dict["id"]),
                   gid != "0" {
                    let apiPath = stringValue(dict["apipath"]) ?? stringValue(dict["api_path"])
                    result = (gid: gid, apiPath: apiPath)
                    return
                }
            }
            for (_, v) in dict {
                findNamedGroupInfo(in: v, targetNames: targetNames, result: &result)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                findNamedGroupInfo(in: item, targetNames: targetNames, result: &result)
            }
        }
    }

    private static func hasCategorizedSections(_ sections: [[String: Any]]) -> Bool {
        sections.contains { obj in
            let title = (stringValue(obj["title"]) ?? "").trimmingCharacters(in: .whitespaces)
            return dictArray(obj["group"]) != nil
                || customGroupSectionTitles.contains(title)
                || ignoredGroupSectionTitles.contains(title)
        }
    }

    private static func collectCustomGroups(
        from list: [[String: Any]],
        into target: inout [TimelineGroup],
        seenIds: inout Set<String>
    ) {
        for item in list {
            if let nested = dictArray(item["group"]) ?? dictArray(item["lists"]) {
                let title = (stringValue(item["title"]) ?? "").trimmingCharacters(in: .whitespaces)
                if title.isEmpty || customGroupSectionTitles.contains(title) {
                    collectCustomGroups(from: nested, into: &target, seenIds: &seenIds)
                }
                continue
            }
            guard let id = stringValue(item["gid"]) ?? stringValue(item["group_id"]) ?? stringValue(item["id"]),
                  id != "0", !id.hasPrefix("102803"), !seenIds.contains(id) else {
                continue
            }
            let name = (stringValue(item["title"]) ?? stringValue(item["name"]) ?? stringValue(item["name_cn"]) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !reservedGroupNames.contains(name) else { continue }
            if let sysGroup = intValue(item["sysgroup"]), sysGroup != 0 { continue }
            if let groupType = stringValue(item["type"])?.lowercased(), systemGroupTypes.contains(groupType) {
                continue
            }
            seenIds.insert(id)
            target.append(TimelineGroup(id: id, name: name))
        }
    }

    // MARK: - Timeline Parsing

    /// Returns a server error message if the JSON explicitly rejected the request (`ok != 1`)
    /// and returned no timeline entries. Prevents failed/expired sessions from looking like empty feeds.
    static func timelineRejectionReason(_ raw: String) -> String? {
        if let authReason = WeiboAuthDetection.detectAuthExpiredInJson(raw) {
            return "登录状态已失效(\(authReason))"
        }
        guard let root = jsonObject(from: raw) else {
            return "微博接口响应解析失败"
        }
        if let ok = intValue(root["ok"]), ok != 1 {
            let data = root["data"] as? [String: Any]
            let hasAnyList =
                !(dictArray(root["statuses"])?.isEmpty ?? true)
                || !(dictArray(data?["statuses"])?.isEmpty ?? true)
                || !(dictArray(data?["list"])?.isEmpty ?? true)
                || !(dictArray(root["list"])?.isEmpty ?? true)
                || !(dictArray(data?["cards"])?.isEmpty ?? true)
                || !(dictArray(root["cards"])?.isEmpty ?? true)
            if !hasAnyList {
                return stringValue(root["msg"])
                    ?? stringValue(root["message"])
                    ?? stringValue(root["error"])
                    ?? "登录状态可能已失效(ok=\(ok))"
            }
        }
        return nil
    }

    static func parseTimeline(_ raw: String) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let data = root["data"] as? [String: Any]
        let rawEntries: [[String: Any]] =
            dictArray(root["statuses"])
            ?? dictArray(data?["statuses"])
            ?? dictArray(data?["list"])
            ?? dictArray(root["list"])
            ?? dictArray(data?["cards"])
            ?? dictArray(root["cards"])
            ?? []

        var statusObjects: [[String: Any]] = []
        for entry in rawEntries {
            if let mblog = entry["mblog"] as? [String: Any] {
                statusObjects.append(mblog)
            } else if let nestedStatus = entry["status"] as? [String: Any] {
                statusObjects.append(nestedStatus)
            } else if let cardGroup = dictArray(entry["card_group"]) {
                for sub in cardGroup {
                    if let mblog = sub["mblog"] as? [String: Any] {
                        statusObjects.append(mblog)
                    }
                }
            } else {
                statusObjects.append(entry)
            }
        }

        let items = statusObjects.compactMap { status -> FeedItem? in
            if looksLikeAd(status) { return nil }
            return parseFeedItem(status)
        }
        let rawCursor = stringValue(root["max_id_str"])
            ?? stringValue(root["max_id"])
            ?? stringValue(data?["max_id_str"])
            ?? stringValue(data?["max_id"])
            ?? stringValue(data?["next_cursor"])
            ?? items.last?.id
        let nextCursor = (rawCursor == "0" || rawCursor?.isEmpty == true) ? nil : rawCursor
        return TimelinePage(items: items, nextCursor: nextCursor)
    }

    private static func looksLikeAd(_ status: [String: Any]) -> Bool {
        if boolValue(status["is_ad"]) { return true }
        if status["ad_state"] != nil && !(status["ad_state"] is NSNull) {
            if let num = intValue(status["ad_state"]) {
                if num != 0 { return true }
            } else {
                return true
            }
        }
        if status["promotion"] != nil && !(status["promotion"] is NSNull) { return true }
        if status["ad_marked"] != nil && !(status["ad_marked"] is NSNull) {
            if let num = intValue(status["ad_marked"]) {
                if num != 0 { return true }
            } else if boolValue(status["ad_marked"]) {
                return true
            }
        }
        let typeName = stringValue(status["mblogtypename"]) ?? ""
        let titleText = stringValue(status["title"])
            ?? stringValue((status["title"] as? [String: Any])?["text"])
            ?? ""
        if typeName.contains("广告") || titleText.contains("广告") {
            return true
        }
        return false
    }

    static func parsePersonalFeed(_ raw: String, page: Int) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let data = root["data"] as? [String: Any]
        let list = dictArray(data?["list"])
            ?? dictArray(data?["statuses"])
            ?? dictArray(root["statuses"])
            ?? dictArray(root["list"])
            ?? []
        let items = list.compactMap { entry -> FeedItem? in
            if let nested = entry["status"] as? [String: Any] {
                return parseFeedItem(nested)
            }
            if let mblog = entry["mblog"] as? [String: Any] {
                return parseFeedItem(mblog)
            }
            return parseFeedItem(entry)
        }
        let nextCursor = items.isEmpty ? nil : String(page + 1)
        return TimelinePage(items: items, nextCursor: nextCursor)
    }

    static func parseUserTimeline(_ raw: String, uid: String? = nil, page: Int) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let data = root["data"] as? [String: Any]
        let list = dictArray(data?["list"])
            ?? dictArray(data?["statuses"])
            ?? dictArray(root["statuses"])
            ?? dictArray(root["list"])
            ?? []
        let parsed = list.compactMap { status -> FeedItem? in
            if looksLikeAd(status) { return nil }
            return parseFeedItem(status)
        }
        let expectedUid = uid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let items: [FeedItem]
        if expectedUid.isEmpty {
            items = parsed
        } else {
            let filtered = parsed.filter { $0.authorId.isEmpty || $0.authorId == expectedUid }
            items = filtered.isEmpty ? parsed : filtered
        }
        let nextCursor = parsed.isEmpty ? nil : String(page + 1)
        return TimelinePage(items: items, nextCursor: nextCursor)
    }

    static func parseStatusDetail(_ raw: String) -> FeedItem? {
        guard let root = jsonObject(from: raw) else { return nil }
        if let data = root["data"] as? [String: Any], !data.isEmpty {
            return parseFeedItem(data)
        }
        return parseFeedItem(root)
    }

    static func parseLongText(_ raw: String) -> String? {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any],
              let content = stringValue(data["longTextContent"]) else {
            return nil
        }
        let cleaned = stripHtml(content)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func parseFeedItem(_ status: [String: Any], allowRetweeted: Bool = true) -> FeedItem? {
        let id = stringValue(status["idstr"]) ?? stringValue(status["id"]) ?? ""
        let mblogId = stringValue(status["mblogid"]) ?? id
        guard !id.isEmpty || !mblogId.isEmpty else { return nil }

        let user = status["user"] as? [String: Any]
        let authorId = stringValue(user?["idstr"]) ?? stringValue(user?["id"]) ?? ""
        let authorName = stringValue(user?["screen_name"]) ?? stringValue(user?["name"]) ?? "微博用户"
        let avatarUrl = normalizeUrl(
            stringValue(user?["avatar_large"])
                ?? stringValue(user?["avatar_hd"])
                ?? stringValue(user?["profile_image_url"])
        )
        let verified = boolValue(user?["verified"])
        let verifiedType = intValue(user?["verified_type"]) ?? -1
        let verification = parseUserVerification(user)

        let rawText = stringValue(status["text_raw"])
            ?? stringValue(status["raw_text"])
            ?? stringValue(status["text"])
            ?? ""
        let htmlText = stringValue(status["text"]) ?? rawText
        var text = (status["text_raw"] != nil || status["raw_text"] != nil) ? rawText : stripHtml(htmlText)
        let emoticons = extractEmoticons(from: htmlText)

        let isLongText = boolValue(status["isLongText"])
        let requiresFetch = isLongText && (text.contains("全文") || text.hasSuffix("...") || text.hasSuffix("…"))
        // Remove trailing literal "展开" / "...全文" so UI renders clean themed "...全文"
        if requiresFetch {
            for suffix in ["...全文", "…全文", "全文", "...展开", "展开"] {
                if text.hasSuffix(suffix) {
                    text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }

        let sourceRaw = stringValue(status["source"])
        let source = sourceRaw.map { stripHtml($0) }.flatMap { $0.isEmpty ? nil : $0 }

        let ipLocation = stringValue(status["region_name"])?
            .replacingOccurrences(of: "发布于 ", with: "")
            .trimmingCharacters(in: .whitespaces)

        let tagStruct = status["tag_struct"] as? [[String: Any]]
        let poiTag = tagStruct?.first { ($0["tag_type"] as? Int) == 1 || (stringValue($0["url_type_pic"])?.contains("poi") == true) }
        let locationName = stringValue(poiTag?["tag_name"])
        let locationUrl = normalizeUrl(stringValue(poiTag?["scheme"]) ?? stringValue(poiTag?["tag_url"]))

        let reposts = formatCount(int64Value(status["reposts_count"]) ?? 0)
        let comments = formatCount(int64Value(status["comments_count"]) ?? 0)
        let likes = formatCount(int64Value(status["attitudes_count"]) ?? 0)
        let liked = boolValue(status["favorited_like"]) || (intValue(status["attitudes_status"]) ?? 0) > 0
        let favorited = boolValue(status["favorited"])

        let retweetedDict = allowRetweeted ? (status["retweeted_status"] as? [String: Any]) : nil
        let mediaBelongsToRetweeted = retweetedDict.map { shouldAttachMediaToRetweeted(outer: status, retweeted: $0) } ?? false

        let retweeted: FeedItem?
        if var rt = retweetedDict {
            // Weibo repost payloads frequently place the original post's video/live page_info,
            // mix_media_info, pic_infos, or url_struct on the outer status.
            // Forward missing media & matching url_struct entries to the quoted original post.
            if rt["page_info"] == nil && (mediaBelongsToRetweeted || hasVideoOrLivePageInfo(status) || hasDynamicCoverPageInfo(status)),
               let outerPageInfo = status["page_info"] {
                rt["page_info"] = outerPageInfo
            }
            if !hasMixMediaVideo(rt) && hasMixMediaVideo(status),
               let outerMix = status["mix_media_info"] {
                rt["mix_media_info"] = outerMix
            }
            if mediaBelongsToRetweeted {
                if (rt["pic_ids"] as? [Any])?.isEmpty ?? true, let outerPicIds = status["pic_ids"] {
                    rt["pic_ids"] = outerPicIds
                }
                if (rt["pic_infos"] as? [String: Any])?.isEmpty ?? true, let outerPicInfos = status["pic_infos"] {
                    rt["pic_infos"] = outerPicInfos
                }
            }
            mergeRetweetedUrlStruct(outer: status, retweeted: &rt, inheritAllFromOuter: mediaBelongsToRetweeted)
            retweeted = parseFeedItem(rt, allowRetweeted: false)
        } else {
            retweeted = nil
        }

        // Reposts on Weibo cannot carry their own standalone video alongside a quoted status;
        // any video attached to the outer status belongs to the quoted original post.
        let medias: [FeedMedia] = (retweeted != nil || mediaBelongsToRetweeted) ? [] : parseMedias(from: status)
        let parsedImages = mediaBelongsToRetweeted ? [] : parseImages(from: status)
        let images: [FeedImage]
        if !parsedImages.isEmpty {
            images = parsedImages
        } else if !mediaBelongsToRetweeted && medias.isEmpty {
            images = parseDynamicCovers(from: status)
        } else {
            images = []
        }

        let imageShortUrls = extractImageShortUrls(from: status)
        let rawUrlEntities = parseUrlEntities(from: status, excludingShortUrls: imageShortUrls)
        let shouldStripVideoLinks = (retweeted != nil) || !medias.isEmpty
        var urlEntities = rawUrlEntities
        if !imageShortUrls.isEmpty {
            for shortUrl in imageShortUrls {
                text = text.replacingOccurrences(of: shortUrl, with: "")
            }
            text = text
                .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if shouldStripVideoLinks {
            let videoEntities = rawUrlEntities.filter(isVideoUrlEntity)
            if !videoEntities.isEmpty {
                urlEntities = rawUrlEntities.filter { !isVideoUrlEntity($0) }
                for entity in videoEntities {
                    text = text.replacingOccurrences(of: entity.shortUrl, with: "")
                    if !entity.displayTitle.isEmpty {
                        text = text.replacingOccurrences(of: "L\(entity.displayTitle)", with: "")
                        text = text.replacingOccurrences(of: entity.displayTitle, with: "")
                    }
                }
                text = text
                    .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let editCount = intValue(status["edit_count"]) ?? 0
        let isEdited = editCount > 0 || boolValue(status["is_edit"]) || boolValue(status["edited"])
        let titleText = stringValue((status["title"] as? [String: Any])?["text"])
        let isPinned = (intValue(status["isTop"]) ?? 0) > 0 || titleText == "置顶"
        let visibility = (status["visible"] as? [String: Any])
            .flatMap { intValue($0["type"]) }
            .flatMap(WeiboPostVisibility.fromApiValue)

        return FeedItem(
            id: id.isEmpty ? mblogId : id,
            statusId: mblogId,
            authorId: authorId,
            authorName: authorName,
            authorAvatarUrl: avatarUrl,
            createdAt: stringValue(status["created_at"]),
            source: source,
            ipLocation: (ipLocation?.isEmpty == true) ? nil : ipLocation,
            locationName: locationName,
            locationUrl: locationUrl,
            text: text,
            isLongText: isLongText,
            requiresLongTextFetch: requiresFetch,
            emoticons: emoticons,
            repostsCount: reposts,
            commentsCount: comments,
            likesCount: likes,
            liked: liked,
            favorited: favorited,
            images: images,
            medias: medias,
            urlEntities: urlEntities,
            retweetedStatus: retweeted,
            isEdited: isEdited,
            editCount: editCount,
            isPinned: isPinned,
            visibility: visibility,
            verified: verified,
            verifiedType: verifiedType,
            verification: verification
        )
    }

    private static func parseImageType(_ info: [String: Any]) -> String? {
        guard let raw = stringValue(info["type"])?.lowercased(), !raw.isEmpty else { return nil }
        switch raw {
        case "live", "live_photo", "livephoto":
            return "livephoto"
        case "gif":
            return "gif"
        case "video", "videos":
            return "video"
        default:
            return raw
        }
    }

    private static func parseLivePhotoVideoUrl(_ info: [String: Any]) -> String? {
        let livePhotoObj = info["live_photo"] as? [String: Any]
        let livePhotoInfoObj = info["live_photo_info"] as? [String: Any]
        let candidates: [String?] = [
            stringValue(info["video"]),
            stringValue(info["video_hd"]),
            stringValue(info["videoSrc"]),
            stringValue(info["live_photo_video_url"]),
            stringValue(info["livephoto_video_url"]),
            stringValue(livePhotoObj?["video"]),
            stringValue(livePhotoObj?["video_hd"]),
            stringValue(livePhotoInfoObj?["video"]),
            stringValue(livePhotoInfoObj?["video_hd"]),
        ]
        for raw in candidates {
            if let normalized = normalizeUrl(raw), !normalized.isEmpty {
                return normalized
            }
        }
        return nil
    }

    private static func feedImage(fromPicInfo info: [String: Any], pid: String) -> FeedImage? {
        let bmiddle = info["bmiddle"] as? [String: Any]
        let orj360 = info["orj360"] as? [String: Any]
        let large = info["large"] as? [String: Any]
        let largest = info["largest"] as? [String: Any]
        let mw2000 = info["mw2000"] as? [String: Any]
        let woriginal = info["woriginal"] as? [String: Any]
        let original = info["original"] as? [String: Any]
        let thumb = info["thumbnail"] as? [String: Any]

        let thumbUrl = normalizeUrl(
            stringValue(bmiddle?["url"])
                ?? stringValue(orj360?["url"])
                ?? stringValue(thumb?["url"])
                ?? stringValue(large?["url"])
        ) ?? ""
        let largeUrl = normalizeUrl(
            stringValue(largest?["url"])
                ?? stringValue(mw2000?["url"])
                ?? stringValue(woriginal?["url"])
                ?? stringValue(original?["url"])
                ?? stringValue(large?["url"])
                ?? stringValue(bmiddle?["url"])
        ) ?? thumbUrl
        guard !largeUrl.isEmpty else { return nil }

        let liveVideo = parseLivePhotoVideoUrl(info)
        let imgType = parseImageType(info)
        let resolvedType: String?
        if imgType == "gif" {
            resolvedType = "gif"
        } else if imgType == "livephoto" || (liveVideo?.isEmpty == false) {
            resolvedType = "livephoto"
        } else {
            resolvedType = imgType
        }

        let sizeSource = largest ?? mw2000 ?? woriginal ?? original ?? large ?? bmiddle
        let width = intValue(sizeSource?["width"]) ?? intValue(large?["width"]) ?? intValue(bmiddle?["width"])
        let height = intValue(sizeSource?["height"]) ?? intValue(large?["height"]) ?? intValue(bmiddle?["height"])

        return FeedImage(
            id: pid,
            thumbnailUrl: thumbUrl.isEmpty ? largeUrl : thumbUrl,
            largeUrl: largeUrl,
            livePhotoVideoUrl: liveVideo,
            width: width,
            height: height,
            type: resolvedType
        )
    }

    private static func parseMixMediaImages(from status: [String: Any]) -> [FeedImage] {
        guard let mixInfo = status["mix_media_info"] as? [String: Any],
              let items = dictArray(mixInfo["items"]) else {
            return []
        }
        var result: [FeedImage] = []
        for item in items {
            guard stringValue(item["type"])?.lowercased() == "pic",
                  let data = item["data"] as? [String: Any] else {
                continue
            }
            let pid = stringValue(data["pic_id"])
                ?? stringValue(data["object_id"])
                ?? stringValue(data["id"])
                ?? UUID().uuidString
            if let img = feedImage(fromPicInfo: data, pid: pid) {
                result.append(img)
            }
        }
        return result
    }

    private static func mergeDuplicateFeedImages(_ images: [FeedImage]) -> [FeedImage] {
        var order: [String] = []
        var grouped: [String: FeedImage] = [:]
        for img in images {
            let key: String
            let trimmedId = img.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedId.isEmpty && !trimmedId.lowercased().hasPrefix("http") {
                key = "id:\(trimmedId.components(separatedBy: ".").first ?? trimmedId)"
            } else {
                let raw = (img.largeUrl.isEmpty ? img.thumbnailUrl : img.largeUrl)
                    .components(separatedBy: "?").first ?? ""
                key = "url:\(raw)"
            }
            if let existing = grouped[key] {
                let mergedLive = existing.livePhotoVideoUrl ?? img.livePhotoVideoUrl
                let mergedType: String?
                if existing.isGif || img.isGif {
                    mergedType = "gif"
                } else if mergedLive?.isEmpty == false || existing.type == "livephoto" || img.type == "livephoto" {
                    mergedType = (mergedLive?.isEmpty == false) ? "livephoto" : (existing.type ?? img.type)
                } else {
                    mergedType = existing.type ?? img.type
                }
                grouped[key] = FeedImage(
                    id: existing.id,
                    thumbnailUrl: existing.thumbnailUrl.isEmpty ? img.thumbnailUrl : existing.thumbnailUrl,
                    largeUrl: existing.largeUrl.isEmpty ? img.largeUrl : existing.largeUrl,
                    livePhotoVideoUrl: mergedLive,
                    width: existing.width ?? img.width,
                    height: existing.height ?? img.height,
                    type: mergedType
                )
            } else {
                order.append(key)
                grouped[key] = img
            }
        }
        return order.compactMap { grouped[$0] }
    }

    private static func hasDynamicCoverPageInfo(_ status: [String: Any]) -> Bool {
        !parseDynamicCovers(from: status).isEmpty
    }

    private static func mergeRetweetedUrlStruct(
        outer: [String: Any],
        retweeted: inout [String: Any],
        inheritAllFromOuter: Bool
    ) {
        guard let outerStruct = outer["url_struct"] as? [[String: Any]], !outerStruct.isEmpty else {
            return
        }
        let existingStruct = (retweeted["url_struct"] as? [[String: Any]]) ?? []
        var merged = existingStruct
        var existingShortUrls = Set(existingStruct.compactMap { stringValue($0["short_url"]) })

        let rtText = [
            stringValue(retweeted["text"]),
            stringValue(retweeted["text_raw"]),
            stringValue(retweeted["raw_text"]),
        ].compactMap { $0 }.joined(separator: "\n")
        let inheritAll = inheritAllFromOuter && existingStruct.isEmpty

        for entity in outerStruct {
            guard let shortUrl = stringValue(entity["short_url"]), !shortUrl.isEmpty else { continue }
            if existingShortUrls.contains(shortUrl) { continue }
            if inheritAll || rtText.contains(shortUrl) {
                merged.append(entity)
                existingShortUrls.insert(shortUrl)
            }
        }
        if !merged.isEmpty {
            retweeted["url_struct"] = merged
        }
    }

    private static func extractRemoteHttpUrl(_ raw: Any?) -> String? {
        let candidate: String?
        if let str = stringValue(raw) {
            candidate = str
        } else if let dict = raw as? [String: Any] {
            candidate = stringValue(dict["url"])
        } else {
            candidate = nil
        }
        guard let normalized = normalizeUrl(candidate),
              normalized.hasPrefix("https://") || normalized.hasPrefix("http://") else {
            return nil
        }
        return normalized
    }

    private static func isLikelySmallCardIcon(_ url: String) -> Bool {
        let lower = url.lowercased()
        let iconTokens = [
            "timeline_card_small",
            "card_default",
            "default_icon",
            "icon_default",
            "/icons/",
            "favicon",
            ".ico",
            "link_default",
            "web_default",
        ]
        return iconTokens.contains { lower.contains($0) }
    }

    private static func extractNonIconRemoteHttpUrl(_ raw: Any?) -> String? {
        guard let url = extractRemoteHttpUrl(raw), !isLikelySmallCardIcon(url) else {
            return nil
        }
        return url
    }

    private static func looksLikeDynamicStatus(_ status: [String: Any], page: [String: Any]) -> Bool {
        let pageId = (stringValue(page["page_id"]) ?? "").lowercased()
        if pageId.contains("dynamic")
            || pageId.hasPrefix("232912")
            || pageId.hasPrefix("232913")
            || pageId.hasPrefix("231522") {
            return true
        }
        let textSignals = [
            stringValue(page["page_title"]),
            stringValue(page["content1"]),
            stringValue(page["tips"]),
            stringValue(page["type_icon"]),
        ].compactMap { $0 }
        for signal in textSignals {
            if signal.contains("动态") || signal.contains("生日") || signal.contains("行程") {
                return true
            }
        }
        if let urlStruct = status["url_struct"] as? [[String: Any]] {
            for entity in urlStruct {
                let title = stringValue(entity["url_title"]) ?? ""
                let entityPageId = (stringValue(entity["page_id"]) ?? "").lowercased()
                if title.contains("动态") || title.contains("生日") || entityPageId.contains("dynamic") {
                    return true
                }
            }
        }
        return false
    }

    private static func parseDynamicCover(fromPage page: [String: Any], status: [String: Any], allowFallbackWithoutCardInfo: Bool) -> [FeedImage] {
        let objectType = stringValue(page["object_type"])?.lowercased() ?? ""
        if objectType == "live" || objectType == "audio" {
            return []
        }

        // 1. Multi-card dynamic gallery inside page_info.cards
        if let cards = page["cards"] as? [[String: Any]], !cards.isEmpty {
            var cardImages: [FeedImage] = []
            for (idx, subCard) in cards.enumerated() {
                let subCardInfo = subCard["card_info"] as? [String: Any]
                let url = extractNonIconRemoteHttpUrl(subCard["page_pic"])
                    ?? extractNonIconRemoteHttpUrl(subCard["pic"])
                    ?? extractNonIconRemoteHttpUrl(subCard["pic_url"])
                    ?? extractNonIconRemoteHttpUrl(subCardInfo?["pic_url"])
                    ?? extractNonIconRemoteHttpUrl((subCard["pic_info"] as? [String: Any])?["pic_big"])
                if let url {
                    let subPageId = stringValue(subCard["page_id"]) ?? "\(idx)"
                    cardImages.append(FeedImage(
                        id: "dynamic-card:\(subPageId):\(idx)",
                        thumbnailUrl: url,
                        largeUrl: url,
                        livePhotoVideoUrl: nil,
                        width: intValue((subCard["page_pic"] as? [String: Any])?["width"]),
                        height: intValue((subCard["page_pic"] as? [String: Any])?["height"]),
                        type: "dynamic-cover"
                    ))
                }
            }
            if !cardImages.isEmpty {
                return mergeDuplicateFeedImages(cardImages)
            }
        }

        let card = page["card_info"] as? [String: Any]
        let cardType = stringValue(card?["card_type"]) ?? ""
        let nestedPage = card?["page_info"] as? [String: Any]
        let picture = (nestedPage?["pic_info"] as? [String: Any])
            ?? (card?["pic_info"] as? [String: Any])
            ?? (page["pic_info"] as? [String: Any])
        let mediaBigPic = ((page["media_info"] as? [String: Any])?["big_pic_info"] as? [String: Any])?["pic_big"] as? [String: Any]
        let isDynamicCard = looksLikeDynamicStatus(status, page: page)

        let qualifies: Bool
        if card != nil {
            qualifies = (cardType == "107") || (picture != nil) || isDynamicCard
        } else if picture != nil {
            qualifies = true
        } else if allowFallbackWithoutCardInfo && isDynamicCard {
            qualifies = true
        } else {
            qualifies = false
        }
        guard qualifies else { return [] }

        let picBig = (picture?["pic_big"] as? [String: Any]) ?? mediaBigPic
        let picMiddle = picture?["pic_middle"] as? [String: Any]
        let picLarge = picture?["large"] as? [String: Any]
        let sizeDict = picBig ?? picLarge ?? picMiddle ?? (page["page_pic"] as? [String: Any])

        let resolvedUrl: String?
        if let directPagePic = extractNonIconRemoteHttpUrl(page["page_pic"]) {
            resolvedUrl = directPagePic
        } else {
            let background = extractNonIconRemoteHttpUrl(picBig?["url"])
                ?? extractNonIconRemoteHttpUrl(picLarge?["url"])
                ?? extractNonIconRemoteHttpUrl(picMiddle?["url"])
                ?? extractNonIconRemoteHttpUrl(card?["background_pic"])
                ?? extractNonIconRemoteHttpUrl(nestedPage?["page_pic"])
            let foreground = extractNonIconRemoteHttpUrl(card?["pic_url"])
                ?? extractNonIconRemoteHttpUrl(card?["page_pic"])
                ?? extractNonIconRemoteHttpUrl(card?["pic"])
                ?? extractNonIconRemoteHttpUrl(card?["cover_url"])
            if let bg = background, let fg = foreground, bg != fg {
                resolvedUrl = WeiboImageLoader.makeDynamicCoverRequest(background: bg, foreground: fg)
            } else if let fg = foreground, (cardType == "107" || isDynamicCard || background == nil) {
                resolvedUrl = fg
            } else if let bg = background {
                resolvedUrl = bg
            } else {
                resolvedUrl = extractNonIconRemoteHttpUrl(page["pic"])
                    ?? extractNonIconRemoteHttpUrl(page["pic_url"])
            }
        }

        guard let finalUrl = resolvedUrl, !finalUrl.isEmpty else { return [] }
        let pageId = stringValue(page["page_id"]) ?? stringValue(status["idstr"]) ?? stringValue(status["id"]) ?? UUID().uuidString
        return [FeedImage(
            id: "dynamic-cover:\(pageId)",
            thumbnailUrl: finalUrl,
            largeUrl: finalUrl,
            livePhotoVideoUrl: nil,
            width: intValue(sizeDict?["width"]),
            height: intValue(sizeDict?["height"]),
            type: "dynamic-cover"
        )]
    }

    /// Parses celebrity/activity dynamic cover cards from `page_info` (including two-layer compositing,
    /// `card_type == 107`, `page_info.cards`, dynamic `page_pic`, and `url_struct`-embedded `page_info`).
    private static func parseDynamicCovers(from status: [String: Any]) -> [FeedImage] {
        if let page = status["page_info"] as? [String: Any] {
            let fromMain = parseDynamicCover(fromPage: page, status: status, allowFallbackWithoutCardInfo: true)
            if !fromMain.isEmpty {
                return fromMain
            }
        }
        if let urlStruct = status["url_struct"] as? [[String: Any]] {
            for entity in urlStruct {
                if let embeddedPage = entity["page_info"] as? [String: Any] {
                    let fromEmbedded = parseDynamicCover(fromPage: embeddedPage, status: status, allowFallbackWithoutCardInfo: true)
                    if !fromEmbedded.isEmpty {
                        return fromEmbedded
                    }
                }
            }
        }
        return []
    }

    private static func parseImagesFromUrlStruct(from status: [String: Any], fallbackWhenNoDirectPics: Bool) -> [FeedImage] {
        guard let urlStruct = status["url_struct"] as? [[String: Any]], !urlStruct.isEmpty else {
            return []
        }
        let sourceText = [
            stringValue(status["text_raw"]),
            stringValue(status["raw_text"]),
            stringValue(status["text"]),
        ].compactMap { $0 }.joined(separator: "\n")
        var result: [FeedImage] = []
        for entity in urlStruct {
            guard let rawPicInfos = entity["pic_infos"] as? [String: Any], !rawPicInfos.isEmpty else {
                continue
            }
            let parsedIds = (entity["pic_ids"] as? [Any])?.compactMap(stringValue) ?? []
            let picIds = parsedIds.isEmpty ? Array(rawPicInfos.keys) : parsedIds
            guard !picIds.isEmpty else { continue }
            if !fallbackWhenNoDirectPics,
               let shortUrl = stringValue(entity["short_url"]), !shortUrl.isEmpty,
               !sourceText.isEmpty, !sourceText.contains(shortUrl) {
                continue
            }
            for pid in picIds {
                guard let info = rawPicInfos[pid] as? [String: Any],
                      let img = feedImage(fromPicInfo: info, pid: pid) else {
                    continue
                }
                result.append(img)
            }
        }
        return result
    }

    private static func extractImageShortUrls(from status: [String: Any]) -> Set<String> {
        guard let urlStruct = status["url_struct"] as? [[String: Any]], !urlStruct.isEmpty else {
            return []
        }
        var shortUrls: Set<String> = []
        for entity in urlStruct {
            guard let rawPicInfos = entity["pic_infos"] as? [String: Any], !rawPicInfos.isEmpty,
                  let rawPicIds = entity["pic_ids"] as? [Any], !rawPicIds.isEmpty,
                  let shortUrl = stringValue(entity["short_url"]), !shortUrl.isEmpty else {
                continue
            }
            shortUrls.insert(shortUrl)
        }
        return shortUrls
    }

    private static func parseImages(from status: [String: Any]) -> [FeedImage] {
        var fromStatus: [FeedImage] = []
        // Desktop AJAX pic_infos (tolerant dictionary/array decoding)
        if let rawPicInfos = status["pic_infos"] as? [String: Any] {
            let parsedIds = (status["pic_ids"] as? [Any])?.compactMap(stringValue) ?? []
            let picIds = parsedIds.isEmpty ? Array(rawPicInfos.keys) : parsedIds
            for pid in picIds {
                guard let info = rawPicInfos[pid] as? [String: Any],
                      let img = feedImage(fromPicInfo: info, pid: pid) else {
                    continue
                }
                fromStatus.append(img)
            }
        }

        // Mixed media images (often carry Live Photo video metadata alongside pic_infos)
        let fromMixMedia = parseMixMediaImages(from: status)
        // Images embedded in url_struct entities (e.g. "查看图片" or inline photo cards)
        let fromUrlStruct = parseImagesFromUrlStruct(
            from: status,
            fallbackWhenNoDirectPics: fromStatus.isEmpty && fromMixMedia.isEmpty
        )
        let combined = fromMixMedia.isEmpty
            ? (fromStatus + fromUrlStruct)
            : (fromMixMedia + fromStatus + fromUrlStruct)
        if !combined.isEmpty {
            return mergeDuplicateFeedImages(combined)
        }

        // m.weibo.cn pics array fallback (used in search results)
        if let pics = status["pics"] as? [[String: Any]] {
            return pics.compactMap { pic -> FeedImage? in
                let pid = stringValue(pic["pid"]) ?? UUID().uuidString
                let thumb = normalizeUrl(stringValue(pic["url"]))
                let largeDict = pic["large"] as? [String: Any]
                let large = normalizeUrl(stringValue(largeDict?["url"])) ?? thumb
                guard let finalLarge = large, !finalLarge.isEmpty else { return nil }
                let geo = (largeDict?["geo"] as? [String: Any]) ?? (pic["geo"] as? [String: Any])
                let liveVideo = parseLivePhotoVideoUrl(pic)
                let rawType = parseImageType(pic)
                let resolvedType: String?
                if rawType == "gif" {
                    resolvedType = "gif"
                } else if rawType == "livephoto" || (liveVideo?.isEmpty == false) {
                    resolvedType = "livephoto"
                } else {
                    resolvedType = rawType
                }
                return FeedImage(
                    id: pid,
                    thumbnailUrl: thumb ?? finalLarge,
                    largeUrl: finalLarge,
                    livePhotoVideoUrl: liveVideo,
                    width: intValue(geo?["width"]),
                    height: intValue(geo?["height"]),
                    type: resolvedType
                )
            }
        }
        return []
    }

    private static func shouldAttachMediaToRetweeted(outer: [String: Any], retweeted: [String: Any]) -> Bool {
        let rtId = stringValue(retweeted["idstr"]) ?? stringValue(retweeted["mid"]) ?? stringValue(retweeted["id"]) ?? ""
        guard !rtId.isEmpty else { return false }

        if let pageInfo = outer["page_info"] as? [String: Any] {
            let mediaInfo = pageInfo["media_info"] as? [String: Any]
            let mediaAuthorMid = stringValue(mediaInfo?["author_mid"]) ?? stringValue(pageInfo["author_mid"])
            if let mediaAuthorMid, !mediaAuthorMid.isEmpty, mediaAuthorMid == rtId {
                return true
            }
        }
        if let analysisExtra = stringValue(outer["analysis_extra"]),
           let range = analysisExtra.range(of: #"mblog_rt_mid:([^|]+)"#, options: .regularExpression) {
            let matched = String(analysisExtra[range]).replacingOccurrences(of: "mblog_rt_mid:", with: "")
            if matched == rtId {
                return true
            }
        }
        return false
    }

    private static func hasVideoOrLivePageInfo(_ status: [String: Any]) -> Bool {
        guard let pageInfo = status["page_info"] as? [String: Any] else { return false }
        let objectType = stringValue(pageInfo["object_type"])?.lowercased() ?? ""
        let pageType = stringValue(pageInfo["type"])?.lowercased() ?? ""
        return objectType == "video" || objectType == "live" || pageType == "11" || pageType == "video"
    }

    private static func hasMixMediaVideo(_ status: [String: Any]) -> Bool {
        guard let mixInfo = status["mix_media_info"] as? [String: Any],
              let items = dictArray(mixInfo["items"]) else {
            return false
        }
        return items.contains { stringValue($0["type"])?.lowercased() == "video" }
    }

    private static func isVideoUrlEntity(_ entity: FeedUrlEntity) -> Bool {
        let title = entity.displayTitle
        if title.contains("微博视频") || title.contains("的直播") {
            return true
        }
        let target = entity.targetUrl.lowercased()
        if target.contains("video.weibo.com") || target.contains("weibo.com/tv/") || target.contains("live.weibo.com") {
            return true
        }
        return false
    }

    private static func parseMediaCoverDimensions(
        pageInfo: [String: Any]?,
        mediaInfo: [String: Any]?
    ) -> (width: Int?, height: Int?) {
        // Match Android's parseMediaCoverDimensions: preserve the cover's own natural aspect ratio before playback,
        // then smoothly animate to the real video track dimensions (or cropped pillarbox ratio) once playback starts.
        if let bigPic = (mediaInfo?["big_pic_info"] as? [String: Any])?["pic_big"] as? [String: Any],
           let w = intValue(bigPic["width"]), let h = intValue(bigPic["height"]), w > 0, h > 0 {
            return (w, h)
        }
        if let pagePic = pageInfo?["page_pic"] as? [String: Any],
           let w = intValue(pagePic["width"]), let h = intValue(pagePic["height"]), w > 0, h > 0 {
            return (w, h)
        }
        let orientation = stringValue(mediaInfo?["video_orientation"])?.lowercased()
        if orientation == "vertical" || orientation == "portrait" {
            return (9, 16)
        }
        if orientation == "horizontal" || orientation == "landscape" {
            return (16, 9)
        }
        let playbackEntries = dictArray(mediaInfo?["playback_list"])
            ?? dictArray((mediaInfo?["playback_list"] as? [String: Any])?["play_info"])
        if let entries = playbackEntries {
            for entry in entries {
                let playInfo = (entry["play_info"] as? [String: Any]) ?? entry
                let mime = stringValue(playInfo["mime"])?.lowercased() ?? ""
                if mime.contains("audio") { continue }
                if let w = intValue(playInfo["width"]), let h = intValue(playInfo["height"]), w > 0, h > 0 {
                    return (w, h)
                }
            }
        }
        return (nil, nil)
    }

    private static func parseMedias(from status: [String: Any]) -> [FeedMedia] {
        let mixVideos = parseMixVideos(from: status)
        if !mixVideos.isEmpty {
            return mixVideos
        }
        if let single = parsePageInfoMedia(from: status) {
            return [single]
        }
        return []
    }

    private static func parseMixVideos(from status: [String: Any]) -> [FeedMedia] {
        guard let mixInfo = status["mix_media_info"] as? [String: Any],
              let items = dictArray(mixInfo["items"]) else {
            return []
        }
        var result: [FeedMedia] = []
        for item in items {
            guard stringValue(item["type"])?.lowercased() == "video",
                  let data = item["data"] as? [String: Any],
                  let mediaInfo = data["media_info"] as? [String: Any] else {
                continue
            }
            let candidates = collectProgressiveVideoCandidates(from: mediaInfo)
            guard let primary = candidates.first else { continue }
            let coverUrl = normalizeUrl(
                stringValue(data["page_pic"])
                    ?? stringValue((data["page_pic"] as? [String: Any])?["url"])
                    ?? stringValue(((mediaInfo["big_pic_info"] as? [String: Any])?["pic_big"] as? [String: Any])?["url"])
            )
            let dims = parseMediaCoverDimensions(pageInfo: data, mediaInfo: mediaInfo)
            result.append(FeedMedia(
                type: .video,
                title: stringValue(mediaInfo["video_title"]) ?? stringValue(data["content1"]) ?? "微博视频",
                coverUrl: coverUrl,
                streamUrl: primary,
                downloadUrl: primary.contains(".m3u8") ? nil : primary,
                durationSeconds: parseMediaDuration(data, mediaInfo),
                liveStatus: nil,
                replayUrl: nil,
                coverWidth: dims.width,
                coverHeight: dims.height,
                fallbackUrls: Array(candidates.dropFirst())
            ))
        }
        return result
    }

    private static func parsePageInfoMedia(from status: [String: Any]) -> FeedMedia? {
        guard let pageInfo = status["page_info"] as? [String: Any] else { return nil }
        let objectType = stringValue(pageInfo["object_type"])?.lowercased() ?? ""
        let pageType = stringValue(pageInfo["type"])?.lowercased() ?? ""

        guard objectType == "video" || objectType == "live" || pageType == "11" || pageType == "video" else {
            return nil
        }

        let mediaInfo = pageInfo["media_info"] as? [String: Any]
        let liveStatus = intValue(mediaInfo?["live_status"])
        let isLive = objectType == "live" || liveStatus != nil

        let coverUrl = normalizeUrl(
            stringValue(pageInfo["page_pic"])
                ?? stringValue((pageInfo["page_pic"] as? [String: Any])?["url"])
                ?? stringValue(((mediaInfo?["big_pic_info"] as? [String: Any])?["pic_big"] as? [String: Any])?["url"])
                ?? stringValue((mediaInfo?["subscribe"] as? [String: Any])?["cover"])
        )
        let title = stringValue(mediaInfo?["video_title"])
            ?? stringValue(pageInfo["content1"])
            ?? stringValue(pageInfo["page_title"])
            ?? (isLive ? "微博直播" : "微博视频")
        let duration = parseMediaDuration(pageInfo, mediaInfo)
        let dims = parseMediaCoverDimensions(pageInfo: pageInfo, mediaInfo: mediaInfo)

        if isLive {
            let liveStream = normalizeUrl(stringValue(mediaInfo?["live_ld"]) ?? stringValue(mediaInfo?["stream_url"]))
            let replayUrl = normalizeUrl(stringValue(mediaInfo?["replay_hd"]) ?? stringValue(mediaInfo?["replay_ld"]))
            let finalStream = liveStream ?? replayUrl ?? ""
            guard !finalStream.isEmpty else { return nil }
            return FeedMedia(
                type: .live,
                title: title,
                coverUrl: coverUrl,
                streamUrl: finalStream,
                downloadUrl: nil,
                durationSeconds: liveStatus == 3 ? duration : nil,
                liveStatus: liveStatus,
                replayUrl: replayUrl,
                coverWidth: dims.width,
                coverHeight: dims.height,
                fallbackUrls: [replayUrl, liveStream].compactMap { $0 }.filter { $0 != finalStream }
            )
        }

        let mediaCandidates = mediaInfo.map { collectProgressiveVideoCandidates(from: $0) } ?? []
        let pageUrlsCandidates: [String]
        if let urlsDict = pageInfo["urls"] as? [String: Any] {
            pageUrlsCandidates = ["mp4_1080p_mp4", "mp4_720p_mp4", "mp4_hd_mp4", "mp4_ld_mp4"]
                .compactMap { normalizeUrl(stringValue(urlsDict[$0])) }
        } else {
            pageUrlsCandidates = []
        }
        let replayUrl = normalizeUrl(stringValue(mediaInfo?["replay_hd"]) ?? stringValue(mediaInfo?["replay_ld"]))
        let allCandidates = (mediaCandidates + pageUrlsCandidates + [replayUrl].compactMap { $0 }).reduce(into: [String]()) { acc, url in
            if !url.isEmpty && !acc.contains(url) { acc.append(url) }
        }
        guard let finalStream = allCandidates.first else { return nil }

        return FeedMedia(
            type: .video,
            title: title,
            coverUrl: coverUrl,
            streamUrl: finalStream,
            downloadUrl: finalStream.contains(".m3u8") ? nil : finalStream,
            durationSeconds: duration,
            liveStatus: nil,
            replayUrl: replayUrl,
            coverWidth: dims.width,
            coverHeight: dims.height,
            fallbackUrls: Array(allCandidates.dropFirst())
        )
    }

    /// Collects AVPlayer-compatible progressive MP4 / HLS video URLs in descending compatibility order.
    /// Explicitly excludes DASH segmented streams (`protocol == "dash"`, `type == 2`, `.m4s`) and audio-only tracks
    /// that cause `AVPlayer` to stall indefinitely.
    private static func collectProgressiveVideoCandidates(from mediaInfo: [String: Any]) -> [String] {
        var result: [String] = []
        func appendIfValid(_ raw: String?) {
            guard let url = normalizeUrl(raw), !url.isEmpty else { return }
            let lower = url.lowercased()
            if lower.contains(".m4s") || lower.contains("protocol=dash") { return }
            if !result.contains(url) {
                result.append(url)
            }
        }

        // 1. Direct progressive MP4 fields (most reliable on iOS AVPlayer)
        let preferredKeys = [
            "mp4_1080p_mp4",
            "mp4_720p_mp4",
            "mp4_hd_url",
            "mp4_sd_url",
            "mp4_ld_url",
            "stream_url_hd",
            "stream_url",
        ]
        for key in preferredKeys {
            if let raw = stringValue(mediaInfo[key]) {
                let lower = raw.lowercased()
                if !lower.contains("hevc") && !lower.contains("h265") && !lower.contains("dash") {
                    appendIfValid(raw)
                }
            }
        }

        // 2. Non-DASH progressive entries from playback_list
        let playbackEntries: [[String: Any]]?
        if let arr = mediaInfo["playback_list"] as? [[String: Any]] {
            playbackEntries = arr
        } else if let dict = mediaInfo["playback_list"] as? [String: Any],
                  let arr = dict["play_info"] as? [[String: Any]] {
            playbackEntries = arr
        } else {
            playbackEntries = nil
        }

        if let list = playbackEntries {
            var scored: [(score: Int, quality: Int, url: String)] = []
            for entry in list {
                let meta = entry["meta"] as? [String: Any]
                let playInfo = (entry["play_info"] as? [String: Any]) ?? entry
                if boolValue(meta?["is_hidden"]) { continue }
                let entryType = intValue(meta?["type"]) ?? intValue(playInfo["type"]) ?? -1
                if entryType == 2 { continue }
                let proto = (stringValue(playInfo["protocol"]) ?? stringValue(entry["protocol"]) ?? "").lowercased()
                if proto == "dash" { continue }
                let mime = (stringValue(playInfo["mime"]) ?? "").lowercased()
                if mime.hasPrefix("audio/") { continue }
                guard let url = normalizeUrl(stringValue(playInfo["url"])) else { continue }
                let lowerUrl = url.lowercased()
                if lowerUrl.contains(".m4s") || lowerUrl.contains("dash") { continue }

                let quality = intValue(meta?["quality_index"])
                    ?? intValue(playInfo["quality_index"])
                    ?? intValue(entry["quality_index"])
                    ?? 0
                let isH265 = lowerUrl.contains("hevc") || lowerUrl.contains("h265") || mime.contains("hev") || mime.contains("hvc")
                let isMp4 = mime.contains("mp4") || lowerUrl.contains(".mp4")
                let isHls = lowerUrl.contains(".m3u8") || proto == "hls"
                var score = 0
                if isMp4 && !isH265 {
                    score = 300
                } else if isHls {
                    score = 200
                } else if isMp4 {
                    score = 150
                } else {
                    score = 50
                }
                scored.append((score: score, quality: quality, url: url))
            }
            scored.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.quality > rhs.quality
            }
            for item in scored {
                appendIfValid(item.url)
            }
        }

        // 3. Fallback to any remaining direct progressive fields including HEVC MP4
        for key in preferredKeys + ["h265_mp4_hd", "h265_mp4_ld", "hevc_mp4_720p", "hevc_mp4_hd"] {
            appendIfValid(stringValue(mediaInfo[key]))
        }

        return result
    }

    private static func parseMediaDuration(_ first: [String: Any]?, _ second: [String: Any]?) -> Int? {
        for source in [second, first] {
            guard let source else { continue }
            for key in ["duration", "video_duration", "duration_time"] {
                if let val = intValue(source[key]), val > 0 {
                    return val > 10_000 ? val / 1000 : val
                }
            }
        }
        return nil
    }

    private static func parseUrlEntities(
        from status: [String: Any],
        excludingShortUrls: Set<String> = []
    ) -> [FeedUrlEntity] {
        guard let urls = status["url_struct"] as? [[String: Any]] else { return [] }
        return urls.compactMap { entry in
            guard let shortUrl = stringValue(entry["short_url"]),
                  !excludingShortUrls.contains(shortUrl),
                  let target = normalizeUrl(
                      stringValue(entry["h5_target_url"])
                          ?? stringValue(entry["long_url"])
                          ?? stringValue(entry["ori_url"])
                          ?? shortUrl
                  ) else {
                return nil
            }
            let title = stringValue(entry["url_title"]) ?? "网页链接"
            return FeedUrlEntity(shortUrl: shortUrl, displayTitle: title, targetUrl: target)
        }
    }

    // MARK: - Comments, Reposts & Like Users

    static func parseComments(_ raw: String) -> CommentsPage {
        guard let root = jsonObject(from: raw) else {
            return CommentsPage(items: [], nextCursor: nil, totalCount: nil)
        }
        let dataList = (root["data"] as? [[String: Any]])
            ?? ((root["data"] as? [String: Any])?["data"] as? [[String: Any]])
            ?? []
        let items = dataList.compactMap { parseCommentItem($0) }
        let rawCursor = stringValue(root["max_id"])
            ?? stringValue((root["data"] as? [String: Any])?["max_id"])
        let nextCursor = (rawCursor == "0" || rawCursor?.isEmpty == true) ? nil : rawCursor
        let total = intValue(root["total_number"])
            ?? intValue((root["data"] as? [String: Any])?["total_number"])
        return CommentsPage(items: items, nextCursor: nextCursor, totalCount: total)
    }

    private static func parseCommentItem(_ dict: [String: Any]) -> CommentItem? {
        let id = stringValue(dict["idstr"]) ?? stringValue(dict["id"]) ?? ""
        guard !id.isEmpty else { return nil }
        let user = dict["user"] as? [String: Any]
        let authorId = stringValue(user?["idstr"]) ?? stringValue(user?["id"]) ?? ""
        let authorName = stringValue(user?["screen_name"]) ?? "用户"
        let avatar = normalizeUrl(stringValue(user?["avatar_large"]) ?? stringValue(user?["profile_image_url"]))
        let text = stringValue(dict["text_raw"]) ?? stripHtml(stringValue(dict["text"]) ?? "")
        let likes = formatCount(int64Value(dict["like_counts"]) ?? int64Value(dict["likes_count"]) ?? 0)
        let ip = stringValue(dict["source"])?.replacingOccurrences(of: "来自", with: "")

        let nestedRaw = dict["comments"] as? [[String: Any]] ?? []
        let nested = nestedRaw.compactMap { parseCommentItem($0) }

        let replyComment = dict["reply_comment"] as? [String: Any]
        let replyUser = replyComment?["user"] as? [String: Any]
        let replyAuthor = stringValue(replyUser?["screen_name"])
        let replyAuthorId = stringValue(replyUser?["idstr"]) ?? stringValue(replyUser?["id"])
        let moreInfo = (dict["more_info"] as? [String: Any]).flatMap { stringValue($0["text"]) }

        var images: [FeedImage] = []
        if let picInfo = dict["pic"] as? [String: Any],
           let url = normalizeUrl(stringValue((picInfo["large"] as? [String: Any])?["url"]) ?? stringValue(picInfo["url"])) {
            images.append(FeedImage(
                id: stringValue(picInfo["pid"]) ?? id,
                thumbnailUrl: url,
                largeUrl: url,
                livePhotoVideoUrl: nil,
                width: nil,
                height: nil,
                type: nil
            ))
        }

        return CommentItem(
            id: id,
            authorId: authorId,
            authorName: authorName,
            authorAvatarUrl: avatar,
            verification: parseUserVerification(user),
            text: text,
            createdAt: stringValue(dict["created_at"]),
            likesCount: likes,
            ipLocation: ip,
            images: images,
            comments: nested,
            replyToAuthor: replyAuthor,
            replyToAuthorId: replyAuthorId,
            moreInfoText: moreInfo
        )
    }

    static func parseReposts(_ raw: String, page: Int) -> RepostsPage {
        guard let root = jsonObject(from: raw),
              let list = (root["data"] as? [[String: Any]]) ?? ((root["data"] as? [String: Any])?["list"] as? [[String: Any]]) else {
            return RepostsPage(items: [], nextPage: nil, totalCount: nil)
        }
        let items = list.compactMap { dict -> CommentItem? in
            let id = stringValue(dict["idstr"]) ?? stringValue(dict["id"]) ?? ""
            guard !id.isEmpty else { return nil }
            let user = dict["user"] as? [String: Any]
            return CommentItem(
                id: id,
                authorId: stringValue(user?["idstr"]) ?? stringValue(user?["id"]) ?? "",
                authorName: stringValue(user?["screen_name"]) ?? "用户",
                authorAvatarUrl: normalizeUrl(stringValue(user?["avatar_large"]) ?? stringValue(user?["profile_image_url"])),
                verification: parseUserVerification(user),
                text: stringValue(dict["text_raw"]) ?? stripHtml(stringValue(dict["text"]) ?? ""),
                createdAt: stringValue(dict["created_at"]),
                likesCount: formatCount(int64Value(dict["attitudes_count"]) ?? 0),
                ipLocation: stringValue(dict["region_name"])?.replacingOccurrences(of: "发布于 ", with: "")
            )
        }
        let total = intValue(root["total_number"]) ?? intValue((root["data"] as? [String: Any])?["total_number"])
        return RepostsPage(items: items, nextPage: items.isEmpty ? nil : page + 1, totalCount: total)
    }

    static func parseLikeUsers(_ raw: String, page: Int) -> LikeUsersPage {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any],
              let list = data["data"] as? [[String: Any]] else {
            return LikeUsersPage(users: [], nextPage: nil, totalCount: nil)
        }
        let users = list.compactMap { entry -> SearchUserItem? in
            let user = (entry["user"] as? [String: Any]) ?? entry
            let uid = stringValue(user["idstr"]) ?? stringValue(user["id"]) ?? ""
            guard !uid.isEmpty else { return nil }
            return SearchUserItem(
                id: uid,
                screenName: stringValue(user["screen_name"]) ?? "用户",
                avatarUrl: normalizeUrl(stringValue(user["avatar_large"]) ?? stringValue(user["profile_image_url"])),
                description: stringValue(user["description"]) ?? "",
                followersCount: formatCount(int64Value(user["followers_count"]) ?? 0),
                verified: boolValue(user["verified"]),
                verification: parseUserVerification(user)
            )
        }
        let total = intValue(data["total_number"])
        let maxPage = intValue(data["max"]) ?? 0
        let next = (!users.isEmpty && (maxPage == 0 || page < maxPage)) ? page + 1 : nil
        return LikeUsersPage(users: users, nextPage: next, totalCount: total)
    }

    // MARK: - Profile & Relations

    static func parseUserProfile(_ raw: String) -> UserProfile? {
        guard let root = jsonObject(from: raw) else { return nil }
        let data = (root["data"] as? [String: Any]) ?? root
        let user = (data["user"] as? [String: Any]) ?? data
        let uid = stringValue(user["idstr"]) ?? stringValue(user["id"]) ?? ""
        guard !uid.isEmpty else { return nil }

        let cover = normalizeUrl(stringValue(user["cover_image_phone"]))
        return UserProfile(
            id: uid,
            screenName: stringValue(user["screen_name"]) ?? "用户",
            avatarUrl: normalizeUrl(
                stringValue(user["avatar_hd"])
                    ?? stringValue(user["avatar_large"])
                    ?? stringValue(user["profile_image_url"])
            ),
            description: stringValue(user["description"]),
            location: stringValue(user["location"]),
            ipLocation: stringValue(user["ip_location"])?.replacingOccurrences(of: "IP属地：", with: ""),
            verifiedReason: stringValue(user["verified_reason"]),
            verification: parseUserVerification(user),
            followingCount: formatCount(int64Value(user["friends_count"]) ?? 0),
            followersCount: formatCount(int64Value(user["followers_count"]) ?? 0),
            statusesCount: formatCount(int64Value(user["statuses_count"]) ?? 0),
            coverUrl: cover,
            following: boolValue(user["following"]),
            followMe: boolValue(user["follow_me"]),
            specialFollowing: boolValue(user["special_follow"]),
            gender: stringValue(user["gender"])
        )
    }

    static func parseProfileDetailIp(_ raw: String) -> String? {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any],
              let ip = stringValue(data["ip_location"]) else { return nil }
        let cleaned = ip.replacingOccurrences(of: "IP属地：", with: "").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func parseImageWall(_ raw: String) -> [FeedImage] {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let pid = stringValue(entry["pid"]) else { return nil }
            let url = "https://wx1.sinaimg.cn/mw690/\(pid).jpg"
            let large = "https://wx1.sinaimg.cn/large/\(pid).jpg"
            let liveVideo = parseLivePhotoVideoUrl(entry)
            let rawType = parseImageType(entry)
            let resolvedType = (rawType == "gif") ? "gif" : ((liveVideo?.isEmpty == false || rawType == "livephoto") ? "livephoto" : rawType)
            return FeedImage(
                id: pid,
                thumbnailUrl: url,
                largeUrl: large,
                livePhotoVideoUrl: liveVideo,
                width: nil,
                height: nil,
                type: resolvedType
            )
        }
    }

    static func parseFriendsPage(_ raw: String) -> RelationPage {
        guard let root = jsonObject(from: raw),
              let users = root["users"] as? [[String: Any]] else {
            return RelationPage(users: [], nextCursor: nil)
        }
        let items = users.compactMap { user -> SearchUserItem? in
            let uid = stringValue(user["idstr"]) ?? stringValue(user["id"]) ?? ""
            guard !uid.isEmpty else { return nil }
            return SearchUserItem(
                id: uid,
                screenName: stringValue(user["screen_name"]) ?? "用户",
                avatarUrl: normalizeUrl(stringValue(user["avatar_large"]) ?? stringValue(user["profile_image_url"])),
                description: stringValue(user["description"]) ?? "",
                followersCount: formatCount(int64Value(user["followers_count"]) ?? 0),
                verified: boolValue(user["verified"]),
                verification: parseUserVerification(user)
            )
        }
        let next = intValue(root["next_cursor"])
        return RelationPage(users: items, nextCursor: (next ?? 0) > 0 ? next : nil)
    }

    // MARK: - Search

    static func parseHotSearch(_ raw: String) -> [HotSearchItem] {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any],
              let realtime = data["realtime"] as? [[String: Any]] else {
            return []
        }
        return realtime.compactMap { entry in
            if boolValue(entry["is_ad"]) || intValue(entry["is_ad"]) == 1 { return nil }
            guard let word = stringValue(entry["word"]) ?? stringValue(entry["note"]) else { return nil }
            let label = stringValue(entry["icon_desc"]) ?? stringValue(entry["label_name"]) ?? ""
            let heat = int64Value(entry["num"]) ?? 0
            return HotSearchItem(word: word, label: label, heat: heat)
        }
    }

    static func parseSearchSuggest(_ raw: String) -> SearchSuggestResult {
        guard let root = jsonObject(from: raw),
              let data = root["data"] as? [String: Any] else {
            return SearchSuggestResult(hotQueries: [], users: [])
        }
        let querys = (data["querys"] as? [[String: Any]] ?? [])
            .compactMap { stringValue($0["key"]) }
        let users = (data["user"] as? [[String: Any]] ?? []).compactMap { u -> SearchUserItem? in
            let uid = stringValue(u["uid"]) ?? stringValue(u["id"]) ?? ""
            guard !uid.isEmpty else { return nil }
            return SearchUserItem(
                id: uid,
                screenName: stringValue(u["nick"]) ?? stringValue(u["screen_name"]) ?? "用户",
                avatarUrl: normalizeUrl(stringValue(u["avatar"])),
                description: stringValue(u["desc"]) ?? "",
                followersCount: stringValue(u["followers_count"]) ?? "",
                verified: boolValue(u["verified"]),
                verification: parseUserVerification(u)
            )
        }
        return SearchSuggestResult(hotQueries: querys, users: users)
    }
}
