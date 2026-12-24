import SwiftUI

struct ProfileView: View {
    let uid: String
    var isCurrentUser: Bool = false

    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme

    enum ProfileTab: String, CaseIterable, Identifiable {
        case posts = "微博"
        case photos = "相册"
        case videos = "视频"
        case likes = "赞过"
        var id: String { rawValue }
    }

    @State private var profile: UserProfile?
    @State private var selectedTab: ProfileTab = .posts
    @State private var posts: [FeedItem] = []
    @State private var photos: [FeedImage] = []
    @State private var likedPosts: [FeedItem] = []
    @State private var isLoading = false

    @State private var detailItem: FeedItem?
    @State private var gallerySelection: GallerySelection?
    @State private var playingMedia: FeedMedia?
    @State private var showSettings = false

    private var videoPosts: [FeedItem] {
        posts.filter { $0.media != nil }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerView

                Picker("内容", selection: $selectedTab) {
                    ForEach(ProfileTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))

                Divider()

                switch selectedTab {
                case .posts:
                    postsList(posts)
                case .photos:
                    photosGrid
                case .videos:
                    postsList(videoPosts)
                case .likes:
                    postsList(likedPosts)
                }
            }
            .padding(.bottom, 84)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(profile?.screenName ?? (isCurrentUser ? "我的" : "用户主页"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isCurrentUser {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
            }
        }
        .navigationDestination(item: $detailItem) { item in
            StatusDetailView(initialItem: item)
        }
        .fullScreenCover(item: $gallerySelection) { sel in
            ImageGalleryView(images: sel.images, initialIndex: sel.index)
        }
        .fullScreenCover(item: $playingMedia) { media in
            VideoPlayerSheetView(media: media)
        }
        .onChange(of: selectedTab) { _, tab in
            Task { await loadTabIfNeeded(tab) }
        }
        .refreshable {
            await loadProfile()
        }
        .task(id: uid) {
            await loadProfile()
        }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                AvatarView(urlString: profile?.avatarUrl ?? accountStore.activeAccount?.avatarUrl, size: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile?.screenName ?? accountStore.activeAccount?.screenName ?? "微博用户")
                        .font(.title3.weight(.bold))
                    if let reason = profile?.verifiedReason, !reason.isEmpty {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(theme.accentColor)
                            .lineLimit(1)
                    }
                    if let ip = profile?.ipLocation, !ip.isEmpty {
                        Text("IP 属地：\(ip)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !isCurrentUser, let profile {
                    Button {
                        Task { await toggleFollow(profile) }
                    } label: {
                        Text(profile.following ? "已关注" : "关注")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(profile.following ? Color.primary : Color.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(profile.following ? Color(.secondarySystemBackground) : theme.accentColor, in: Capsule())
                    }
                }
            }

            if let desc = profile?.description, !desc.isEmpty {
                Text(desc)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 24) {
                statItem(label: "微博", value: profile?.statusesCount ?? "-")
                statItem(label: "关注", value: profile?.followingCount ?? "-")
                statItem(label: "粉丝", value: profile?.followersCount ?? "-")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
    }

    private func statItem(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func postsList(_ list: [FeedItem]) -> some View {
        if isLoading && list.isEmpty {
            ProgressView().padding(.top, 40)
        } else if list.isEmpty {
            ContentUnavailableView("暂无内容", systemImage: "doc.text")
                .padding(.top, 30)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(list) { item in
                    FeedCardView(
                        item: item,
                        onOpenDetail: { detailItem = $0 },
                        onTapImage: { imgs, idx in gallerySelection = GallerySelection(images: imgs, index: idx) },
                        onPlayVideo: { playingMedia = $0 }
                    )
                }
            }
            .padding(.top, 8)
        }
    }

    private var photosGrid: some View {
        Group {
            if isLoading && photos.isEmpty {
                ProgressView().padding(.top, 40)
            } else if photos.isEmpty {
                ContentUnavailableView("暂无照片", systemImage: "photo.on.rectangle")
                    .padding(.top, 30)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { idx, image in
                        Color(.secondarySystemBackground)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                AsyncImage(url: URL(string: image.thumbnailUrl)) { phase in
                                    if let img = phase.image {
                                        img.resizable().scaledToFill()
                                    }
                                }
                            }
                            .clipped()
                            .onTapGesture {
                                gallerySelection = GallerySelection(images: photos, index: idx)
                            }
                    }
                }
                .padding(4)
            }
        }
    }

    private func loadProfile() async {
        guard !uid.isEmpty else { return }
        isLoading = true
        async let p = try? holder.client.loadUserProfile(uid: uid)
        async let t = try? holder.client.loadUserTimeline(uid: uid, page: 1)
        profile = await p
        posts = await t?.items ?? []
        isLoading = false
        await loadTabIfNeeded(selectedTab)
    }

    private func loadTabIfNeeded(_ tab: ProfileTab) async {
        guard !uid.isEmpty else { return }
        switch tab {
        case .photos where photos.isEmpty:
            isLoading = true
            photos = (try? await holder.client.loadImageWall(uid: uid)) ?? []
            isLoading = false
        case .likes where likedPosts.isEmpty:
            isLoading = true
            likedPosts = (try? await holder.client.loadUserLiked(uid: uid, page: 1))?.items ?? []
            isLoading = false
        default:
            break
        }
    }

    private func toggleFollow(_ current: UserProfile) async {
        let next = !current.following
        profile?.following = next
        do {
            try await holder.client.setFollow(uid: current.id, follow: next)
        } catch {
            profile?.following = !next
        }
    }
}
