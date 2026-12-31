import SwiftUI

struct HomeTimelineView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var items: [FeedItem] = []
    @State private var backgroundedAt: Date?
    @State private var lastResumeRefreshAt: Date = .distantPast
    @State private var nextCursor: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var expandingIds: Set<String> = []
    @State private var loadedChannelKey: String?
    @State private var refreshedChannelsInSession: Set<String> = []
    @State private var refreshGeneration: Int = 0
    @State private var activeRefreshTask: Task<Void, Never>?

    @State private var visibleIndex: Int = 1
    @State private var showPositionPill = false
    @State private var hidePillTask: Task<Void, Never>?

    @State private var navPath: [AppRoute] = []
    @State private var composeTarget: ComposeMode?
    @State private var pendingDeleteItem: FeedItem?

    private var navActions: TabNavigationActions {
        TabNavigationActions(
            push: { route in
                InlineVideoPlaybackManager.shared.stopAll()
                navPath.append(route)
            },
            pop: {
                InlineVideoPlaybackManager.shared.stopAll()
                if !navPath.isEmpty {
                    navPath.removeLast()
                }
            },
            popToRoot: {
                InlineVideoPlaybackManager.shared.stopAll()
                navPath.removeAll()
            }
        )
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            ZStack {
                AppPalette.background(colorScheme).ignoresSafeArea()

                if !accountStore.isLoggedIn && !(accountStore.isCurrentSessionInvalidated && !items.isEmpty) {
                    let isAuthExpired = accountStore.isCurrentSessionInvalidated && accountStore.activeAccount != nil
                    BrandLoginPrompt(
                        title: isAuthExpired ? "微博授权已失效" : "登录微博",
                        subtitle: isAuthExpired
                            ? "当前账号的登录凭证已过期，重新登录后即可恢复浏览与互动"
                            : "登录后即可浏览关注动态、自定义分组与完整互动功能",
                        actionLabel: isAuthExpired ? "重新登录" : "立即登录"
                    ) {
                        if isAuthExpired {
                            coordinator.openRelogin()
                        } else {
                            coordinator.openLogin(addingSecondary: false)
                        }
                    }
                } else {
                    feedScrollView
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .enableNativeSwipeBack()
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteDestinationView(route: route)
            }
            .sheet(item: $composeTarget) { mode in
                ComposeView(mode: mode) {
                    coordinator.showToast("发送成功")
                    Task { await runCancellationSafeRefresh(showToast: false) }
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
            .task(id: "\(coordinator.timelineSelection.cacheKey)-\(accountStore.activeUid ?? "")-\(accountStore.sessionEpoch)") {
                await loadChannelFromCacheThenRefresh()
            }
            .onChange(of: coordinator.homeRefreshTrigger) { _, _ in
                Task { await runCancellationSafeRefresh(showToast: false) }
            }
        }
        .environment(\.tabNavigation, navActions)
        .onChange(of: navPath.count) { _, newCount in
            coordinator.setNavigationDepth(newCount, for: .home)
        }
        .onChange(of: accountStore.sessionEpoch) { _, _ in
            navPath = []
            items = []
            nextCursor = nil
            refreshedChannelsInSession = []
            loadedChannelKey = nil
            activeRefreshTask?.cancel()
            activeRefreshTask = nil
            coordinator.setNavigationDepth(0, for: .home)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                backgroundedAt = Date()
            case .active:
                guard let leftAt = backgroundedAt else { return }
                backgroundedAt = nil
                let now = Date()
                let isHomeForeground = accountStore.isLoggedIn
                    && coordinator.selectedTab == .home
                    && navPath.isEmpty
                    && !coordinator.showLoginSheet
                    && coordinator.galleryPresentation == nil
                    && coordinator.videoPresentation == nil
                    && !isLoading
                if isHomeForeground,
                   now.timeIntervalSince(leftAt) >= 30,
                   now.timeIntervalSince(lastResumeRefreshAt) >= 30 {
                    lastResumeRefreshAt = now
                    Task { await runCancellationSafeRefresh(showToast: false) }
                }
            default:
                break
            }
        }
    }

    private var feedScrollView: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .trailing) {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        Color.clear
                            .frame(height: 1)
                            .id("feed_top_anchor")

                        // When no cache exists yet and loading is running, keep clean blank canvas
                        // with only a native top spinner — never flash "暂无动态".
                        if items.isEmpty && isLoading {
                            ProgressView()
                                .tint(theme.accentColor)
                                .padding(.top, 28)
                                .frame(maxWidth: .infinity)
                        } else if items.isEmpty {
                            VStack(spacing: 12) {
                                Text("暂无内容")
                                    .font(.system(size: 14))
                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                Button("重新加载") {
                                    Task { await runCancellationSafeRefresh(showToast: true) }
                                }
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(theme.accentColor, in: Capsule())
                            }
                            .padding(.top, 64)
                            .frame(maxWidth: .infinity)
                        } else {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                FeedCardView(
                                    item: item,
                                    isCurrentUserPost: item.authorId == accountStore.activeUid,
                                    isExpandingLongText: expandingIds.contains(item.id),
                                    onOpenDetail: {
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.statusDetail($0))
                                    },
                                    onOpenProfile: {
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.profile($0))
                                    },
                                    onTapTopic: { coordinator.openTopicSearch($0) },
                                    onTapMention: { name in coordinator.openTopicSearch(name) },
                                    onExpandLongText: { target in Task { await expandLongText(target) } },
                                    onLike: { target in Task { await toggleLike(target) } },
                                    onComment: { target in
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.statusDetail(target))
                                    },
                                    onLongPressComment: { target in composeTarget = .comment(target, replyTo: nil) },
                                    onRepost: { target in
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.statusDetail(target))
                                    },
                                    onLongPressRepost: { target in composeTarget = .repost(target) },
                                    onFavorite: { target in Task { await toggleFavorite(target) } },
                                    onDelete: { target in pendingDeleteItem = target },
                                    onCopyText: { msg in coordinator.showToast(msg) }
                                )
                                .onAppear {
                                    handleItemAppear(index: index, item: item)
                                }
                            }

                            if isLoadingMore {
                                ProgressView()
                                    .tint(theme.accentColor)
                                    .padding(.vertical, 18)
                            }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 92)
                }
                .background(AppPalette.background(colorScheme))
                .refreshable {
                    await runCancellationSafeRefresh(showToast: true)
                    if theme.refreshReturnToTop {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("feed_top_anchor", anchor: .top)
                        }
                    }
                }
                .onChange(of: coordinator.homeScrollToTopTrigger) { _, _ in
                    if visibleIndex <= 2 && !isLoading {
                        Task { await runCancellationSafeRefresh(showToast: true) }
                    } else {
                        withAnimation(.easeOut(duration: 0.28)) {
                            proxy.scrollTo("feed_top_anchor", anchor: .top)
                        }
                    }
                }

                // Original right-edge floating FeedPositionIndicator capsule
                if theme.showFeedPositionIndicator && showPositionPill && items.count > 4 {
                    FeedPositionPill(index: visibleIndex)
                        .padding(.bottom, 100)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    private func handleItemAppear(index: Int, item: FeedItem) {
        let nextIndex = index + 1
        if theme.autoHideTabBar {
            if nextIndex > visibleIndex + 1 && nextIndex > 2 {
                withAnimation(.easeOut(duration: 0.2)) {
                    coordinator.isTabBarHiddenByScroll = true
                }
            } else if nextIndex < visibleIndex {
                withAnimation(.easeOut(duration: 0.2)) {
                    coordinator.isTabBarHiddenByScroll = false
                }
            }
        } else if coordinator.isTabBarHiddenByScroll {
            coordinator.isTabBarHiddenByScroll = false
        }

        if nextIndex != visibleIndex {
            visibleIndex = nextIndex
            if theme.showFeedPositionIndicator && nextIndex > 1 {
                withAnimation(.easeOut(duration: 0.16)) {
                    showPositionPill = true
                }
                hidePillTask?.cancel()
                hidePillTask = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        withAnimation(.easeIn(duration: 0.22)) {
                            showPositionPill = false
                        }
                    }
                }
            }
        }

        if index >= max(0, items.count - 3) {
            Task { await loadMore() }
        }
    }

    private func loadChannelFromCacheThenRefresh() async {
        if accountStore.isCurrentSessionInvalidated {
            isLoading = false
            return
        }
        guard accountStore.isLoggedIn, let uid = accountStore.activeUid else {
            loadedChannelKey = nil
            items = []
            nextCursor = nil
            isLoading = false
            return
        }
        let selection = coordinator.timelineSelection
        let channelKey = "\(selection.cacheKey)-\(uid)-\(accountStore.sessionEpoch)"
        if loadedChannelKey == channelKey && !items.isEmpty {
            if !refreshedChannelsInSession.contains(channelKey) && !isLoading {
                await runCancellationSafeRefresh(showToast: false)
            }
            return
        }
        loadedChannelKey = channelKey
        visibleIndex = 1
        if let cached = TimelineCacheStore.shared.read(uid: uid, selection: selection), !cached.items.isEmpty {
            items = cached.items
            nextCursor = cached.nextCursor
            isLoading = false
            // Refresh custom groups silently, AND fetch fresh timeline once per session
            // so cached channels like 最新微博 / 原创 always pull new posts automatically.
            Task { await coordinator.refreshGroupsIfNeeded(client: holder.client, uid: uid) }
            if !refreshedChannelsInSession.contains(channelKey) {
                await runCancellationSafeRefresh(showToast: false)
            }
            return
        }
        // No cache for this channel: keep canvas clean and show top loading spinner immediately
        items = []
        nextCursor = nil
        await runCancellationSafeRefresh(showToast: false)
        Task { await coordinator.refreshGroupsIfNeeded(client: holder.client, uid: uid) }
    }

    /// Wraps refresh in an unstructured task so SwiftUI's `.refreshable` gesture cancellation
    /// (e.g. slight scroll movement on release) does not abort an in-flight timeline fetch.
    private func runCancellationSafeRefresh(showToast: Bool) async {
        activeRefreshTask?.cancel()
        refreshGeneration += 1
        let gen = refreshGeneration
        let task = Task { @MainActor in
            await refresh(showToast: showToast, generation: gen)
        }
        activeRefreshTask = task
        await task.value
    }

    private func isChronologicalSelection(_ selection: TimelineSelection) -> Bool {
        switch selection {
        case .customGroup:
            return true
        case .builtIn(let kind):
            switch kind {
            case .following, .original, .friendsCircle, .specialFollowing:
                return true
            case .hot, .favorites, .liked:
                return false
            }
        }
    }

    private func mergeRefreshedItems(existing: [FeedItem], incoming: [FeedItem], chronological: Bool) -> [FeedItem] {
        guard !existing.isEmpty else { return incoming }
        guard !incoming.isEmpty else { return existing }

        // Preserve any already-expanded long-text body when refreshing the same status
        var existingById: [String: FeedItem] = [:]
        var existingByStatusId: [String: FeedItem] = [:]
        existingById.reserveCapacity(existing.count)
        existingByStatusId.reserveCapacity(existing.count)
        for old in existing {
            existingById[old.id] = old
            if !old.statusId.isEmpty {
                existingByStatusId[old.statusId] = old
            }
        }

        let upgradedIncoming: [FeedItem] = incoming.map { fresh in
            let matchedOld = existingById[fresh.id] ?? (!fresh.statusId.isEmpty ? existingByStatusId[fresh.statusId] : nil)
            if let old = matchedOld,
               (fresh.requiresLongTextFetch || fresh.isLongText),
               !old.requiresLongTextFetch, !old.isLongText, !old.text.isEmpty,
               fresh.editCount <= old.editCount {
                return fresh.updatingText(old.text, isLongText: false, requiresFetch: false)
            }
            return fresh
        }

        // For non-chronological feeds (Hot / Favorites / Liked), replace with the refreshed first page
        // so deleted / unfavorited / unliked items never linger behind.
        if !chronological {
            var seen: Set<String> = []
            return upgradedIncoming.filter { seen.insert($0.id).inserted }
        }

        var incomingIds: Set<String> = []
        var incomingStatusIds: Set<String> = []
        var incomingOldestKey: Int64?
        for item in upgradedIncoming {
            incomingIds.insert(item.id)
            if !item.statusId.isEmpty {
                incomingStatusIds.insert(item.statusId)
            }
            if !item.isPinned {
                let key = TimeUtils.feedItemSortKey(item)
                if key > 0 {
                    incomingOldestKey = incomingOldestKey.map { min($0, key) } ?? key
                }
            }
        }

        let lastOverlappingExistingIndex = existing.lastIndex { old in
            incomingIds.contains(old.id) || (!old.statusId.isEmpty && incomingStatusIds.contains(old.statusId))
        }

        var seen: Set<String> = []
        var seenStatusIds: Set<String> = []
        var merged: [FeedItem] = []
        merged.reserveCapacity(upgradedIncoming.count + existing.count)

        for item in upgradedIncoming {
            let insertedId = seen.insert(item.id).inserted
            let insertedStatus = item.statusId.isEmpty || seenStatusIds.insert(item.statusId).inserted
            if insertedId && insertedStatus {
                merged.append(item)
            }
        }

        // Keep only older paginated history strictly below the refreshed window; drop posts that
        // fell within the refreshed window (or old pins) yet disappeared from the server response.
        for (idx, old) in existing.enumerated() {
            if seen.contains(old.id) || (!old.statusId.isEmpty && seenStatusIds.contains(old.statusId)) {
                continue
            }
            if old.isPinned {
                continue
            }
            let oldKey = TimeUtils.feedItemSortKey(old)
            if let floorKey = incomingOldestKey, oldKey > 0 {
                guard oldKey < floorKey else { continue }
            } else if let overlapIdx = lastOverlappingExistingIndex {
                guard idx > overlapIdx else { continue }
            }
            if seen.insert(old.id).inserted {
                if !old.statusId.isEmpty { seenStatusIds.insert(old.statusId) }
                merged.append(old)
            }
        }

        merged = TimeUtils.sortFeedTimelineItems(merged)
        // Keep memory bounded while retaining reasonable history across refreshes
        if merged.count > 160 {
            merged = Array(merged.prefix(160))
        }
        return merged
    }

    private func refresh(showToast: Bool, generation: Int? = nil) async {
        if accountStore.isCurrentSessionInvalidated {
            accountStore.markCurrentSessionAuthExpired(reason: "home-refresh-invalidated")
            if showToast && !coordinator.showAuthExpiredAlert {
                coordinator.showToast("登录状态已失效，请重新登录", allowWhenSignedOut: true)
            }
            isLoading = false
            return
        }
        guard accountStore.isLoggedIn, let uid = accountStore.activeUid else { return }
        let selection = coordinator.timelineSelection
        let channelKey = "\(selection.cacheKey)-\(uid)-\(accountStore.sessionEpoch)"
        let expectedGen = generation ?? {
            refreshGeneration += 1
            return refreshGeneration
        }()
        isLoading = true
        do {
            let oldItems = items
            let oldIds = Set(oldItems.map(\.id))
            let page = try await holder.client.loadTimeline(selection: selection, cursor: nil)
            guard coordinator.timelineSelection == selection, expectedGen == refreshGeneration else {
                if expectedGen == refreshGeneration { isLoading = false }
                return
            }
            let chronological = isChronologicalSelection(selection)
            let normalized = page.items.map { $0.normalizedForDisplay() }
            let incoming = chronological ? TimeUtils.sortFeedTimelineItems(normalized) : normalized

            if !incoming.isEmpty {
                let newCount = incoming.filter { !oldIds.contains($0.id) }.count
                let mergedItems = mergeRefreshedItems(existing: oldItems, incoming: incoming, chronological: chronological)
                items = mergedItems
                if let fetchedCursor = page.nextCursor, !fetchedCursor.isEmpty {
                    nextCursor = fetchedCursor
                } else if nextCursor == nil {
                    nextCursor = mergedItems.last?.id
                }
                refreshedChannelsInSession.insert(channelKey)
                let cachePage = TimelinePage(items: Array(mergedItems.prefix(60)), nextCursor: nextCursor)
                TimelineCacheStore.shared.write(cachePage, uid: uid, selection: selection)
                if showToast {
                    coordinator.showToast(newCount > 0 ? "更新了 \(newCount) 条新微博" : "已是最新内容")
                }
            } else {
                // Never pretend an empty server response means "已是最新内容" when stale items are on screen
                if oldItems.isEmpty {
                    items = []
                    nextCursor = nil
                }
                if showToast {
                    coordinator.showToast("未获取到新微博，请稍后重试")
                }
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                if expectedGen == refreshGeneration { isLoading = false }
                return
            }
            if WeiboAuthDetection.isAuthExpiredError(error) {
                accountStore.markCurrentSessionAuthExpired(reason: "home-refresh-auth-expired")
                if !coordinator.showAuthExpiredAlert && showToast {
                    coordinator.showToast("登录状态已失效，请重新登录", allowWhenSignedOut: true)
                }
            } else {
                let msg = UserFriendlyMessages.sanitizeError(error, fallback: "刷新失败，请稍后重试")
                if !msg.isEmpty {
                    coordinator.showToast(msg, isLoggedIn: accountStore.isLoggedIn)
                }
            }
        }
        if expectedGen == refreshGeneration {
            isLoading = false
        }
    }

    private func loadMore() async {
        if accountStore.isCurrentSessionInvalidated { return }
        guard accountStore.isLoggedIn, !isLoadingMore, !isLoading, let cursor = nextCursor else { return }
        let selection = coordinator.timelineSelection
        isLoadingMore = true
        do {
            let page = try await holder.client.loadTimeline(selection: selection, cursor: cursor)
            guard coordinator.timelineSelection == selection else {
                isLoadingMore = false
                return
            }
            let existing = Set(items.map(\.id))
            let appended = page.items
                .map { $0.normalizedForDisplay() }
                .filter { !existing.contains($0.id) }
            items.append(contentsOf: appended)
            nextCursor = appended.isEmpty ? nil : page.nextCursor
        } catch {
            if WeiboAuthDetection.isAuthExpiredError(error) {
                accountStore.markCurrentSessionAuthExpired(reason: "home-loadmore-auth-expired")
                if !coordinator.showAuthExpiredAlert {
                    coordinator.showToast("登录状态已失效，请重新登录", allowWhenSignedOut: true)
                }
            }
            // Preserve existing timeline on pagination errors
        }
        isLoadingMore = false
    }

    private func expandLongText(_ target: FeedItem) async {
        guard !expandingIds.contains(target.id) else { return }
        expandingIds.insert(target.id)
        defer { expandingIds.remove(target.id) }
        do {
            if let full = try await holder.client.expandLongText(statusId: target.statusId),
               let idx = items.firstIndex(where: { $0.id == target.id }) {
                items[idx] = items[idx].updatingText(full, isLongText: false, requiresFetch: false)
            }
        } catch {
            if WeiboAuthDetection.isAuthExpiredError(error) {
                accountStore.markCurrentSessionAuthExpired(reason: "home-longtext-auth-expired")
            }
        }
    }

    private func toggleLike(_ item: FeedItem) async {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let targetLike = !items[idx].liked
        items[idx].liked = targetLike
        items[idx].likesCount = WeiboJsonParser.bumpDisplayCount(items[idx].likesCount, delta: targetLike ? 1 : -1)
        do {
            try await holder.client.setLike(item: item, like: targetLike)
        } catch {
            items[idx].liked = !targetLike
            items[idx].likesCount = WeiboJsonParser.bumpDisplayCount(items[idx].likesCount, delta: targetLike ? -1 : 1)
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "点赞失败"))
        }
    }

    private func toggleFavorite(_ item: FeedItem) async {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let nextFav = !items[idx].favorited
        items[idx].favorited = nextFav
        do {
            try await holder.client.setFavorite(item: item, favorite: nextFav)
            coordinator.showToast(nextFav ? "已收藏" : "已取消收藏")
        } catch {
            items[idx].favorited = !nextFav
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "操作失败"))
        }
    }

    private func deleteStatus(_ item: FeedItem) async {
        let deleteId = (!item.id.isEmpty && item.id != "0") ? item.id : item.statusId
        guard !deleteId.isEmpty else { return }
        do {
            try await holder.client.deleteStatus(statusId: deleteId)
            InlineVideoPlaybackManager.shared.stopAll()
            items.removeAll { $0.id == item.id || (!item.statusId.isEmpty && $0.statusId == item.statusId) }
            coordinator.profileRefreshTrigger += 1
            coordinator.showToast("已删除微博")
        } catch {
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "删除失败"))
        }
    }
}

// MARK: - Original Right-Edge Floating Feed Position Indicator Pill

private struct FeedPositionPill: View {
    let index: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 3) {
            Text("\(index)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 20)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(
                    (colorScheme == .dark ? Color(hex: 0x5A5A60) : Color(hex: 0xAEAEB4)).opacity(0.92),
                    in: Capsule()
                )

            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill((colorScheme == .dark ? Color(hex: 0x5A5A60) : Color(hex: 0xAEAEB4)).opacity(0.92))
                .frame(width: 4, height: 28)
        }
        .padding(.trailing, 2)
    }
}
