import SwiftUI
import UIKit

struct ProfileView: View {
    let uid: String
    var isCurrentUser: Bool = false

    @Environment(\.tabNavigation) private var tabNavigation
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    enum ProfileTab: Int, CaseIterable, Identifiable {
        case posts = 0
        case photos = 1
        case videos = 2
        case likes = 3

        var id: Int { rawValue }
        var label: String {
            switch self {
            case .posts: return "微博"
            case .photos: return "相册"
            case .videos: return "视频"
            case .likes: return "赞过"
            }
        }
    }

    @State private var profile: UserProfile?
    @State private var selectedTab: ProfileTab = .posts
    @State private var posts: [FeedItem] = []
    @State private var postsPage: Int = 1
    @State private var postsHasMore: Bool = true
    @State private var originalPostsOnly: Bool = false
    @State private var originalPosts: [FeedItem] = []
    @State private var originalPostsPage: Int = 1
    @State private var originalPostsLoaded: Bool = false
    @State private var originalPostsHasMore: Bool = true
    @State private var isLoadingOriginalPosts: Bool = false
    @State private var isLoadingMoreOriginalPosts: Bool = false
    @State private var originalPostsError: String?
    @State private var photos: [FeedImage] = []
    @State private var loadedSessionKey: String?
    @State private var likedPosts: [FeedItem] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var followLoading = false
    @State private var expandingIds: Set<String> = []

    @State private var searchExpanded = false
    @State private var userSearchQuery = ""
    @State private var userSearchResults: [FeedItem] = []
    @State private var isSearchingUserPosts = false
    @State private var pendingDeleteItem: FeedItem?
    @State private var composeTarget: ComposeMode?

    @State private var coverBoundsCollector = GalleryBoundsCollector(cornerRadius: 0)
    @State private var avatarBoundsCollector = GalleryBoundsCollector(cornerRadius: 40)
    @State private var albumBoundsCollector = GalleryBoundsCollector(cornerRadius: 0)

    @State private var pullOffset: CGFloat = 0
    @State private var isPullRefreshing = false
    @State private var pullTriggeredDuringDrag = false
    @State private var activeRefreshTask: Task<Void, Never>?

    private let pullRefreshThreshold: CGFloat = 70

