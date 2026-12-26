import Foundation

// MARK: - Verification Badge (Official Weibo 6 Variants)

enum UserVerification: String, Codable, Hashable, Sendable {
    case gold
    case yellow
    case orange
    case blue
    case red
    case grey

    var assetName: String {
        switch self {
        case .gold: return "ic_verified_gold"
        case .yellow: return "ic_verified_yellow"
        case .orange: return "ic_verified_orange"
        case .blue: return "ic_verified_blue"
        case .red: return "ic_verified_red"
        case .grey: return "ic_verified_grey"
        }
    }
}

// MARK: - Timeline & Feed Models

struct TimelinePage: Codable, Hashable, Sendable {
    let items: [FeedItem]
    let nextCursor: String?
}

struct TimelineGroup: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
}

final class FeedItemBox: @unchecked Sendable, Hashable, Codable {
    let value: FeedItem
    init(_ value: FeedItem) { self.value = value }
    static func == (lhs: FeedItemBox, rhs: FeedItemBox) -> Bool { lhs.value == rhs.value }
    func hash(into hasher: inout Hasher) { hasher.combine(value) }
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        self.value = try single.decode(FeedItem.self)
    }
    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(value)
    }
}

struct FeedItem: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let statusId: String
    let authorId: String
    let authorName: String
    let authorAvatarUrl: String?
    let createdAt: String?
    let source: String?
    let ipLocation: String?
    let locationName: String?
    let locationUrl: String?
    let text: String
    let isLongText: Bool
    let requiresLongTextFetch: Bool
    let emoticons: [String: String]
    var repostsCount: String
    var commentsCount: String
    var likesCount: String
    var liked: Bool
    var favorited: Bool
    let images: [FeedImage]
    let medias: [FeedMedia]
    let urlEntities: [FeedUrlEntity]
    private let retweetedBox: FeedItemBox?
    let isEdited: Bool
    let editCount: Int
    let isPinned: Bool
    let visibility: WeiboPostVisibility?
    let verified: Bool
    let verifiedType: Int
    let verification: UserVerification?

    var retweetedStatus: FeedItem? { retweetedBox?.value }
    var isRepost: Bool { retweetedBox != nil }
    var media: FeedMedia? { medias.first }

    init(
        id: String,
        statusId: String,
        authorId: String,
        authorName: String,
        authorAvatarUrl: String? = nil,
        createdAt: String? = nil,
        source: String? = nil,
        ipLocation: String? = nil,
        locationName: String? = nil,
        locationUrl: String? = nil,
        text: String,
        isLongText: Bool = false,
        requiresLongTextFetch: Bool = false,
        emoticons: [String: String] = [:],
        repostsCount: String = "0",
        commentsCount: String = "0",
        likesCount: String = "0",
        liked: Bool = false,
        favorited: Bool = false,
        images: [FeedImage] = [],
        medias: [FeedMedia] = [],
        urlEntities: [FeedUrlEntity] = [],
        retweetedStatus: FeedItem? = nil,
        isEdited: Bool = false,
        editCount: Int = 0,
        isPinned: Bool = false,
        visibility: WeiboPostVisibility? = nil,
        verified: Bool = false,
        verifiedType: Int = -1,
        verification: UserVerification? = nil
    ) {
        self.id = id
        self.statusId = statusId
        self.authorId = authorId
        self.authorName = authorName
        self.authorAvatarUrl = authorAvatarUrl
        self.createdAt = createdAt
        self.source = source
        self.ipLocation = ipLocation
        self.locationName = locationName
        self.locationUrl = locationUrl
        self.text = text
        self.isLongText = isLongText
        self.requiresLongTextFetch = requiresLongTextFetch
        self.emoticons = emoticons
        self.repostsCount = repostsCount
        self.commentsCount = commentsCount
        self.likesCount = likesCount
        self.liked = liked
        self.favorited = favorited
        self.images = images
        self.medias = medias
        self.urlEntities = urlEntities
        self.retweetedBox = retweetedStatus.map(FeedItemBox.init)
        self.isEdited = isEdited
        self.editCount = editCount
        self.isPinned = isPinned
        self.visibility = visibility
        self.verified = verified
        self.verifiedType = verifiedType
        self.verification = verification
    }

    var webURL: URL? {
        let key = statusId.isEmpty ? id : statusId
        guard !authorId.isEmpty, !key.isEmpty else { return nil }
        return URL(string: "https://weibo.com/\(authorId)/\(key)")
    }

    var metadataLine: String {
        var parts: [String] = []
        let timeText = TimeUtils.formatWeiboTime(createdAt)
        if !timeText.isEmpty { parts.append(timeText) }
        if let source, !source.isEmpty { parts.append("来自 \(source)") }
        if let ipLocation, !ipLocation.isEmpty { parts.append("发布于 \(ipLocation)") }
        return parts.joined(separator: " ")
    }

    func updatingText(_ newText: String, isLongText: Bool = false, requiresFetch: Bool = false) -> FeedItem {
        FeedItem(
            id: id,
            statusId: statusId,
            authorId: authorId,
            authorName: authorName,
            authorAvatarUrl: authorAvatarUrl,
            createdAt: createdAt,
            source: source,
            ipLocation: ipLocation,
            locationName: locationName,
            locationUrl: locationUrl,
            text: newText,
            isLongText: isLongText,
            requiresLongTextFetch: requiresFetch,
            emoticons: emoticons,
            repostsCount: repostsCount,
            commentsCount: commentsCount,
            likesCount: likesCount,
            liked: liked,
            favorited: favorited,
            images: images,
            medias: medias,
            urlEntities: urlEntities,
            retweetedStatus: retweetedStatus,
            isEdited: isEdited,
            editCount: editCount,
            isPinned: isPinned,
            visibility: visibility,
            verified: verified,
            verifiedType: verifiedType,
            verification: verification
        )
    }

    func updatingMedias(_ newMedias: [FeedMedia], retweeted: FeedItem?) -> FeedItem {
        FeedItem(
            id: id,
            statusId: statusId,
            authorId: authorId,
            authorName: authorName,
            authorAvatarUrl: authorAvatarUrl,
            createdAt: createdAt,
            source: source,
            ipLocation: ipLocation,
            locationName: locationName,
            locationUrl: locationUrl,
            text: text,
            isLongText: isLongText,
            requiresLongTextFetch: requiresLongTextFetch,
            emoticons: emoticons,
            repostsCount: repostsCount,
            commentsCount: commentsCount,
            likesCount: likesCount,
            liked: liked,
            favorited: favorited,
            images: images,
            medias: newMedias,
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

    /// Ensures reposts never duplicate the original post's video on the outer status
    /// (including legacy disk-cached items decoded from earlier builds).
    func normalizedForDisplay() -> FeedItem {
        guard let rt = retweetedStatus else { return self }
        let normalizedRt: FeedItem
        if rt.medias.isEmpty && !medias.isEmpty {
            normalizedRt = rt.updatingMedias(medias, retweeted: rt.retweetedStatus)
        } else {
            normalizedRt = rt
        }
        if medias.isEmpty && normalizedRt == rt {
            return self
        }
        return updatingMedias([], retweeted: normalizedRt)
    }
}

struct FeedImage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let thumbnailUrl: String
    let largeUrl: String
    let livePhotoVideoUrl: String?
    let width: Int?
    let height: Int?
    let type: String?

    var isLivePhoto: Bool {
        guard let v = livePhotoVideoUrl, !v.isEmpty else { return false }
        return !isGif
    }
    var isGif: Bool { type?.lowercased() == "gif" }

    var livePhotoPlaybackCandidateUrls: [String] {
        guard let raw = livePhotoVideoUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        var urls: [String] = []
        if raw.lowercased().hasPrefix("http://") {
            urls.append("https://" + raw.dropFirst(7))
            urls.append(raw)
        } else if raw.lowercased().hasPrefix("https://") {
            urls.append(raw)
            urls.append("http://" + raw.dropFirst(8))
        } else {
            urls.append(raw)
        }
        return urls
    }

    var preferredAspectRatio: CGFloat {
        guard let w = width, let h = height, w > 0, h > 0 else { return 1.0 }
        return min(max(CGFloat(w) / CGFloat(h), 0.55), 2.0)
    }

    func displayUrl(for quality: FeedThumbnailQuality, isSingleImage: Bool = false) -> String {
        let primary = largeUrl.isEmpty ? thumbnailUrl : largeUrl
        if type == "dynamic-cover" || primary.hasPrefix("weibo-cover://") {
            return primary
        }
        switch quality {
        case .high:
            return primary
        case .standard:
            let targetVariant = isSingleImage ? "mw1024" : "mw690"
            return Self.withSinaimgVariant(primary, variant: targetVariant)
        case .saver:
            let base = thumbnailUrl.isEmpty ? largeUrl : thumbnailUrl
            return Self.upgradeUltraLowRes(base)
        }
    }

    func fallbackDisplayUrl(for quality: FeedThumbnailQuality) -> String {
        let primary = largeUrl.isEmpty ? thumbnailUrl : largeUrl
        if type == "dynamic-cover" || primary.hasPrefix("weibo-cover://") {
            return primary
        }
        switch quality {
        case .high:
            return thumbnailUrl.isEmpty ? largeUrl : thumbnailUrl
        case .standard:
            return largeUrl.isEmpty ? thumbnailUrl : largeUrl
        case .saver:
            return largeUrl.isEmpty ? thumbnailUrl : largeUrl
        }
    }

    private static func supportsSinaimgVariantRewrite(_ url: String) -> Bool {
        guard !url.hasPrefix("weibo-cover://"),
              let host = URL(string: url)?.host?.lowercased() else {
            return false
        }
        // Only standard photo CDN hosts (wx/ww/ws/tva/tvax) serve /mw690 and /mw1024 variants.
        // Static poster hosts like d.sinaimg.cn / n.sinaimg.cn / h5.sinaimg.cn return 404 if rewritten.
        return host.range(of: #"^(?:wx|ww|ws|tvax|tva)\d*\.sinaimg\.cn$"#, options: .regularExpression) != nil
    }

    static func withSinaimgVariant(_ url: String, variant: String) -> String {
        guard supportsSinaimgVariantRewrite(url) else { return url }
        let pattern = #"/(?:large|mw2000|woriginal|original|bmiddle|orj360|orj480|orj960|mw690|mw1024|thumbnail|thumb(?:180|300|150)?|small|wap360)/"#
        return url.replacingOccurrences(
            of: pattern,
            with: "/\(variant)/",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    private static func upgradeUltraLowRes(_ url: String) -> String {
        guard supportsSinaimgVariantRewrite(url) else { return url }
        let lowPattern = #"/(?:orj360|thumbnail|thumb(?:180|300|150)?|small|wap360)/"#
        return url.replacingOccurrences(
            of: lowPattern,
            with: "/bmiddle/",
            options: [.regularExpression, .caseInsensitive]
        )
    }
}

enum MediaType: String, Codable, Hashable, Sendable {
    case video
    case live
    case audio
}

struct FeedMedia: Identifiable, Codable, Hashable, Sendable {
    var id: String { streamUrl.isEmpty ? (coverUrl ?? title) : streamUrl }
    let type: MediaType
    let title: String
    let coverUrl: String?
    let streamUrl: String
    let downloadUrl: String?
    let durationSeconds: Int?
    let liveStatus: Int?
    let replayUrl: String?
    let coverWidth: Int?
    let coverHeight: Int?
    let fallbackUrls: [String]

    init(
        type: MediaType,
        title: String,
        coverUrl: String?,
        streamUrl: String,
        downloadUrl: String?,
        durationSeconds: Int?,
        liveStatus: Int?,
        replayUrl: String?,
        coverWidth: Int?,
        coverHeight: Int?,
        fallbackUrls: [String] = []
    ) {
        self.type = type
        self.title = title
        self.coverUrl = coverUrl
        self.streamUrl = streamUrl
        self.downloadUrl = downloadUrl
        self.durationSeconds = durationSeconds
        self.liveStatus = liveStatus
        self.replayUrl = replayUrl
        self.coverWidth = coverWidth
        self.coverHeight = coverHeight
        self.fallbackUrls = fallbackUrls
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case title
        case coverUrl
        case streamUrl
        case downloadUrl
        case durationSeconds
        case liveStatus
        case replayUrl
        case coverWidth
        case coverHeight
        case fallbackUrls
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(MediaType.self, forKey: .type)
        title = try container.decode(String.self, forKey: .title)
        coverUrl = try container.decodeIfPresent(String.self, forKey: .coverUrl)
        streamUrl = try container.decode(String.self, forKey: .streamUrl)
        downloadUrl = try container.decodeIfPresent(String.self, forKey: .downloadUrl)
        durationSeconds = try container.decodeIfPresent(Int.self, forKey: .durationSeconds)
        liveStatus = try container.decodeIfPresent(Int.self, forKey: .liveStatus)
        replayUrl = try container.decodeIfPresent(String.self, forKey: .replayUrl)
        coverWidth = try container.decodeIfPresent(Int.self, forKey: .coverWidth)
        coverHeight = try container.decodeIfPresent(Int.self, forKey: .coverHeight)
        fallbackUrls = try container.decodeIfPresent([String].self, forKey: .fallbackUrls) ?? []
    }

    var playbackCandidateUrls: [String] {
        var candidates: [String] = []
        func appendUnique(_ raw: String?) {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            if !candidates.contains(raw) {
                candidates.append(raw)
            }
        }
        appendUnique(resolvedPlaybackUrl)
        appendUnique(streamUrl)
        appendUnique(downloadUrl)
        appendUnique(replayUrl)
        for u in fallbackUrls {
            appendUnique(u)
        }
        return candidates
    }

    var resolvedPlaybackUrl: String? {
        if type != .live {
            return streamUrl.isEmpty ? nil : streamUrl
        }
        if liveStatus == 3 {
            return (replayUrl?.isEmpty == false ? replayUrl : nil) ?? (streamUrl.isEmpty ? nil : streamUrl)
        }
        if liveStatus == 1 {
            return streamUrl.isEmpty ? nil : streamUrl
        }
        return replayUrl ?? (streamUrl.isEmpty ? nil : streamUrl)
    }

    var formattedDuration: String? {
        guard let sec = durationSeconds, sec > 0 else { return nil }
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }

    var playHintLabel: String {
        if type == .live {
            if liveStatus == 1 { return "直播中" }
            if liveStatus == 3 { return "回放" }
            return "未开播"
        }
        if let dur = formattedDuration {
            return "点击播放 \(dur)"
        }
        return "点击播放"
    }

    var coverAspectRatio: CGFloat {
        guard let w = coverWidth, let h = coverHeight, w > 0, h > 0 else { return 16.0 / 9.0 }
        return min(max(CGFloat(w) / CGFloat(h), 0.42), 2.35)
    }

    var isPortraitVideo: Bool {
        coverAspectRatio < 0.95
    }
}

struct FeedUrlEntity: Identifiable, Codable, Hashable, Sendable {
    var id: String { shortUrl }
    let shortUrl: String
    let displayTitle: String
    let targetUrl: String
}

enum WeiboPostVisibility: Int, CaseIterable, Identifiable, Codable, Sendable {
    case `public` = 0
    case friendsCircle = 6
    case followers = 10
    case `private` = 1

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .public: return "公开"
        case .friendsCircle: return "好友圈"
        case .followers: return "粉丝"
        case .private: return "仅自己可见"
        }
    }

    var subtitle: String {
        switch self {
        case .public: return "所有人可见"
        case .friendsCircle: return "相互关注好友可见"
        case .followers: return "关注你的人可见"
        case .private: return "仅自己可见"
        }
    }

    static func fromApiValue(_ value: Int) -> WeiboPostVisibility? {
        if value == 2 { return .friendsCircle }
        return allCases.first { $0.rawValue == value }
    }
}

// MARK: - Timeline Channel & Selection

enum TimelineKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case following
    case original
    case friendsCircle
    case specialFollowing
    case favorites
    case liked
    case hot

    var id: String { rawValue }

    var label: String {
        switch self {
        case .following: return "最新微博"
        case .original: return "原创"
        case .friendsCircle: return "好友圈"
        case .specialFollowing: return "特别关注"
        case .favorites: return "我的收藏"
        case .liked: return "我的赞"
        case .hot: return "热门"
        }
    }

    static let primaryMenuKinds: [TimelineKind] = [.following, .original, .friendsCircle, .specialFollowing]
    static let secondaryMenuKinds: [TimelineKind] = [.favorites, .liked, .hot]
}

