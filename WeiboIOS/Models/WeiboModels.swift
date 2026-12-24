import Foundation

// MARK: - Timeline & Feed Models

struct TimelinePage: Hashable, Sendable {
    let items: [FeedItem]
    let nextCursor: String?
}

final class FeedItemBox: @unchecked Sendable, Hashable {
    let value: FeedItem
    init(_ value: FeedItem) { self.value = value }
    static func == (lhs: FeedItemBox, rhs: FeedItemBox) -> Bool { lhs.value == rhs.value }
    func hash(into hasher: inout Hasher) { hasher.combine(value) }
}

struct FeedItem: Identifiable, Hashable, Sendable {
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
        verifiedType: Int = -1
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
    }

    var webURL: URL? {
        let key = statusId.isEmpty ? id : statusId
        guard !authorId.isEmpty, !key.isEmpty else { return nil }
        return URL(string: "https://weibo.com/\(authorId)/\(key)")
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
            verifiedType: verifiedType
        )
    }
}

struct FeedImage: Identifiable, Hashable, Sendable {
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
    var isGif: Bool { type == "gif" }

    var preferredAspectRatio: CGFloat {
        guard let w = width, let h = height, w > 0, h > 0 else { return 1.0 }
        return min(max(CGFloat(w) / CGFloat(h), 0.45), 2.2)
    }
}

enum MediaType: String, Hashable, Sendable {
    case video
    case live
    case audio
}

struct FeedMedia: Identifiable, Hashable, Sendable {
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

    var liveBadgeLabel: String? {
        guard type == .live else { return nil }
        if liveStatus == 1 { return "直播" }
        if liveStatus == 3 { return "回放" }
        return "未开播"
    }
}

struct FeedUrlEntity: Identifiable, Hashable, Sendable {
    var id: String { shortUrl }
    let shortUrl: String
    let displayTitle: String
    let targetUrl: String
}

enum WeiboPostVisibility: Int, CaseIterable, Identifiable, Sendable {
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

    var modifyApiValue: Int {
        self == .friendsCircle ? 2 : rawValue
    }

    static func fromApiValue(_ value: Int) -> WeiboPostVisibility? {
        if value == 2 { return .friendsCircle }
        return allCases.first { $0.rawValue == value }
    }
}

// MARK: - Timeline Channel

enum TimelineKind: String, CaseIterable, Identifiable, Sendable {
    case following
    case original
    case friendsCircle
    case favorites
    case liked
    case hot

    var id: String { rawValue }

    var label: String {
        switch self {
        case .following: return "最新微博"
        case .original: return "原创"
        case .friendsCircle: return "好友圈"
        case .favorites: return "我的收藏"
        case .liked: return "我的赞"
        case .hot: return "热门"
        }
    }

    var systemImage: String {
        switch self {
        case .following: return "house.fill"
        case .original: return "sparkles"
        case .friendsCircle: return "person.2.fill"
        case .favorites: return "star.fill"
        case .liked: return "heart.fill"
        case .hot: return "flame.fill"
        }
    }
}

// MARK: - Comments & Reposts

enum CommentSort: String, CaseIterable, Identifiable, Sendable {
    case time = "1"
    case hot = "0"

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

// MARK: - User & Search Models

struct UserProfile: Identifiable, Hashable, Sendable {
    let id: String
    let screenName: String
    let avatarUrl: String?
    let description: String?
    let location: String?
    let ipLocation: String?
    let verifiedReason: String?
    let followingCount: String
    let followersCount: String
    let statusesCount: String
    let coverUrl: String?
    var following: Bool
    let followMe: Bool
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
