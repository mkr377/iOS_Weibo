import SwiftUI
import UIKit

struct StatusDetailView: View {
    let initialItem: FeedItem

    @Environment(\.tabNavigation) private var tabNavigation
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    enum DetailSection: Int, CaseIterable, Identifiable {
        case comments = 0
        case reposts = 1
        case likes = 2

        var id: Int { rawValue }
    }

    @State private var item: FeedItem
    @State private var section: DetailSection = .comments
    @State private var commentSort: CommentSort = .hot

    @State private var comments: [CommentItem] = []
    @State private var commentsCursor: String?
    @State private var isLoadingComments = false

    @State private var reposts: [CommentItem] = []
    @State private var repostsPage: Int? = 1
    @State private var isLoadingReposts = false

    @State private var likeUsers: [SearchUserItem] = []
    @State private var likesPage: Int? = 1
    @State private var isLoadingLikes = false

    @State private var composeMode: ComposeMode?
    @State private var showDeleteConfirm = false

    init(initialItem: FeedItem) {
        self.initialItem = initialItem
        _item = State(initialValue: initialItem.normalizedForDisplay())
    }

    var body: some View {
        ZStack {
            AppPalette.background(colorScheme).ignoresSafeArea()

            // Original DetailScreen rounded 8pt card shell with 8pt outer frame
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        stickyAuthorHeader {
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo("detail_top", anchor: .top)
                            }
                        }

                        Divider().overlay(AppPalette.divider(colorScheme).opacity(0.45))

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Color.clear.frame(height: 1).id("detail_top")

                                FeedCardView(
                                    item: item,
                                    showAuthorRow: false,
                                    showActions: false,
                                    isCardStyle: false,
                                    isCurrentUserPost: item.authorId == accountStore.activeUid,
                                    onOpenDetail: { target in
                                        if target.id != item.id {
                                            tabNavigation.push(.statusDetail(target))
                                        }
                                    },
                                    onOpenProfile: { tabNavigation.push(.profile($0)) },
                                    onTapTopic: { topic in
                                        tabNavigation.pop()
                                        coordinator.openTopicSearch(topic)
                                    },
                                    onTapMention: { name in
                                        tabNavigation.pop()
                                        coordinator.openTopicSearch(name)
                                    }
                                )

                                Rectangle()
                                    .fill(AppPalette.background(colorScheme))
                                    .frame(height: 8)

                                Section {
                                    activeSectionContent
                                } header: {
                                    sectionTabBar
                                }
                            }
                            .padding(.bottom, 76)
                        }
                        .refreshable {
                            await loadAll()
                        }
                    }
                    .background(AppPalette.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            bottomComposerBar
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $composeMode) { mode in
            ComposeView(mode: mode) {
                coordinator.showToast("发送成功")
                Task { await loadComments(reset: true) }
            }
        }
        .task {
            await loadAll()
        }
        .alert("删除微博", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await deleteCurrentStatus() }
            }
        } message: {
            Text("确定要删除这条微博吗？删除后无法恢复。")
        }
    }

    // MARK: - Sticky Author Header

    private func stickyAuthorHeader(onScrollTop: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button {
                tabNavigation.pop()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if !item.authorId.isEmpty { tabNavigation.push(.profile(item.authorId)) }
            } label: {
                WeiboAvatarView(
                    urlString: item.authorAvatarUrl,
                    size: 36,
                    verification: item.verification
                )
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.authorName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .lineLimit(1)
                if !item.metadataLine.isEmpty {
                    Text(item.metadataLine)
                        .font(.system(size: 11))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onScrollTop)

            Menu {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Label(item.favorited ? "取消收藏" : "收藏", systemImage: item.favorited ? "star.slash" : "star")
                }
                Button {
                    UIPasteboard.general.string = item.text
                    coordinator.showToast("已复制正文")
                } label: {
                    Label("复制正文", systemImage: "doc.on.doc")
                }
                if let url = item.webURL {
                    ShareLink(item: url) {
                        Label("分享微博", systemImage: "square.and.arrow.up")
                    }
                    Link(destination: url) {
                        Label("在浏览器中打开", systemImage: "safari")
                    }
                }
                if !item.authorId.isEmpty && item.authorId == accountStore.activeUid {
                    Divider()
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除微博", systemImage: "trash")
                    }
                }
            } label: {
                Image("ic_chevron_down")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(width: 30, height: 30)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(AppPalette.surface(colorScheme))
    }

    // MARK: - Section Tab Header (Comments / Reposts / Likes)

    private var sectionTabBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                tabButton(title: "评论 \(item.commentsCount)", target: .comments)
                tabButton(title: "转发 \(item.repostsCount)", target: .reposts)
                tabButton(title: "赞 \(item.likesCount)", target: .likes)

                Spacer()

                if section == .comments {
                    Button {
                        commentSort = commentSort == .hot ? .time : .hot
                        Task { await loadComments(reset: true) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.system(size: 11, weight: .semibold))
                            Text(commentSort.label)
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .background(AppPalette.surface(colorScheme))

            Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))
        }
    }

    private func tabButton(title: String, target: DetailSection) -> some View {
        let selected = section == target
        return Button {
            withAnimation(.easeOut(duration: 0.18)) {
                section = target
            }
            switch target {
            case .comments:
                if comments.isEmpty { Task { await loadComments(reset: true) } }
            case .reposts:
                if reposts.isEmpty { Task { await loadReposts(reset: true) } }
            case .likes:
                if likeUsers.isEmpty { Task { await loadLikeUsers(reset: true) } }
            }
        } label: {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                Capsule()
                    .fill(selected ? theme.accentColor : .clear)
                    .frame(width: 24, height: 3)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Active Section List

    @ViewBuilder
    private var activeSectionContent: some View {
        switch section {
        case .comments:
            if isLoadingComments && comments.isEmpty {
                ProgressView()
                    .tint(theme.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else if comments.isEmpty {
                Text("暂无评论")
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 42)
            } else {
                ForEach(comments) { comment in
                    DetailCommentRow(
                        comment: comment,
                        statusAuthorId: item.authorId,
                        showLikes: theme.showCommentLikes,
                        onTapAuthor: { tabNavigation.push(.profile($0)) },
                        onReply: { composeMode = .comment(item, replyTo: comment) }
                    )
                    Divider()
                        .overlay(AppPalette.divider(colorScheme).opacity(0.35))
                        .padding(.leading, 56)
                }
                if commentsCursor != nil {
                    Button {
                        Task { await loadComments(reset: false) }
                    } label: {
                        Text(isLoadingComments ? "加载中…" : "加载更多评论")
                            .font(.system(size: 13))
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .reposts:
            if isLoadingReposts && reposts.isEmpty {
                ProgressView()
                    .tint(theme.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else if reposts.isEmpty {
                Text("暂无转发")
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 42)
            } else {
                ForEach(reposts) { entry in
                    DetailCommentRow(
                        comment: entry,
                        statusAuthorId: item.authorId,
                        showLikes: false,
                        onTapAuthor: { tabNavigation.push(.profile($0)) },
                        onReply: {}
                    )
                    Divider()
                        .overlay(AppPalette.divider(colorScheme).opacity(0.35))
                        .padding(.leading, 56)
                }
            }

        case .likes:
            if isLoadingLikes && likeUsers.isEmpty {
                ProgressView()
                    .tint(theme.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else if likeUsers.isEmpty {
                Text("暂无点赞用户")
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 42)
            } else {
                ForEach(likeUsers) { user in
                    Button {
                        tabNavigation.push(.profile(user.id))
                    } label: {
                        HStack(spacing: 11) {
                            WeiboAvatarView(
                                urlString: user.avatarUrl,
                                size: 36,
                                verification: user.verification
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.screenName)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                                if !user.description.isEmpty {
                                    Text(user.description)
                                        .font(.system(size: 12))
                                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                        .overlay(AppPalette.divider(colorScheme).opacity(0.35))
                        .padding(.leading, 60)
                }
            }
        }
    }

    // MARK: - Bottom Composer Dock

    private var bottomComposerBar: some View {
        HStack(spacing: 12) {
            Button {
                composeMode = .comment(item, replyTo: nil)
            } label: {
                HStack(spacing: 6) {
                    Text("写评论…")
                        .font(.system(size: 14))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(AppPalette.surfaceContainer(colorScheme), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                composeMode = .repost(item)
            } label: {
                Text("转发")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)

            Button {
                let impact = UIImpactFeedbackGenerator(style: .light)
                impact.impactOccurred()
                Task { await toggleLike() }
            } label: {
                HStack(spacing: 3) {
                    Text(item.liked ? "已赞" : "赞")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.liked ? AppPalette.statusLikeRed : AppPalette.secondaryText(colorScheme))
                    if item.liked {
                        Image("ic_status_like")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 15, height: 15)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))
        }
    }

    // MARK: - Networking

    private func loadAll() async {
        async let expand: Void = expandIfNeeded()
        async let cmts: Void = loadComments(reset: true)
        _ = await (expand, cmts)
    }

    private func expandIfNeeded() async {
        guard item.requiresLongTextFetch || item.isLongText else { return }
        if let fullText = try? await holder.client.expandLongText(statusId: item.statusId) {
            item = item.updatingText(fullText, isLongText: false, requiresFetch: false)
        }
    }

    private func loadComments(reset: Bool) async {
        if reset { isLoadingComments = true }
        let cursor = reset ? nil : commentsCursor
        if let page = try? await holder.client.loadComments(item: item, sort: commentSort, cursor: cursor) {
            if reset {
                comments = page.items
            } else {
                let ids = Set(comments.map(\.id))
                comments.append(contentsOf: page.items.filter { !ids.contains($0.id) })
            }
            commentsCursor = page.nextCursor
        }
        isLoadingComments = false
    }

    private func loadReposts(reset: Bool) async {
        if reset { isLoadingReposts = true }
        let targetPage = reset ? 1 : (repostsPage ?? 1)
        if let page = try? await holder.client.loadReposts(item: item, page: targetPage) {
            if reset {
                reposts = page.items
            } else {
                reposts.append(contentsOf: page.items)
            }
            repostsPage = page.nextPage
        }
        isLoadingReposts = false
    }

    private func loadLikeUsers(reset: Bool) async {
        if reset { isLoadingLikes = true }
        let targetPage = reset ? 1 : (likesPage ?? 1)
        if let page = try? await holder.client.loadLikeUsers(item: item, page: targetPage) {
            if reset {
                likeUsers = page.users
            } else {
                let ids = Set(likeUsers.map(\.id))
                likeUsers.append(contentsOf: page.users.filter { !ids.contains($0.id) })
            }
            likesPage = page.nextPage
        }
        isLoadingLikes = false
    }

    private func toggleLike() async {
        let next = !item.liked
        item.liked = next
        item.likesCount = WeiboJsonParser.bumpDisplayCount(item.likesCount, delta: next ? 1 : -1)
        do {
            try await holder.client.setLike(item: item, like: next)
        } catch {
            item.liked = !next
            item.likesCount = WeiboJsonParser.bumpDisplayCount(item.likesCount, delta: next ? -1 : 1)
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "点赞失败"))
        }
    }

    private func toggleFavorite() async {
        let next = !item.favorited
        item.favorited = next
        do {
            try await holder.client.setFavorite(item: item, favorite: next)
            coordinator.showToast(next ? "已收藏" : "已取消收藏")
        } catch {
            item.favorited = !next
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "操作失败"))
        }
    }

    private func deleteCurrentStatus() async {
        let deleteId = (!item.id.isEmpty && item.id != "0") ? item.id : item.statusId
        guard !deleteId.isEmpty else { return }
        do {
            try await holder.client.deleteStatus(statusId: deleteId)
            InlineVideoPlaybackManager.shared.stopAll()
            coordinator.homeRefreshTrigger += 1
            coordinator.profileRefreshTrigger += 1
            coordinator.showToast("已删除微博")
            tabNavigation.pop()
        } catch {
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "删除失败，请稍后重试"))
        }
    }
}

// MARK: - Original Detail Comment Row

private struct DetailCommentRow: View {
    let comment: CommentItem
    let statusAuthorId: String
    let showLikes: Bool
    let onTapAuthor: (String) -> Void
    let onReply: () -> Void

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var boundsCollector = GalleryBoundsCollector(cornerRadius: 8)

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if !comment.authorId.isEmpty { onTapAuthor(comment.authorId) }
            } label: {
                WeiboAvatarView(
                    urlString: comment.authorAvatarUrl,
                    size: 34,
                    verification: comment.verification
                )
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(comment.authorName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))

                    if !comment.authorId.isEmpty && comment.authorId == statusAuthorId {
                        Text("博主")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(theme.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(theme.accentColor.opacity(0.14), in: Capsule())
                    }

                    Spacer()

                    if showLikes && comment.likesCount != "0" {
                        Text("赞 \(comment.likesCount)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    }
                }

                RichTextView(
                    text: comment.text,
                    urlEntities: [],
                    fontSize: max(14, theme.bodyFontSize - 1),
                    lineSpacing: max(2.5, theme.bodyLineSpacing - 1)
                )

                if !comment.images.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(comment.images.enumerated()), id: \.offset) { idx, img in
                            WeiboRemoteImage(urlString: img.thumbnailUrl, contentMode: .fill)
                                .frame(width: 88, height: 88)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .trackGallerySource(
                                    collector: boundsCollector,
                                    index: idx,
                                    isHidden: coordinator.isGallerySourceHidden(groupId: boundsCollector.groupId, index: idx)
                                )
                                .onTapGesture {
                                    coordinator.openGallery(
                                        images: comment.images,
                                        index: idx,
                                        sourceCollector: boundsCollector
                                    )
                                }
                        }
                    }
                    .padding(.top, 2)
                }

                HStack(spacing: 8) {
                    let t = TimeUtils.formatWeiboTime(comment.createdAt)
                    if !t.isEmpty { Text(t) }
                    if let ip = comment.ipLocation, !ip.isEmpty { Text(ip) }
                }
                .font(.system(size: 11))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))

                if !comment.comments.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(comment.comments.prefix(3)) { reply in
                            HStack(alignment: .top, spacing: 0) {
                                Text(reply.authorName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(theme.accentColor)
                                Text(": \(reply.text)")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(AppPalette.primaryText(colorScheme).opacity(0.88))
                            }
                        }
                        if let more = comment.moreInfoText, !more.isEmpty {
                            Text(more)
                                .font(.system(size: 12))
                                .foregroundStyle(AppPalette.topicBlue)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppPalette.quotedBackground(colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onReply)
    }
}
