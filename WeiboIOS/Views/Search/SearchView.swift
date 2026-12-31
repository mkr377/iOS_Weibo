import SwiftUI

struct SearchView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var query = ""
    @State private var activeQuery: String?
    @State private var searchMode: SearchMode = .weibo
    @State private var weiboSort: SearchWeiboSort = .comprehensive

    @State private var hotBoardTab: Int = 0 // 0 = 热搜, 1 = 我的
    @State private var hotItems: [HotSearchItem] = []
    @State private var personalHotItems: [HotSearchItem] = []
    @State private var isLoadingHot = false
    @State private var isLoadingPersonalHot = false

    @State private var history: [SearchHistoryEntry] = SearchHistoryStore.shared.read()
    @State private var suggest = SearchSuggestResult(hotQueries: [], users: [])
    @State private var isSuggestVisible = false

    @State private var resultPosts: [FeedItem] = []
    @State private var resultUsers: [SearchUserItem] = []
    @State private var resultNextPage: Int? = 1
    @State private var isSearching = false
    @State private var isLoadingMore = false

    @State private var navPath: [AppRoute] = []
    @State private var pendingDeleteItem: FeedItem?
    @FocusState private var isFieldFocused: Bool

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
            ZStack(alignment: .bottom) {
                AppPalette.background(colorScheme).ignoresSafeArea()

                if !accountStore.isLoggedIn {
                    BrandLoginPrompt(
                        title: "登录探索更多",
                        subtitle: "登录后即可查看微博热搜榜与搜索动态、话题和用户"
                    ) {
                        coordinator.openLogin(addingSecondary: false)
                    }
                } else {
                    if let activeQuery {
                        searchResultsContent(activeQuery: activeQuery)
                    } else {
                        hotSearchLandingContent
                    }

                    // Bottom floating frosted search bar + upward suggestion popover
                    VStack(spacing: 8) {
                        if isSuggestVisible && (!suggest.users.isEmpty || !suggest.hotQueries.isEmpty) {
                            suggestionOverlayPanel
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        floatingSearchCapsule
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, isFieldFocused ? 10 : 82)
                    .animation(.easeOut(duration: 0.2), value: isFieldFocused)
                    .animation(.easeOut(duration: 0.18), value: isSuggestVisible)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .enableNativeSwipeBack()
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteDestinationView(route: route)
            }
            .task(id: "\(accountStore.activeUid ?? "")-\(accountStore.sessionEpoch)") {
                if accountStore.isLoggedIn && hotItems.isEmpty {
                    await loadHot(personal: false)
                }
            }
            .onChange(of: coordinator.pendingSearchTopic) { _, newTopic in
                guard let newTopic, !newTopic.isEmpty else { return }
                query = newTopic
                searchMode = .weibo
                coordinator.pendingSearchTopic = nil
                Task { await submitSearch() }
            }
            .onAppear {
                if let pending = coordinator.pendingSearchTopic, !pending.isEmpty {
                    query = pending
                    searchMode = .weibo
                    coordinator.pendingSearchTopic = nil
                    Task { await submitSearch() }
                }
            }
        }
        .environment(\.tabNavigation, navActions)
        .onChange(of: navPath.count) { _, newCount in
            coordinator.setNavigationDepth(newCount, for: .search)
        }
        .onChange(of: accountStore.sessionEpoch) { _, _ in
            navPath = []
            coordinator.setNavigationDepth(0, for: .search)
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

    // MARK: - Landing Page: Search History + Hot Boards ("热搜" / "我的")

    private var hotSearchLandingContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !history.isEmpty {
                    historySection
                }

                // Dual Board Tab Header ("热搜" / "我的")
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 28) {
                        boardTabTitle("热搜", index: 0)
                        boardTabTitle("我的", index: 1)
                        Spacer()
                    }

                    let currentItems = hotBoardTab == 0 ? hotItems : personalHotItems
                    let loadingNow = hotBoardTab == 0 ? isLoadingHot : isLoadingPersonalHot

                    if loadingNow && currentItems.isEmpty {
                        ProgressView()
                            .tint(theme.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if currentItems.isEmpty {
                        Text(hotBoardTab == 0 ? "暂无热搜" : "暂无我的热搜")
                            .font(.system(size: 14))
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(currentItems.enumerated()), id: \.element.id) { idx, item in
                                hotSearchRow(rank: idx + 1, item: item)
                                if idx < currentItems.count - 1 {
                                    Divider().overlay(AppPalette.divider(colorScheme).opacity(0.35))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 148)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await loadHot(personal: hotBoardTab == 1)
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("搜索历史")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                Spacer()
                Button("清除") {
                    history = SearchHistoryStore.shared.clear()
                }
                .font(.system(size: 13.5))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(history) { entry in
                        Button {
                            if let uid = entry.userId {
                                navPath.append(.profile(uid))
                            } else {
                                query = entry.label
                                Task { await submitSearch() }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if let avatar = entry.avatarUrl {
                                    WeiboAvatarView(urlString: avatar, size: 18)
                                }
                                Text(entry.label)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(AppPalette.surface(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                history = SearchHistoryStore.shared.remove(key: entry.key)
                            } label: {
                                Label("删除这条记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func boardTabTitle(_ title: String, index: Int) -> some View {
        let selected = hotBoardTab == index
        return Button {
            withAnimation(.easeOut(duration: 0.2)) {
                hotBoardTab = index
            }
            if index == 1 && personalHotItems.isEmpty {
                Task { await loadHot(personal: true) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(selected ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                Capsule()
                    .fill(selected ? theme.accentColor : .clear)
                    .frame(width: 32, height: 3)
            }
        }
        .buttonStyle(.plain)
    }

    private func hotSearchRow(rank: Int, item: HotSearchItem) -> some View {
        let rankColor: Color = {
            switch rank {
            case 1: return Color(hex: 0xFF6B00)
            case 2: return Color(hex: 0xFFA726)
            case 3: return Color(hex: 0x6CB4EE)
            default: return AppPalette.secondaryText(colorScheme)
            }
        }()
        let cleanWord = item.word.trimmingCharacters(in: CharacterSet(charactersIn: "#"))

        return Button {
            query = cleanWord
            searchMode = .weibo
            Task { await submitSearch() }
        } label: {
            HStack(spacing: 10) {
                Text("\(rank)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(rankColor)
                    .frame(width: 22, alignment: .center)

                Text(cleanWord)
                    .font(.system(size: 15.5))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .lineLimit(1)

                Spacer()

                if !item.label.isEmpty {
                    Text(item.label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 16, minHeight: 16)
                        .padding(.horizontal, item.label.count > 1 ? 4 : 0)
                        .background(badgeColor(item.label), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Search Results Content

    private func searchResultsContent(activeQuery: String) -> some View {
        VStack(spacing: 0) {
            // Minimal inline result header with back trigger
            HStack(spacing: 10) {
                Button {
                    clearSearch()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                        .frame(width: 30, height: 32)
                }
                .buttonStyle(.plain)

                Text(activeQuery)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .lineLimit(1)

                Spacer()

                Text(searchMode == .weibo ? weiboSort.label : "用户")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(theme.accentColor.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(AppPalette.surface(colorScheme))

            ScrollView {
                LazyVStack(spacing: searchMode == .weibo ? 8 : 0) {
                    if isSearching && resultPosts.isEmpty && resultUsers.isEmpty {
                        ProgressView()
                            .tint(theme.accentColor)
                            .padding(.top, 48)
                    } else if searchMode == .user {
                        if resultUsers.isEmpty {
                            Text("未找到相关用户")
                                .font(.system(size: 14))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                .padding(.top, 60)
                        } else {
                            ForEach(resultUsers) { user in
                                Button {
                                    history = SearchHistoryStore.shared.touchUser(user)
                                    navPath.append(.profile(user.id))
                                } label: {
                                    HStack(spacing: 12) {
                                        WeiboAvatarView(
                                            urlString: user.avatarUrl,
                                            size: 44,
                                            verification: user.verification
                                        )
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
                                            if !user.followersCount.isEmpty {
                                                Text("粉丝 \(user.followersCount)")
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .background(AppPalette.surface(colorScheme))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider().overlay(AppPalette.divider(colorScheme).opacity(0.35))
                            }
                        }
                    } else {
                        if resultPosts.isEmpty {
                            Text("未找到相关微博")
                                .font(.system(size: 14))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                .padding(.top, 60)
                        } else {
                            ForEach(resultPosts) { item in
                                FeedCardView(
                                    item: item,
                                    isCurrentUserPost: item.authorId == accountStore.activeUid,
                                    onOpenDetail: {
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.statusDetail($0))
                                    },
                                    onOpenProfile: {
                                        InlineVideoPlaybackManager.shared.stopAll()
                                        navPath.append(.profile($0))
                                    },
                                    onTapTopic: { topic in
                                        query = topic
                                        Task { await submitSearch() }
                                    },
                                    onDelete: { target in pendingDeleteItem = target },
                                    onCopyText: { msg in coordinator.showToast(msg) }
                                )
                                .onAppear {
                                    if item.id == resultPosts.last?.id {
                                        Task { await loadMoreResults() }
                                    }
                                }
                            }
                            if isLoadingMore {
                                ProgressView()
                                    .tint(theme.accentColor)
                                    .padding(.vertical, 16)
                            }
                        }
                    }
                }
                .padding(.top, searchMode == .weibo ? 8 : 0)
                .padding(.bottom, 148)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await submitSearch()
            }
        }
    }

    // MARK: - Bottom Floating Liquid Frosted Search Capsule (Matches Original SearchCapsuleField)

    private var floatingSearchCapsule: some View {
        HStack(spacing: 6) {
            Menu {
                Section("搜索微博") {
                    ForEach(SearchWeiboSort.allCases) { sort in
                        Button {
                            searchMode = .weibo
                            weiboSort = sort
                            if activeQuery != nil { Task { await submitSearch() } }
                        } label: {
                            Label(sort.label, systemImage: (searchMode == .weibo && weiboSort == sort) ? "checkmark" : "text.magnifyingglass")
                        }
                    }
                }
                Section("搜索用户") {
                    Button {
                        searchMode = .user
                        if activeQuery != nil { Task { await submitSearch() } }
                    } label: {
                        Label("用户", systemImage: searchMode == .user ? "checkmark" : "person")
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(searchMode == .weibo ? weiboSort.label : "用户")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                    in: Capsule()
                )
            }

            TextField("搜索微博、话题和用户", text: $query)
                .font(.system(size: 15))
                .foregroundStyle(AppPalette.primaryText(colorScheme))
                .submitLabel(.search)
                .focused($isFieldFocused)
                .onSubmit {
                    Task { await submitSearch() }
                }
                .onChange(of: query) { _, newValue in
                    let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        isSuggestVisible = false
                        suggest = SearchSuggestResult(hotQueries: [], users: [])
                        return
                    }
                    if activeQuery != trimmed {
                        isSuggestVisible = true
                        Task {
                            if let s = try? await holder.client.loadSearchSuggest(query: trimmed) {
                                if query.trimmingCharacters(in: .whitespaces) == trimmed {
                                    suggest = s
                                }
                            }
                        }
                    }
                }

            if !query.isEmpty {
                Button("清除") {
                    clearSearch()
                }
                .font(.system(size: 13))
                .foregroundStyle(AppPalette.primaryText(colorScheme))
                .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(
            LiquidGlassSurface(
                cornerRadius: 22,
                frostAmount: theme.bottomBarFrostAmount,
                glassAmount: theme.bottomBarGlassAmount
            )
        )
    }

    private var suggestionOverlayPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(suggest.users.prefix(4)) { user in
                    Button {
                        isFieldFocused = false
                        isSuggestVisible = false
                        history = SearchHistoryStore.shared.touchUser(user)
                        navPath.append(.profile(user.id))
                    } label: {
                        HStack(spacing: 10) {
                            WeiboAvatarView(urlString: user.avatarUrl, size: 32, verification: user.verification)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(user.screenName)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                                if !user.description.isEmpty {
                                    Text(user.description)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                ForEach(suggest.hotQueries.prefix(6), id: \.self) { term in
                    Button {
                        query = term
                        Task { await submitSearch() }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                            Text(term)
                                .font(.system(size: 14.5))
                                .foregroundStyle(AppPalette.primaryText(colorScheme))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 240)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(colorScheme == .dark ? Color(hex: 0x1C1C1E).opacity(0.50) : Color.white.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.75),
                            lineWidth: 0.75
                        )
                )
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 16, x: 0, y: 6)
    }

    // MARK: - Actions

    private func clearSearch() {
        isFieldFocused = false
        query = ""
        activeQuery = nil
        isSuggestVisible = false
        resultPosts = []
        resultUsers = []
        suggest = SearchSuggestResult(hotQueries: [], users: [])
    }

    private func loadHot(personal: Bool) async {
        if personal {
            isLoadingPersonalHot = true
            do {
                personalHotItems = try await holder.client.loadHotSearch(personal: true)
            } catch {
                if WeiboAuthDetection.isAuthExpiredError(error) {
                    accountStore.markCurrentSessionAuthExpired(reason: "search-personal-hot-auth-expired")
                }
            }
            isLoadingPersonalHot = false
        } else {
            isLoadingHot = true
            do {
                hotItems = try await holder.client.loadHotSearch(personal: false)
            } catch {
                if WeiboAuthDetection.isAuthExpiredError(error) {
                    accountStore.markCurrentSessionAuthExpired(reason: "search-hot-auth-expired")
                }
            }
            isLoadingHot = false
        }
    }

    private func submitSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isFieldFocused = false
        isSuggestVisible = false
        activeQuery = trimmed
        isSearching = true
        resultNextPage = 1
        history = SearchHistoryStore.shared.touchQuery(trimmed)

        do {
            if searchMode == .user {
                resultPosts = []
                resultUsers = try await holder.client.searchUsers(query: trimmed, page: 1)
            } else {
                resultUsers = []
                let page = try await holder.client.searchStatuses(query: trimmed, sort: weiboSort, page: 1)
                resultPosts = page.items
                resultNextPage = page.nextCursor.flatMap(Int.init)
            }
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                if WeiboAuthDetection.isAuthExpiredError(error) {
                    accountStore.markCurrentSessionAuthExpired(reason: "search-submit-auth-expired")
                    if !coordinator.showAuthExpiredAlert {
                        coordinator.showToast("登录状态已失效，请重新登录", allowWhenSignedOut: true)
                    }
                } else {
                    let msg = UserFriendlyMessages.sanitizeError(error, fallback: "搜索失败，请稍后重试")
                    if !msg.isEmpty {
                        coordinator.showToast(msg, isLoggedIn: accountStore.isLoggedIn)
                    }
                }
            }
            if searchMode == .user {
                resultUsers = []
            } else {
                resultPosts = []
                resultNextPage = nil
            }
        }
        isSearching = false
    }

    private func loadMoreResults() async {
        guard !isLoadingMore, !isSearching, searchMode == .weibo,
              let activeQuery, let next = resultNextPage else { return }
        isLoadingMore = true
        do {
            let page = try await holder.client.searchStatuses(query: activeQuery, sort: weiboSort, page: next)
            let existing = Set(resultPosts.map(\.id))
            let added = page.items.filter { !existing.contains($0.id) }
            resultPosts.append(contentsOf: added)
            resultNextPage = added.isEmpty ? nil : page.nextCursor.flatMap(Int.init)
        } catch {
            if WeiboAuthDetection.isAuthExpiredError(error) {
                accountStore.markCurrentSessionAuthExpired(reason: "search-loadmore-auth-expired")
            }
        }
        isLoadingMore = false
    }

    private func deleteStatus(_ target: FeedItem) async {
        let deleteId = (!target.id.isEmpty && target.id != "0") ? target.id : target.statusId
        guard !deleteId.isEmpty else { return }
        do {
            try await holder.client.deleteStatus(statusId: deleteId)
            InlineVideoPlaybackManager.shared.stopAll()
            resultPosts.removeAll { $0.id == target.id || (!target.statusId.isEmpty && $0.statusId == target.statusId) }
            coordinator.homeRefreshTrigger += 1
            coordinator.profileRefreshTrigger += 1
            coordinator.showToast("已删除微博")
        } catch {
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "删除失败，请稍后重试"))
        }
    }

    private func badgeColor(_ label: String) -> Color {
        switch label {
        case "爆": return Color(hex: 0xB8141E)
        case "沸": return Color(hex: 0xE53935)
        case "热": return Color(hex: 0xFF8C00)
        case "新": return Color(hex: 0xFF4D6D)
        default: return theme.accentColor
        }
    }
}