    private var videoPosts: [FeedItem] {
        posts.filter { $0.media != nil }
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppPalette.background(colorScheme).ignoresSafeArea()

            ScrollView {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ProfileScrollPullOffsetKey.self,
                                    value: max(0, geo.frame(in: .named("profile_scroll_space")).minY)
                                )
                            }
                        )

                    profileCoverAndHeader

                    // Original underline tabs + inline user-post search icon
                    profileTabsBar

                    Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))

                    if searchExpanded && !userSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        if isSearchingUserPosts {
                            ProgressView()
                                .tint(theme.accentColor)
                                .padding(.top, 44)
                        } else {
                            postsList(userSearchResults, emptyText: "未找到匹配的微博")
                        }
                    } else {
                        switch selectedTab {
                        case .posts:
                            if accountStore.isLoggedIn {
                                profilePostsFilterBar
                            }
                            if originalPostsOnly {
                                postsList(
                                    originalPosts,
                                    emptyText: originalPostsError ?? "暂无原创微博",
                                    isListLoading: isLoadingOriginalPosts,
                                    isListLoadingMore: isLoadingMoreOriginalPosts,
                                    hasMore: originalPostsHasMore,
                                    retryAction: originalPostsError != nil ? {
                                        Task { await loadOriginalPosts(refresh: true) }
                                    } : nil
                                )
                            } else {
                                postsList(
                                    posts,
                                    emptyText: "暂无微博",
                                    isListLoading: isLoading,
                                    isListLoadingMore: isLoadingMore,
                                    hasMore: postsHasMore
                                )
                            }
                        case .photos:
                            photosGrid
                        case .videos:
                            postsList(videoPosts, emptyText: "暂无视频", isListLoading: isLoading, isListLoadingMore: false, hasMore: false)
                        case .likes:
                            postsList(likedPosts, emptyText: "暂无公开赞过的微博", isListLoading: isLoading, isListLoadingMore: false, hasMore: false)
                        }
                    }
                }
                .padding(.bottom, isCurrentUser ? 92 : 36)
            }
            .coordinateSpace(name: "profile_scroll_space")
            .ignoresSafeArea(edges: .top)
            .onPreferenceChange(ProfileScrollPullOffsetKey.self) { newPull in
                handlePullOffsetChange(newPull)
            }

            // Visible floating pull-to-refresh indicator positioned cleanly below the Dynamic Island / status bar
            profilePullRefreshIndicator
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: selectedTab) { _, tab in
            Task { await loadTabIfNeeded(tab) }
        }
        .onChange(of: originalPostsOnly) { _, isOriginal in
            if isOriginal && !originalPostsLoaded {
                Task { await loadOriginalPosts(refresh: true) }
            }
        }
        .onChange(of: coordinator.profileRefreshTrigger) { _, _ in
            if isCurrentUser {
                triggerCancellationSafeProfileRefresh(showPullSpinner: false, showFeedback: false)
            }
        }
        .task(id: "\(uid)-\(accountStore.sessionEpoch)") {
            await loadProfile(force: false)
        }
        .sheet(item: $composeTarget) { mode in
            ComposeView(mode: mode) {
                coordinator.showToast("发送成功")
                triggerCancellationSafeProfileRefresh(showPullSpinner: false, showFeedback: false)
            }
        }
        .alert(
            "删除微博",
            isPresented: Binding(
                get: { pendingDeleteItem != nil },
                set: { if !$0 { pendingDeleteItem = nil } }
            )
        ) {
            Button("取消", role: .cancel) { pendingDeleteItem = nil }
            Button("删除", role: .destructive) {
                guard let target = pendingDeleteItem else { return }
                pendingDeleteItem = nil
                Task { await deleteStatus(target) }
            }
        } message: {
            Text("确定要删除这条微博吗？删除后无法恢复。")
        }
    }

    @ViewBuilder
    private var profilePullRefreshIndicator: some View {
        let progress = min(1.0, max(0.0, (pullOffset - 10) / max(1, pullRefreshThreshold - 10)))
        let visible = isPullRefreshing || pullOffset > 10
        if visible {
            let pullDrop: CGFloat = isPullRefreshing ? 10 : min(22, progress * 18)
            ZStack {
                Circle()
                    .fill(.regularMaterial)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.16), radius: 10, x: 0, y: 4)

                if isPullRefreshing {
                    ProgressView()
                        .tint(theme.accentColor)
                        .scaleEffect(0.88)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(progress >= 1.0 ? theme.accentColor : AppPalette.primaryText(colorScheme))
                        .rotationEffect(.degrees(Double(progress) * 260))
                }
            }
            .frame(width: 36, height: 36)
            .scaleEffect(isPullRefreshing ? 1.0 : (0.72 + 0.28 * progress))
            .opacity(isPullRefreshing ? 1.0 : min(1.0, progress * 1.4))
            .padding(.top, pullDrop)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .zIndex(20)
        }
    }

    private func handlePullOffsetChange(_ newPull: CGFloat) {
        if abs(newPull - pullOffset) >= 0.5 || (newPull == 0 && pullOffset != 0) {
            pullOffset = newPull
        }
        if newPull <= 6 {
            pullTriggeredDuringDrag = false
            return
        }
        if !isPullRefreshing && !pullTriggeredDuringDrag && newPull >= pullRefreshThreshold {
            pullTriggeredDuringDrag = true
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            triggerCancellationSafeProfileRefresh(showPullSpinner: true, showFeedback: true)
        }
    }

    private func triggerCancellationSafeProfileRefresh(showPullSpinner: Bool, showFeedback: Bool) {
        activeRefreshTask?.cancel()
        if showPullSpinner {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                isPullRefreshing = true
            }
        }
        activeRefreshTask = Task { @MainActor in
            let outcome = await loadProfile(force: true)
            if showPullSpinner {
                withAnimation(.easeOut(duration: 0.22)) {
                    isPullRefreshing = false
                }
            }
            if showFeedback {
                switch outcome {
                case .success:
                    let haptic = UINotificationFeedbackGenerator()
                    haptic.notificationOccurred(.success)
                    coordinator.showToast("已刷新")
                case .authExpired:
                    accountStore.markCurrentSessionAuthExpired(reason: "profile-refresh-auth-expired")
                    if !coordinator.showAuthExpiredAlert {
                        coordinator.showToast("登录状态已失效，请重新登录", allowWhenSignedOut: true)
                    }
                case .failed(let message):
                    if !message.isEmpty {
                        coordinator.showToast(message, isLoggedIn: accountStore.isLoggedIn)
                    }
                }
            }
        }
    }

    // MARK: - Original Cover Banner + 1/3 Overlapping Avatar Header

    private var profileCoverAndHeader: some View {
        let avatarSize: CGFloat = 80
        let coverHeight: CGFloat = 186
        let avatarOverlap: CGFloat = avatarSize / 3.0

        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                // Cover Banner
                ZStack(alignment: .top) {
                    LinearGradient(
                        colors: [
                            theme.accentColor.opacity(0.26),
                            AppPalette.surface(colorScheme).opacity(0.5),
                            AppPalette.surfaceContainer(colorScheme)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if let cover = profile?.coverUrl, !cover.isEmpty {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: coverHeight)
                            .overlay {
                                WeiboRemoteImage(
                                    urlString: cover,
                                    contentMode: .fill,
                                    keepPreviousImageWhileLoading: true
                                )
                            }
                            .clipped()
                            .contentShape(Rectangle())
                            .trackGallerySource(
                                collector: coverBoundsCollector,
                                index: 0,
                                isHidden: coordinator.isGallerySourceHidden(groupId: coverBoundsCollector.groupId, index: 0)
                            )
                            .onTapGesture {
                                coordinator.openGallery(
                                    images: [FeedImage(id: "cover", thumbnailUrl: cover, largeUrl: cover, livePhotoVideoUrl: nil, width: nil, height: nil, type: nil)],
                                    index: 0,
                                    sourceCollector: coverBoundsCollector
                                )
                            }
                    }

                    // Subtle top scrim for floating icon buttons
                    LinearGradient(
                        colors: [.black.opacity(0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 92)
                    .allowsHitTesting(false)

                    // Floating Top Controls (Back on visited profile, Settings gear on Mine)
                    HStack {
                        if !isCurrentUser {
                            Button {
                                tabNavigation.pop()
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(.black.opacity(0.32), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        if isCurrentUser {
                            Button {
                                tabNavigation.push(.settings)
                            } label: {
                                Image(systemName: "gearshape")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(.black.opacity(0.32), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 54)
                }
                .frame(height: coverHeight)
                .clipped()

                // White Info Card below cover
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        // Left column under avatar: verified reason + IP location
                        VStack(spacing: 3) {
                            Spacer().frame(height: avatarSize - avatarOverlap + 4)

                            if let reason = profile?.verifiedReason, !reason.isEmpty {
                                Text(reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                            }
                            if let ip = profile?.ipLocation, !ip.isEmpty {
                                Text("IP属地：\(ip)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: avatarSize)

                        // Right column: Screen name + Bio
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile?.screenName ?? accountStore.activeAccount?.screenName ?? "微博用户")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(AppPalette.primaryText(colorScheme))
                                .lineLimit(2)

                            if let desc = profile?.description, !desc.isEmpty {
                                Text(desc)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // Inline Stats Row (粉丝 / 关注 / 微博) + Follow Capsule Button
                    HStack(spacing: 12) {
                        HStack(spacing: 16) {
                            inlineStat(value: profile?.followersCount ?? "--", label: "粉丝") {
                                tabNavigation.push(.relationList(
                                    uid: uid,
                                    initialFollowers: true,
                                    screenName: profile?.screenName ?? "用户"
                                ))
                            }
                            inlineStat(value: profile?.followingCount ?? "--", label: "关注") {
                                tabNavigation.push(.relationList(
                                    uid: uid,
                                    initialFollowers: false,
                                    screenName: profile?.screenName ?? "用户"
                                ))
                            }
                            inlineStat(value: profile?.statusesCount ?? "--", label: "微博", onTap: nil)
                        }

                        Spacer()

                        if !isCurrentUser, let profile {
                            Button {
                                Task { await toggleFollow(profile) }
                            } label: {
                                let label: String = {
                                    if profile.specialFollowing { return "特别关注" }
                                    if profile.following && profile.followMe { return "互相关注" }
                                    return profile.following ? "已关注" : "关注"
                                }()
                                Text(followLoading ? "…" : label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(profile.following ? AppPalette.primaryText(colorScheme) : theme.currentSwatch.readableForeground)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 7)
                                    .background(
                                        profile.following ? AppPalette.surfaceContainer(colorScheme) : theme.accentColor,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(followLoading)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .background(AppPalette.surface(colorScheme))
            }

            // Overlapping Verified Avatar (1/3 above card, 2/3 inside)
            let avatarUrl = profile?.avatarUrl ?? (isCurrentUser ? accountStore.activeAccount?.avatarUrl : nil)
            WeiboAvatarView(
                urlString: avatarUrl,
                size: avatarSize,
                verification: profile?.verification,
                borderWidth: 2.5,
                borderColor: AppPalette.surface(colorScheme),
                keepPreviousImageWhileLoading: true
            )
            .trackGallerySource(
                collector: avatarBoundsCollector,
                index: 0,
                isHidden: coordinator.isGallerySourceHidden(groupId: avatarBoundsCollector.groupId, index: 0)
            )
            .padding(.leading, 16)
            .offset(y: coverHeight - avatarOverlap)
            .onTapGesture {
                if let avatarUrl, !avatarUrl.isEmpty {
                    coordinator.openGallery(
                        images: [FeedImage(id: "avatar", thumbnailUrl: avatarUrl, largeUrl: avatarUrl, livePhotoVideoUrl: nil, width: nil, height: nil, type: nil)],
                        index: 0,
                        sourceCollector: avatarBoundsCollector
                    )
                }
            }
        }
    }

    private func inlineStat(value: String, label: String, onTap: (() -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(AppPalette.primaryText(colorScheme))
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
    }

    // MARK: - Original Underline Tabs + User Post Search

    private var profileTabsBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                ForEach(ProfileTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            selectedTab = tab
                            searchExpanded = false
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Text(tab.label)
                                .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                            Capsule()
                                .fill(isSelected ? theme.accentColor : .clear)
                                .frame(width: 22, height: 3)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        searchExpanded.toggle()
                        if !searchExpanded {
                            userSearchQuery = ""
                            userSearchResults = []
                        }
                    }
                } label: {
                    Image(systemName: searchExpanded ? "xmark" : "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .background(AppPalette.surface(colorScheme))

            if searchExpanded {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    TextField(isCurrentUser ? "搜索我的微博" : "搜索TA的微博", text: $userSearchQuery)
                        .font(.system(size: 14))
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await performUserSearch() }
                        }
                    if !userSearchQuery.isEmpty {
                        Button("搜索") {
                            Task { await performUserSearch() }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.accentColor)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(AppPalette.surfaceContainer(colorScheme), in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .background(AppPalette.surface(colorScheme))
            }
        }
    }

    // MARK: - Profile Posts Filter Bar (Matches Android 全部 / 原创 Capsule Toggle)

    private var profilePostsFilterBar: some View {
        HStack(spacing: 8) {
            ForEach([false, true], id: \.self) { isOriginal in
                let label = isOriginal ? "原创" : "全部"
                let selected = originalPostsOnly == isOriginal
                Button {
                    if originalPostsOnly != isOriginal {
                        withAnimation(.easeOut(duration: 0.16)) {
                            originalPostsOnly = isOriginal
                        }
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(
                            selected
                                ? theme.accentColor.opacity(0.14)
                                : AppPalette.surfaceContainer(colorScheme),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AppPalette.surface(colorScheme))
    }

    // MARK: - Content Lists & Album Grid

    @ViewBuilder
    private func postsList(
        _ list: [FeedItem],
        emptyText: String,
        isListLoading: Bool = false,
        isListLoadingMore: Bool = false,
        hasMore: Bool = true,
        retryAction: (() -> Void)? = nil
    ) -> some View {
        if isListLoading && list.isEmpty {
            ProgressView()
                .tint(theme.accentColor)
                .padding(.top, 44)
        } else if list.isEmpty {
            VStack(spacing: 12) {
                Text(emptyText)
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                if let retryAction {
                    Button("重新加载", action: retryAction)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(theme.accentColor, in: Capsule())
                }
            }
            .padding(.top, 44)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(list) { item in
                    FeedCardView(
                        item: item,
                        isCurrentUserPost: (isCurrentUser && selectedTab != .likes) || item.authorId == accountStore.activeUid,
                        isExpandingLongText: expandingIds.contains(item.id),
                        onOpenDetail: { tabNavigation.push(.statusDetail($0)) },
                        onOpenProfile: { targetUid in
                            if targetUid != uid { tabNavigation.push(.profile(targetUid)) }
                        },
                        onTapTopic: { coordinator.openTopicSearch($0) },
                        onTapMention: { name in coordinator.openTopicSearch(name) },
                        onExpandLongText: { target in Task { await expandLongText(target) } },
                        onLike: { target in Task { await togglePostLike(target) } },
                        onComment: { tabNavigation.push(.statusDetail($0)) },
                        onLongPressComment: { composeTarget = .comment($0, replyTo: nil) },
                        onRepost: { tabNavigation.push(.statusDetail($0)) },
                        onLongPressRepost: { composeTarget = .repost($0) },
                        onFavorite: { target in Task { await togglePostFavorite(target) } },
                        onDelete: { target in pendingDeleteItem = target },
                        onCopyText: { msg in coordinator.showToast(msg) }
                    )
                    .onAppear {
                        if selectedTab == .posts && !searchExpanded {
                            if originalPostsOnly {
                                if item.id == originalPosts.last?.id {
                                    Task { await loadMoreOriginalPosts() }
                                }
                            } else if item.id == posts.last?.id {
                                Task { await loadMorePosts() }
                            }
                        }
                    }
                }
                if isListLoadingMore {
                    ProgressView()
                        .tint(theme.accentColor)
                        .padding(.vertical, 16)
                } else if selectedTab == .posts && !searchExpanded && !hasMore && !list.isEmpty {
                    Text("已经到底了")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .padding(.vertical, 16)
                }
            }
            .padding(.top, 8)
        }
    }

    private var photosGrid: some View {
        Group {
            if isLoading && photos.isEmpty {
                ProgressView()
                    .tint(theme.accentColor)
                    .padding(.top, 44)
            } else if photos.isEmpty {
                Text("暂无照片")
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .padding(.top, 44)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { idx, image in
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                WeiboRemoteImage(urlString: image.thumbnailUrl, contentMode: .fill)
                            }
                            .clipped()
                            .contentShape(Rectangle())
                            .trackGallerySource(
                                collector: albumBoundsCollector,
                                index: idx,
                                isHidden: coordinator.isGallerySourceHidden(groupId: albumBoundsCollector.groupId, index: idx)
                            )
                            .onTapGesture {
                                coordinator.openGallery(
                                    images: photos,
                                    index: idx,
                                    sourceCollector: albumBoundsCollector
                                )
                            }
                    }
                }
                .padding(3)
            }
        }
    }

    // MARK: - Networking

    private enum ProfileLoadOutcome {
        case success
        case authExpired
        case failed(String)
    }

    @discardableResult
    private func loadProfile(force: Bool) async -> ProfileLoadOutcome {
        guard !uid.isEmpty else { return .failed("刷新失败，请稍后重试") }
        let loadKey = "\(uid)-\(accountStore.sessionEpoch)"
        if !force, loadedSessionKey == loadKey, profile != nil {
            return .success
        }
        let isAccountSwitch = loadedSessionKey != nil && loadedSessionKey != loadKey
        loadedSessionKey = loadKey
        if isAccountSwitch {
            profile = TimelineCacheStore.shared.readProfile(uid: uid)
            posts = []
            postsPage = 1
            postsHasMore = true
            originalPostsOnly = false
            originalPosts = []
            originalPostsPage = 1
            originalPostsLoaded = false
            originalPostsHasMore = true
            originalPostsError = nil
            photos = []
            likedPosts = []
        } else if !force, profile == nil, let cached = TimelineCacheStore.shared.readProfile(uid: uid) {
            profile = cached
        }
        if accountStore.isCurrentSessionInvalidated {
            isLoading = false
            return .authExpired
        }
        isLoading = true
        postsPage = 1
        postsHasMore = true
        async let profileResult: Result<UserProfile, Error> = {
            do {
                return .success(try await holder.client.loadUserProfile(uid: uid))
            } catch {
                return .failure(error)
            }
        }()
        async let timelineResult: Result<TimelinePage, Error> = {
            do {
                return .success(try await holder.client.loadUserTimeline(uid: uid, page: 1, originalOnly: false))
            } catch {
                return .failure(error)
            }
        }()
        let (pResult, tResult) = await (profileResult, timelineResult)
        var anySucceeded = false
        var hitAuthExpired = false
        var firstError: Error?

        switch pResult {
        case .success(let fetchedProfile):
            profile = fetchedProfile
            TimelineCacheStore.shared.writeProfile(fetchedProfile)
            anySucceeded = true
        case .failure(let error):
            if WeiboAuthDetection.isAuthExpiredError(error) {
                hitAuthExpired = true
            } else if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                firstError = firstError ?? error
            }
        }

        switch tResult {
        case .success(let timeline):
            posts = timeline.items.map { $0.normalizedForDisplay() }
            postsHasMore = timeline.nextCursor != nil && !timeline.items.isEmpty
            anySucceeded = true
        case .failure(let error):
            if WeiboAuthDetection.isAuthExpiredError(error) {
                hitAuthExpired = true
            } else if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                firstError = firstError ?? error
            }
        }

        isLoading = false
        if hitAuthExpired {
            accountStore.markCurrentSessionAuthExpired(reason: "profile-load-auth-expired")
            return .authExpired
        }
        if selectedTab == .posts && originalPostsOnly {
            await loadOriginalPosts(refresh: true)
        } else {
            await loadTabIfNeeded(selectedTab, force: force)
        }
        if anySucceeded {
            return .success
        }
        if let firstError {
            return .failed(UserFriendlyMessages.sanitizeError(firstError, fallback: "刷新失败，请稍后重试"))
        }
        return .failed("")
    }

    private func loadMorePosts() async {
        guard !isLoadingMore, !isLoading, postsHasMore else { return }
        isLoadingMore = true
        let nextPage = postsPage + 1
        if let page = try? await holder.client.loadUserTimeline(uid: uid, page: nextPage, originalOnly: false), !page.items.isEmpty {
            let existing = Set(posts.map(\.id))
            let added = page.items.map { $0.normalizedForDisplay() }.filter { !existing.contains($0.id) }
            if !added.isEmpty {
                posts.append(contentsOf: added)
                postsPage = nextPage
                postsHasMore = page.nextCursor != nil
            } else {
                postsHasMore = false
            }
        } else {
            postsHasMore = false
        }
        isLoadingMore = false
    }

    private func loadOriginalPosts(refresh: Bool) async {
        guard !uid.isEmpty else { return }
        if refresh {
            guard !isLoadingOriginalPosts else { return }
            isLoadingOriginalPosts = true
            originalPostsError = nil
            do {
                let page = try await holder.client.loadUserTimeline(uid: uid, page: 1, originalOnly: true)
                let normalized = page.items.filter { !$0.isRepost }.map { $0.normalizedForDisplay() }
                originalPosts = normalized
                originalPostsPage = page.nextCursor.flatMap(Int.init).map { max(1, $0 - 1) } ?? 1
                originalPostsHasMore = page.nextCursor != nil && !normalized.isEmpty
                originalPostsLoaded = true
            } catch {
                if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                    originalPostsError = UserFriendlyMessages.sanitizeError(error, fallback: "加载原创微博失败")
                }
            }
            isLoadingOriginalPosts = false
        } else {
            await loadMoreOriginalPosts()
        }
    }

    private func loadMoreOriginalPosts() async {
        guard !uid.isEmpty, !isLoadingMoreOriginalPosts, !isLoadingOriginalPosts, originalPostsHasMore else { return }
        isLoadingMoreOriginalPosts = true
        let nextPage = originalPostsPage + 1
        if let page = try? await holder.client.loadUserTimeline(uid: uid, page: nextPage, originalOnly: true) {
            let existing = Set(originalPosts.map(\.id))
            let added = page.items
                .filter { !$0.isRepost }
                .map { $0.normalizedForDisplay() }
                .filter { !existing.contains($0.id) }
            if !added.isEmpty {
                originalPosts.append(contentsOf: added)
                originalPostsPage = page.nextCursor.flatMap(Int.init).map { max(nextPage, $0 - 1) } ?? nextPage
                originalPostsHasMore = page.nextCursor != nil
            } else {
                originalPostsHasMore = false
            }
        } else {
            originalPostsHasMore = false
        }
        isLoadingMoreOriginalPosts = false
    }

    private func loadTabIfNeeded(_ tab: ProfileTab, force: Bool = false) async {
        guard !uid.isEmpty else { return }
        switch tab {
        case .photos where force || photos.isEmpty:
            isLoading = true
            if let loaded = try? await holder.client.loadImageWall(uid: uid) {
                photos = loaded
            }
            isLoading = false
        case .likes where force || likedPosts.isEmpty:
            isLoading = true
            if let loaded = try? await holder.client.loadUserLiked(uid: uid, page: 1) {
                likedPosts = loaded.items.map { $0.normalizedForDisplay() }
            }
            isLoading = false
        default:
            break
        }
    }

    private func performUserSearch() async {
        let trimmed = userSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchingUserPosts = true
        userSearchResults = ((try? await holder.client.searchUserPosts(uid: uid, query: trimmed, page: 1))?.items ?? []).map { $0.normalizedForDisplay() }
        isSearchingUserPosts = false
    }

    private func expandLongText(_ target: FeedItem) async {
        guard !expandingIds.contains(target.id) else { return }
        expandingIds.insert(target.id)
        defer { expandingIds.remove(target.id) }
        if let full = try? await holder.client.expandLongText(statusId: target.statusId) {
            if let idx = posts.firstIndex(where: { $0.id == target.id }) {
                posts[idx] = posts[idx].updatingText(full, isLongText: false, requiresFetch: false)
            }
            if let idx = originalPosts.firstIndex(where: { $0.id == target.id }) {
                originalPosts[idx] = originalPosts[idx].updatingText(full, isLongText: false, requiresFetch: false)
            }
            if let idx = likedPosts.firstIndex(where: { $0.id == target.id }) {
                likedPosts[idx] = likedPosts[idx].updatingText(full, isLongText: false, requiresFetch: false)
            }
            if let idx = userSearchResults.firstIndex(where: { $0.id == target.id }) {
                userSearchResults[idx] = userSearchResults[idx].updatingText(full, isLongText: false, requiresFetch: false)
            }
        }
    }

    private func toggleFollow(_ current: UserProfile) async {
        followLoading = true
        let next = !current.following
        profile?.following = next
        do {
            try await holder.client.setFollow(uid: current.id, follow: next)
            coordinator.showToast(next ? "已关注" : "已取消关注")
        } catch {
            profile?.following = !next
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "操作失败"))
        }
        followLoading = false
    }

    private func applyLikeUpdate(id: String, liked: Bool, delta: Int) {
        if let idx = posts.firstIndex(where: { $0.id == id }) {
            posts[idx].liked = liked
            posts[idx].likesCount = WeiboJsonParser.bumpDisplayCount(posts[idx].likesCount, delta: delta)
        }
        if let idx = originalPosts.firstIndex(where: { $0.id == id }) {
            originalPosts[idx].liked = liked
            originalPosts[idx].likesCount = WeiboJsonParser.bumpDisplayCount(originalPosts[idx].likesCount, delta: delta)
        }
        if let idx = likedPosts.firstIndex(where: { $0.id == id }) {
            likedPosts[idx].liked = liked
            likedPosts[idx].likesCount = WeiboJsonParser.bumpDisplayCount(likedPosts[idx].likesCount, delta: delta)
        }
        if let idx = userSearchResults.firstIndex(where: { $0.id == id }) {
            userSearchResults[idx].liked = liked
            userSearchResults[idx].likesCount = WeiboJsonParser.bumpDisplayCount(userSearchResults[idx].likesCount, delta: delta)
        }
    }

    private func togglePostLike(_ item: FeedItem) async {
        let next = !item.liked
        applyLikeUpdate(id: item.id, liked: next, delta: next ? 1 : -1)
        do {
            try await holder.client.setLike(item: item, like: next)
        } catch {
            applyLikeUpdate(id: item.id, liked: !next, delta: next ? -1 : 1)
        }
    }

    private func applyFavoriteUpdate(id: String, favorited: Bool) {
        if let idx = posts.firstIndex(where: { $0.id == id }) {
            posts[idx].favorited = favorited
        }
        if let idx = originalPosts.firstIndex(where: { $0.id == id }) {
            originalPosts[idx].favorited = favorited
        }
        if let idx = likedPosts.firstIndex(where: { $0.id == id }) {
            likedPosts[idx].favorited = favorited
        }
        if let idx = userSearchResults.firstIndex(where: { $0.id == id }) {
            userSearchResults[idx].favorited = favorited
        }
    }

    private func togglePostFavorite(_ item: FeedItem) async {
        let next = !item.favorited
        applyFavoriteUpdate(id: item.id, favorited: next)
        do {
            try await holder.client.setFavorite(item: item, favorite: next)
            coordinator.showToast(next ? "已收藏" : "已取消收藏")
        } catch {
            applyFavoriteUpdate(id: item.id, favorited: !next)
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "操作失败"))
        }
    }

    private func deleteStatus(_ target: FeedItem) async {
        let deleteId = (!target.id.isEmpty && target.id != "0") ? target.id : target.statusId
        guard !deleteId.isEmpty else { return }
        do {
            try await holder.client.deleteStatus(statusId: deleteId)
            InlineVideoPlaybackManager.shared.stopAll()
            let matchesDeleted: (FeedItem) -> Bool = { candidate in
                candidate.id == target.id || (!target.statusId.isEmpty && candidate.statusId == target.statusId)
            }
            withAnimation(.easeOut(duration: 0.2)) {
                posts.removeAll(where: matchesDeleted)
                originalPosts.removeAll(where: matchesDeleted)
                likedPosts.removeAll(where: matchesDeleted)
                userSearchResults.removeAll(where: matchesDeleted)
            }
            coordinator.homeRefreshTrigger += 1
            coordinator.showToast("已删除微博")
            triggerCancellationSafeProfileRefresh(showPullSpinner: false, showFeedback: false)
        } catch {
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "删除失败，请稍后重试"))
        }
    }
}

// MARK: - Follow / Fans List Subpage

struct FollowFansListView: View {
    let uid: String
    let initialFollowers: Bool
    let screenName: String

    @Environment(\.tabNavigation) private var tabNavigation
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var showFollowers: Bool
    @State private var users: [SearchUserItem] = []
    @State private var isLoading = false

    init(uid: String, initialFollowers: Bool, screenName: String) {
        self.uid = uid
        self.initialFollowers = initialFollowers
        self.screenName = screenName
        _showFollowers = State(initialValue: initialFollowers)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    tabNavigation.pop()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                        .frame(width: 32, height: 34)
                }
                .buttonStyle(.plain)

                HStack(spacing: 24) {
                    tabBtn("关注", active: !showFollowers) { showFollowers = false }
                    tabBtn("粉丝", active: showFollowers) { showFollowers = true }
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(AppPalette.surface(colorScheme))

            Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))

            ScrollView {
                LazyVStack(spacing: 0) {
                    if isLoading && users.isEmpty {
                        ProgressView()
                            .tint(theme.accentColor)
                            .padding(.top, 48)
                    } else if users.isEmpty {
                        Text("暂无用户")
                            .font(.system(size: 14))
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                            .padding(.top, 48)
                    } else {
                        ForEach(users) { user in
                            Button {
                                tabNavigation.push(.profile(user.id))
                            } label: {
                                HStack(spacing: 12) {
                                    WeiboAvatarView(urlString: user.avatarUrl, size: 42, verification: user.verification)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(user.screenName)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(AppPalette.primaryText(colorScheme))
                                        if !user.description.isEmpty {
                                            Text(user.description)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .background(AppPalette.surface(colorScheme))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(AppPalette.divider(colorScheme).opacity(0.35))
                        }
                    }
                }
            }
            .background(AppPalette.background(colorScheme))
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: showFollowers) {
            isLoading = true
            users = (try? await holder.client.loadFriends(uid: uid, followers: showFollowers, page: 1))?.users ?? []
            isLoading = false
        }
    }

    private func tabBtn(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                Capsule()
                    .fill(active ? theme.accentColor : .clear)
                    .frame(width: 24, height: 3)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct ProfileScrollPullOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