enum TimelineSelection: Hashable, Codable, Sendable {
    case builtIn(TimelineKind)
    case customGroup(TimelineGroup)

    var label: String {
        switch self {
        case .builtIn(let kind): return kind.label
        case .customGroup(let group): return group.name
        }
    }

    var cacheKey: String {
        switch self {
        case .builtIn(let kind): return "builtin_\(kind.rawValue)"
        case .customGroup(let group): return "group_\(group.id)"
        }
    }
}

// MARK: - Search Modes & Sorts

enum SearchMode: String, CaseIterable, Identifiable, Sendable {
    case weibo
    case user

    var id: String { rawValue }
    var label: String { self == .weibo ? "微博" : "用户" }
}

enum SearchWeiboSort: String, CaseIterable, Identifiable, Sendable {
    case comprehensive
    case realtime
    case hot

    var id: String { rawValue }
    var label: String {
        switch self {
        case .comprehensive: return "综合"
        case .realtime: return "实时"
        case .hot: return "热门"
        }
    }

    var mweiboType: String {
        switch self {
        case .comprehensive: return "1"
        case .realtime: return "61"
        case .hot: return "60"
        }
    }
}

struct SearchHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: String { key }
    let key: String
    let label: String
    let userId: String?
    let avatarUrl: String?
}

