import Foundation

enum WeiboEndpoints {
    static let home = "https://weibo.com/"
    static let passportLogin = "https://passport.weibo.cn/signin/login"
    static let passportOrigin = "https://passport.weibo.cn/"
    static let friendsCircleGid = "100097312739005"

    static let config = "/ajax/config"
    static let following = "/ajax/feed/friendstimeline"
    static let groupTimeline = "/ajax/feed/groupstimeline"
    static let hotTimeline = "/ajax/feed/hottimeline"
    static let allGroups = "/ajax/feed/allGroups"
    static let favorites = "/ajax/favorites/all_fav"
    static let statusFavoriteCreate = "/ajax/statuses/createFavorites"
    static let statusFavoriteDestroy = "/ajax/statuses/destoryFavorites"
    static let likedStatuses = "/ajax/statuses/likelist"
    static let statusComments = "/ajax/statuses/buildComments"
    static let commentCreate = "/ajax/comments/create"
    static let commentReply = "/ajax/comments/reply"
    static let statusLongText = "/ajax/statuses/longtext"
    static let statusDetail = "/ajax/statuses/show"
    static let statusRepost = "/ajax/statuses/repost"
    static let statusRepostTimeline = "/ajax/statuses/repostTimeline"
    static let statusDestroy = "/ajax/statuses/destroy"
    static let profileInfo = "/ajax/profile/info"
    static let profileDetail = "/ajax/profile/detail"
    static let userTimeline = "/ajax/statuses/mymblog"
    static let profileImageWall = "/ajax/profile/getImageWall"
    static let followCreate = "/ajax/friendships/create"
    static let followDestroy = "/ajax/friendships/destory"
    static let friends = "/ajax/friendships/friends"
    static let setLike = "/ajax/statuses/setLike"
    static let cancelLike = "/ajax/statuses/cancelLike"
    static let searchBand = "/ajax/side/searchBand"
    static let searchSide = "/ajax/side/search"

    static func timelinePath(for kind: TimelineKind) -> String {
        switch kind {
        case .following, .original:
            return following
        case .friendsCircle:
            return groupTimeline
        case .favorites:
            return favorites
        case .liked:
            return likedStatuses
        case .hot:
            return hotTimeline
        }
    }
}
