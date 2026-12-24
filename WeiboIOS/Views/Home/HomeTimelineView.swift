import SwiftUI

struct HomeTimelineView: View {
    @Binding var selectedKind: TimelineKind
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme

    @State private var items: [FeedItem] = []
    @State private var nextCursor: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var refreshBanner: String?

    @State private var detailItem: FeedItem?
    @State private var profileUid: String?
    @State private var gallerySelection: GallerySelection?
    @State private var playingMedia: FeedMedia?
    @State private var composeTarget: ComposeMode?
    @State private var showLoginSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if !accountStore.isLoggedIn {
                    notLoggedInView
                } else {
                    timelineList
                }
            }
            .navigationTitle(selectedKind.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(TimelineKind.allCases) { kind in
                            Button {
                                selectedKind = kind
                            } label: {
                                Label(kind.label, systemImage: kind == selectedKind ? "checkmark" : kind.systemImage)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedKind.label)
                                .font(.headline)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refresh(showToast: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .navigationDestination(item: $detailItem) { item in
                StatusDetailView(initialItem: item)
            }
            .navigationDestination(item: $profileUid) { uid in
                ProfileView(uid: uid)
            }
            .fullScreenCover(item: $gallerySelection) { selection in
                ImageGalleryView(images: selection.images, initialIndex: selection.index)
            }
            .fullScreenCover(item: $playingMedia) { media in
                VideoPlayerSheetView(media: media)
            }
            .sheet(item: $composeTarget) { mode in
                ComposeView(mode: mode) {
                    Task { await refresh(showToast: false) }
                }
            }
            .sheet(isPresented: $showLoginSheet) {
                AccountLoginView {
                    Task { await refresh(showToast: false) }
                }
            }
            .task(id: "\(selectedKind.rawValue)-\(accountStore.activeUid ?? "")") {
                if accountStore.isLoggedIn {
                    await refresh(showToast: false)
                }
            }
        }
    }

    private var notLoggedInView: some View {
        ContentUnavailableView {
            Label("尚未登录微博", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text("请登录微博账号以浏览关注信息流、评论与热搜。")
        } actions: {
            Button("去登录") {
                showLoginSheet = true
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accentColor)
        }
    }

    private var timelineList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let refreshBanner {
                    Text(refreshBanner)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(theme.accentColor.opacity(0.12), in: Capsule())
                        .padding(.top, 6)
                        .transition(.opacity)
                }

                if isLoading && items.isEmpty {
                    ProgressView("正在加载…")
                        .padding(.top, 60)
                } else if let errorMessage, items.isEmpty {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            Task { await refresh(showToast: false) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 40)
                } else {
                    ForEach(items) { item in
                        FeedCardView(
                            item: item,
                            onOpenDetail: { detailItem = $0 },
                            onOpenProfile: { profileUid = $0 },
                            onTapTopic: { _ in },
                            onTapImage: { imgs, idx in gallerySelection = GallerySelection(images: imgs, index: idx) },
                            onPlayVideo: { playingMedia = $0 },
                            onLike: { target in Task { await toggleLike(target) } },
                            onComment: { target in composeTarget = .comment(target, replyTo: nil) },
                            onRepost: { target in composeTarget = .repost(target) },
                            onFavorite: { target in Task { await toggleFavorite(target) } }
                        )
                        .onAppear {
                            if item.id == items.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }

                    if isLoadingMore {
                        ProgressView()
                            .padding(.vertical, 16)
                    } else if nextCursor != nil && !items.isEmpty {
                        Button("加载更多") {
                            Task { await loadMore() }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                    }
                }
            }
            .padding(.bottom, 84)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable {
            await refresh(showToast: true)
        }
    }

    private func refresh(showToast: Bool) async {
        guard accountStore.isLoggedIn else { return }
        isLoading = true
        errorMessage = nil
        do {
            let oldIds = Set(items.map(\.id))
            let page = try await holder.client.loadTimeline(kind: selectedKind, cursor: nil)
            items = page.items
            nextCursor = page.nextCursor
            if showToast {
                let newCount = page.items.filter { !oldIds.contains($0.id) }.count
                showBanner(newCount > 0 ? "更新了 \(newCount) 条新微博" : "已是最新内容")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore, !isLoading, let cursor = nextCursor else { return }
        isLoadingMore = true
        do {
            let page = try await holder.client.loadTimeline(kind: selectedKind, cursor: cursor)
            let existing = Set(items.map(\.id))
            let appended = page.items.filter { !existing.contains($0.id) }
            items.append(contentsOf: appended)
            nextCursor = page.nextCursor
        } catch {
            // Keep existing items on pagination failure
        }
        isLoadingMore = false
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
        }
    }

    private func toggleFavorite(_ item: FeedItem) async {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let nextFav = !items[idx].favorited
        items[idx].favorited = nextFav
        do {
            try await holder.client.setFavorite(item: item, favorite: nextFav)
            showBanner(nextFav ? "已收藏" : "已取消收藏")
        } catch {
            items[idx].favorited = !nextFav
        }
    }

    private func showBanner(_ text: String) {
        withAnimation { refreshBanner = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { refreshBanner = nil }
        }
    }
}

struct GallerySelection: Identifiable {
    let id = UUID()
    let images: [FeedImage]
    let index: Int
}