// MARK: - Comments, Reposts & Likes

enum CommentSort: String, CaseIterable, Identifiable, Sendable {
    case hot = "0"
    case time = "1"

    var id: String { rawValue }
    var label: String { self == .time ? "按时间" : "按热度" }
}

struct CommentsPage: Sendable {
    let items: [CommentItem]
    let nextCursor: String?
    let totalCount: Int?
}

final class CommentBox: @unchecked Sendable, Hashable {
    let values: [CommentItem]
    init(_ values: [CommentItem]) { self.values = values }
    static func == (lhs: CommentBox, rhs: CommentBox) -> Bool { lhs.values == rhs.values }
    func hash(into hasher: inout Hasher) { hasher.combine(values) }
}

struct CommentItem: Identifiable, Hashable, Sendable {
    let id: String
    let authorId: String
    let authorName: String
    let authorAvatarUrl: String?
    let verification: UserVerification?
    let text: String
    let createdAt: String?
    let likesCount: String
    let ipLocation: String?
    let images: [FeedImage]
    private let nestedBox: CommentBox
    let replyToAuthor: String?
    let replyToAuthorId: String?
    let moreInfoText: String?

    var comments: [CommentItem] { nestedBox.values }

    init(
        id: String,
        authorId: String = "",
        authorName: String,
        authorAvatarUrl: String? = nil,
        verification: UserVerification? = nil,
        text: String,
        createdAt: String? = nil,
        likesCount: String = "0",
        ipLocation: String? = nil,
        images: [FeedImage] = [],
        comments: [CommentItem] = [],
        replyToAuthor: String? = nil,
        replyToAuthorId: String? = nil,
        moreInfoText: String? = nil
    ) {
        self.id = id
        self.authorId = authorId
        self.authorName = authorName
        self.authorAvatarUrl = authorAvatarUrl
        self.verification = verification
        self.text = text
        self.createdAt = createdAt
        self.likesCount = likesCount
        self.ipLocation = ipLocation
        self.images = images
        self.nestedBox = CommentBox(comments)
        self.replyToAuthor = replyToAuthor
        self.replyToAuthorId = replyToAuthorId
        self.moreInfoText = moreInfoText
    }
}

