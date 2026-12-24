import SwiftUI

struct StatusDetailView: View {
    let initialItem: FeedItem
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    enum DetailTab: String, CaseIterable, Identifiable {
        case comments = "评论"
        case reposts = "转发"
        var id: String { rawValue }
    }

    @State private var item: FeedItem
    @State private var selectedTab: DetailTab = .comments
    @State private var commentSort: CommentSort = .time

    @State private var comments: [CommentItem] = []
    @State private var commentsCursor: String?
    @State private var reposts: [CommentItem] = []
    @State private var repostsPage: Int? = 1
    @State private var isLoading = false

    @State private var gallerySelection: GallerySelection?
    @State private var playingMedia: FeedMedia?
    @State private var composeMode: ComposeMode?
    @State private var profileUid: String?

    init(initialItem: FeedItem) {
        self.initialItem = initialItem
        _item = State(initialValue: initialItem)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                FeedCardView(
                    item: item,
                    onOpenDetail: { _ in },
                    onOpenProfile: { profileUid = $0 },
                    onTapImage: { imgs, idx in gallerySelection = GallerySelection(images: imgs, index: idx) },
                    onPlayVideo: { playingMedia = $0 },
                    onLike: { _ in Task { await toggleLike() } },
                    onComment: { _ in composeMode = .comment(item, replyTo: nil) },
                    onRepost: { _ in composeMode = .repost(item) },
                    onFavorite: { _ in Task { await toggleFavorite() } }
                )

                Divider()

                // Tab bar + sort toggle
                HStack(spacing: 20) {
                    ForEach(DetailTab.allCases) { tab in
                        Button {
                            selectedTab = tab
                            if tab == .reposts && reposts.isEmpty {
                                Task { await loadReposts(reset: true) }
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Text(tab == .comments ? "评论 \(item.commentsCount)" : "转发 \(item.repostsCount)")
                                    .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                                    .foregroundStyle(selectedTab == tab ? .primary : .secondary)
                                Capsule()
                                    .fill(selectedTab == tab ? theme.accentColor : .clear)
                                    .frame(width: 28, height: 3)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if selectedTab == .comments {
                        Button {
                            commentSort = commentSort == .time ? .hot : .time
                            Task { await loadComments(reset: true) }
                        } label: {
                            Label(commentSort.label, systemImage: "arrow.up.arrow.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))

                Divider()

                if isLoading && (selectedTab == .comments ? comments.isEmpty : reposts.isEmpty) {
                    HStack {
                        Spacer()
                        ProgressView().padding(.vertical, 32)
                        Spacer()
                    }
                } else if selectedTab == .comments {
                    if comments.isEmpty {
                        ContentUnavailableView("暂无评论", systemImage: "bubble.right")
                            .padding(.vertical, 30)
                    } else {
                        ForEach(comments) { comment in
                            CommentRowView(
                                comment: comment,
                                statusAuthorId: item.authorId,
                                showLikes: theme.showCommentLikes,
                                onTapAuthor: { profileUid = $0 },
                                onReply: { composeMode = .comment(item, replyTo: comment) }
                            )
                            Divider().padding(.leading, 56)
                        }
                        if commentsCursor != nil {
                            Button("加载更多评论") {
                                Task { await loadComments(reset: false) }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                        }
                    }
                } else {
                    if reposts.isEmpty {
                        ContentUnavailableView("暂无转发", systemImage: "arrow.2.squarepath")
                            .padding(.vertical, 30)
                    } else {
                        ForEach(reposts) { entry in
                            CommentRowView(
                                comment: entry,
                                statusAuthorId: item.authorId,
                                showLikes: false,
                                onTapAuthor: { profileUid = $0 },
                                onReply: {}
                            )
                            Divider().padding(.leading, 56)
                        }
                    }
                }
            }
            .padding(.bottom, 80)
        }
        .background(Color(.systemBackground))
        .navigationTitle("微博正文")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Button {
                    composeMode = .comment(item, replyTo: nil)
                } label: {
                    HStack {
                        Image(systemName: "square.and.pencil")
                        Text("写评论…")
                        Spacer()
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    composeMode = .repost(item)
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .padding(10)
                }

                Button {
                    Task { await toggleLike() }
                } label: {
                    Image(systemName: item.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.system(size: 18))
                        .foregroundStyle(item.liked ? .red : .secondary)
                        .padding(10)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
        .fullScreenCover(item: $gallerySelection) { sel in
            ImageGalleryView(images: sel.images, initialIndex: sel.index)
        }
        .fullScreenCover(item: $playingMedia) { media in
            VideoPlayerSheetView(media: media)
        }
        .sheet(item: $composeMode) { mode in
            ComposeView(mode: mode) {
                Task { await loadComments(reset: true) }
            }
        }
        .navigationDestination(item: $profileUid) { uid in
            ProfileView(uid: uid)
        }
        .refreshable {
            await loadAll()
        }
        .task {
            await loadAll()
        }
    }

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
        if reset { isLoading = true }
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
        isLoading = false
    }

    private func loadReposts(reset: Bool) async {
        if reset { isLoading = true }
        let targetPage = reset ? 1 : (repostsPage ?? 1)
        if let page = try? await holder.client.loadReposts(item: item, page: targetPage) {
            if reset {
                reposts = page.items
            } else {
                reposts.append(contentsOf: page.items)
            }
            repostsPage = page.nextPage
        }
        isLoading = false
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
        }
    }

    private func toggleFavorite() async {
        let next = !item.favorited
        item.favorited = next
        do {
            try await holder.client.setFavorite(item: item, favorite: next)
        } catch {
            item.favorited = !next
        }
    }
}

private struct CommentRowView: View {
    let comment: CommentItem
    let statusAuthorId: String
    let showLikes: Bool
    let onTapAuthor: (String) -> Void
    let onReply: () -> Void
    @Environment(ThemeSettings.self) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if !comment.authorId.isEmpty { onTapAuthor(comment.authorId) }
            } label: {
                AvatarView(urlString: comment.authorAvatarUrl, size: 34)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(comment.authorName)
                        .font(.footnote.weight(.semibold))
                    if !comment.authorId.isEmpty && comment.authorId == statusAuthorId {
                        Text("博主")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(theme.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(theme.accentColor.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    if showLikes && comment.likesCount != "0" {
                        HStack(spacing: 3) {
                            Image(systemName: "hand.thumbsup")
                            Text(comment.likesCount)
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }

                Text(comment.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)

                HStack(spacing: 8) {
                    Text(TimeUtils.formatWeiboTime(comment.createdAt))
                    if let ip = comment.ipLocation, !ip.isEmpty {
                        Text(ip)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if !comment.comments.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(comment.comments.prefix(3)) { reply in
                            Text("\(reply.authorName): \(reply.text)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let more = comment.moreInfoText, !more.isEmpty {
                            Text(more)
                                .font(.caption)
                                .foregroundStyle(Color(red: 0.29, green: 0.59, blue: 0.81))
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onReply)
    }
}
