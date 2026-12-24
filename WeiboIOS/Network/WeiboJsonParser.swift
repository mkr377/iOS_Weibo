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

    static func parseTimelineGroups(_ raw: String) -> (groups: [TimelineGroup], specialFollowGid: String?) {
        guard let root = jsonObject(from: raw) else { return ([], nil) }
        var specialGid: String?
        findSpecialFollowGid(in: root, result: &specialGid)

        var collected: [TimelineGroup] = []
        var seenIds: Set<String> = []

        let topGroups = (root["groups"] as? [[String: Any]])
            ?? ((root["data"] as? [String: Any])?["groups"] as? [[String: Any]])

        if let topGroups, hasCategorizedSections(topGroups) {
            for section in topGroups {
                let title = (stringValue(section["title"]) ?? "").trimmingCharacters(in: .whitespaces)
                guard customGroupSectionTitles.contains(title) else { continue }
                let list = (section["group"] as? [[String: Any]]) ?? (section["lists"] as? [[String: Any]]) ?? []
                collectCustomGroups(from: list, into: &collected, seenIds: &seenIds)
            }
            return (collected, specialGid)
        }

        let data = root["data"] as? [String: Any]
        let candidates: [[String: Any]] =
            (data?["custom"] as? [[String: Any]])
            ?? (data?["lists"] as? [[String: Any]])
            ?? (data?["groups"] as? [[String: Any]])
            ?? (root["custom"] as? [[String: Any]])
            ?? (root["lists"] as? [[String: Any]])
            ?? topGroups
            ?? []
        collectCustomGroups(from: candidates, into: &collected, seenIds: &seenIds)
        return (collected, specialGid)
    }

    private static func findSpecialFollowGid(in node: Any, result: inout String?) {
        if result != nil { return }
        if let dict = node as? [String: Any] {
            let titles = [stringValue(dict["title"]), stringValue(dict["name"]), stringValue(dict["name_cn"])]
                .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            if titles.contains("特别关注") {
                if let gid = stringValue(dict["gid"]) ?? stringValue(dict["group_id"]) ?? stringValue(dict["id"]),
                   gid != "0" {
                    result = gid
                    return
                }
            }
            for (_, v) in dict {
                findSpecialFollowGid(in: v, result: &result)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                findSpecialFollowGid(in: item, result: &result)
            }
        }
    }

    private static func hasCategorizedSections(_ sections: [[String: Any]]) -> Bool {
        sections.contains { obj in
            let title = (stringValue(obj["title"]) ?? "").trimmingCharacters(in: .whitespaces)
            return obj["group"] is [[String: Any]]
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
            if let nested = (item["group"] as? [[String: Any]]) ?? (item["lists"] as? [[String: Any]]) {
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

    static func parseTimeline(_ raw: String) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let statuses = (root["statuses"] as? [[String: Any]])
            ?? ((root["data"] as? [String: Any])?["statuses"] as? [[String: Any]])
            ?? ((root["data"] as? [String: Any])?["list"] as? [[String: Any]])
            ?? []
        let items = statuses.compactMap { parseFeedItem($0) }
        let data = root["data"] as? [String: Any]
        let rawCursor = stringValue(root["max_id_str"])
            ?? stringValue(root["max_id"])
            ?? stringValue(data?["max_id_str"])
            ?? stringValue(data?["max_id"])
            ?? items.last?.id
        let nextCursor = (rawCursor == "0" || rawCursor?.isEmpty == true) ? nil : rawCursor
        return TimelinePage(items: items, nextCursor: nextCursor)
    }

    static func parsePersonalFeed(_ raw: String, page: Int) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let data = root["data"] as? [String: Any]
        let list = (data?["list"] as? [[String: Any]])
            ?? (data?["statuses"] as? [[String: Any]])
            ?? (root["statuses"] as? [[String: Any]])
            ?? []
        let items = list.compactMap { entry -> FeedItem? in
            if let nested = entry["status"] as? [String: Any] {
                return parseFeedItem(nested)
            }
            return parseFeedItem(entry)
        }
        let nextCursor = items.isEmpty ? nil : String(page + 1)
        return TimelinePage(items: items, nextCursor: nextCursor)
    }

    static func parseUserTimeline(_ raw: String, page: Int) -> TimelinePage {
        guard let root = jsonObject(from: raw) else {
            return TimelinePage(items: [], nextCursor: nil)
        }
        let data = root["data"] as? [String: Any]
        let list = (data?["list"] as? [[String: Any]]) ?? []
        let items = list.compactMap { parseFeedItem($0) }
        let nextCursor = items.isEmpty ? nil : String(page + 1)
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

    static func parseFeedItem(_ status: [String: Any]) -> FeedItem? {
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

        let rawText = stringValue(status["text_raw"]) ?? stringValue(status["text"]) ?? ""
        let htmlText = stringValue(status["text"]) ?? rawText
        var text = status["text_raw"] != nil ? rawText : stripHtml(htmlText)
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

        let images = parseImages(from: status)
        let medias = parseMedias(from: status)
        let urlEntities = parseUrlEntities(from: status)

        let retweeted: FeedItem?
        if let rt = status["retweeted_status"] as? [String: Any] {
            retweeted = parseFeedItem(rt)
        } else {
            retweeted = nil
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

    private static func parseImages(from status: [String: Any]) -> [FeedImage] {
        // Desktop AJAX pic_infos
        if let picInfos = status["pic_infos"] as? [String: [String: Any]] {
            let picIds = (status["pic_ids"] as? [String]) ?? Array(picInfos.keys)
            var result: [FeedImage] = []
            for pid in picIds {
                guard let info = picInfos[pid] else { continue }
                let bmiddle = info["bmiddle"] as? [String: Any]
                let large = info["large"] as? [String: Any]
                let largest = info["largest"] as? [String: Any]
                let original = info["original"] as? [String: Any]
                let thumb = info["thumbnail"] as? [String: Any]

                let thumbUrl = normalizeUrl(
                    stringValue(bmiddle?["url"])
                        ?? stringValue(large?["url"])
                        ?? stringValue(thumb?["url"])
                ) ?? ""
                let largeUrl = normalizeUrl(
                    stringValue(largest?["url"])
                        ?? stringValue(original?["url"])
                        ?? stringValue(large?["url"])
                        ?? stringValue(bmiddle?["url"])
                ) ?? thumbUrl
                guard !largeUrl.isEmpty else { continue }

                let liveVideo = normalizeUrl(stringValue(info["video"]))
                let picType = stringValue(info["type"])?.lowercased()
                let width = intValue(large?["width"]) ?? intValue(bmiddle?["width"])
                let height = intValue(large?["height"]) ?? intValue(bmiddle?["height"])

                result.append(FeedImage(
                    id: pid,
                    thumbnailUrl: thumbUrl,
                    largeUrl: largeUrl,
                    livePhotoVideoUrl: liveVideo,
                    width: width,
                    height: height,
                    type: picType
                ))
            }
            if !result.isEmpty { return result }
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
                return FeedImage(
                    id: pid,
                    thumbnailUrl: thumb ?? finalLarge,
                    largeUrl: finalLarge,
                    livePhotoVideoUrl: normalizeUrl(stringValue(pic["videoSrc"])),
                    width: intValue(geo?["width"]),
                    height: intValue(geo?["height"]),
                    type: stringValue(pic["type"])?.lowercased()
                )
            }
        }
        return []
    }

    private static func parseMedias(from status: [String: Any]) -> [FeedMedia] {
        guard let pageInfo = status["page_info"] as? [String: Any] else { return [] }
        let objectType = stringValue(pageInfo["object_type"])?.lowercased() ?? ""
        let pageType = stringValue(pageInfo["type"])?.lowercased() ?? ""

        guard objectType == "video" || objectType == "live" || pageType == "11" || pageType == "video" else {
            return []
        }

        let mediaInfo = pageInfo["media_info"] as? [String: Any]
        let playbackList = mediaInfo?["playback_list"] as? [[String: Any]]

        var streamUrl: String?
        if let list = playbackList {
            let mp4Items = list.compactMap { entry -> (Int, String)? in
                guard let playInfo = entry["play_info"] as? [String: Any],
                      let url = normalizeUrl(stringValue(playInfo["url"])) else { return nil }
                let mime = stringValue(playInfo["mime"])?.lowercased() ?? ""
                let quality = intValue(playInfo["quality_index"]) ?? 0
                let bonus = mime.contains("mp4") ? 1000 : 0
                return (bonus + quality, url)
            }
            streamUrl = mp4Items.max { $0.0 < $1.0 }?.1
        }

        if streamUrl == nil {
            streamUrl = normalizeUrl(
                stringValue(mediaInfo?["mp4_720p_mp4"])
                    ?? stringValue(mediaInfo?["mp4_hd_url"])
                    ?? stringValue(mediaInfo?["mp4_sd_url"])
                    ?? stringValue(mediaInfo?["stream_url_hd"])
                    ?? stringValue(mediaInfo?["stream_url"])
                    ?? stringValue(mediaInfo?["h5_url"])
            )
        }

        let replayUrl = normalizeUrl(stringValue(mediaInfo?["replay_hd"]) ?? stringValue(mediaInfo?["replay_ld"]))
        let finalStream = streamUrl ?? replayUrl ?? ""
        guard !finalStream.isEmpty else { return [] }

        let coverUrl = normalizeUrl(
            stringValue(pageInfo["page_pic"])
                ?? stringValue((pageInfo["page_pic"] as? [String: Any])?["url"])
        )
        let title = stringValue(pageInfo["content1"]) ?? stringValue(pageInfo["page_title"]) ?? "微博视频"
        let duration = intValue(mediaInfo?["duration"])
        let liveStatus = intValue(mediaInfo?["live_status"])
        let isLive = objectType == "live" || liveStatus != nil

        let bigPic = mediaInfo?["big_pic_info"] as? [String: Any]
        let picBig = bigPic?["pic_big"] as? [String: Any]

        return [FeedMedia(
            type: isLive ? .live : .video,
            title: title,
            coverUrl: coverUrl,
            streamUrl: finalStream,
            downloadUrl: finalStream.contains(".m3u8") ? nil : finalStream,
            durationSeconds: duration,
            liveStatus: liveStatus,
            replayUrl: replayUrl,
            coverWidth: intValue(picBig?["width"]),
            coverHeight: intValue(picBig?["height"])
        )]
    }

    private static func parseUrlEntities(from status: [String: Any]) -> [FeedUrlEntity] {
        guard let urls = status["url_struct"] as? [[String: Any]] else { return [] }
        return urls.compactMap { entry in
            guard let shortUrl = stringValue(entry["short_url"]),
                  let target = normalizeUrl(stringValue(entry["long_url"]) ?? stringValue(entry["ori_url"]) ?? shortUrl) else {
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
            let liveVideo = normalizeUrl(stringValue(entry["video"]))
            return FeedImage(
                id: pid,
                thumbnailUrl: url,
                largeUrl: large,
                livePhotoVideoUrl: liveVideo,
                width: nil,
                height: nil,
                type: stringValue(entry["type"])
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