struct RepostsPage: Sendable {
    let items: [CommentItem]
    let nextPage: Int?
    let totalCount: Int?
}

struct LikeUsersPage: Sendable {
    let users: [SearchUserItem]
    let nextPage: Int?
    let totalCount: Int?
}

// MARK: - User & Search Models

struct UserProfile: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let screenName: String
    let avatarUrl: String?
    let description: String?
    let location: String?
    let ipLocation: String?
    let verifiedReason: String?
    let verification: UserVerification?
    let followingCount: String
    let followersCount: String
    let statusesCount: String
    let coverUrl: String?
    var following: Bool
    let followMe: Bool
    let specialFollowing: Bool
    let gender: String?
}

struct HotSearchItem: Identifiable, Hashable, Sendable {
    var id: String { word }
    let word: String
    let label: String
    let heat: Int64
}

struct SearchUserItem: Identifiable, Hashable, Sendable {
    let id: String
    let screenName: String
    let avatarUrl: String?
    let description: String
    let followersCount: String
    let verified: Bool
    let verification: UserVerification?
}

struct SearchSuggestResult: Sendable {
    let hotQueries: [String]
    let users: [SearchUserItem]
}

struct RelationPage: Sendable {
    let users: [SearchUserItem]
    let nextCursor: Int?
}

struct SavedAccount: Identifiable, Codable, Hashable, Sendable {
    var id: String { uid }
    let uid: String
    var screenName: String
    var avatarUrl: String?
    var cookieHeader: String
    var updatedAt: Date
}
