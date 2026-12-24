import SwiftUI

struct SearchView: View {
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    @State private var query = ""
    @State private var hotItems: [HotSearchItem] = []
    @State private var suggest = SearchSuggestResult(hotQueries: [], users: [])
    @State private var results: [FeedItem] = []
    @State private var isSearching = false
    @State private var hasSubmitted = false

    @State private var detailItem: FeedItem?
    @State private var profileUid: String?
    @State private var gallerySelection: GallerySelection?
    @State private var playingMedia: FeedMedia?

    var body: some View {
        NavigationStack {
            List {
                if !hasSubmitted && query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("微博热搜") {
                        ForEach(Array(hotItems.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                query = item.word
                                Task { await submitSearch() }
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(idx + 1)")
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(idx < 3 ? .red : .secondary)
                                        .frame(width: 24, alignment: .leading)
                                    Text(item.word)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    if !item.label.isEmpty {
                                        Text(item.label)
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(labelColor(item.label), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                }
                            }
                        }
                    }
                } else if !hasSubmitted {
                    if !suggest.users.isEmpty {
                        Section("相关用户") {
                            ForEach(suggest.users) { user in
                                Button {
                                    profileUid = user.id
                                } label: {
                                    HStack(spacing: 10) {
                                        AvatarView(urlString: user.avatarUrl, size: 36)
                                        VStack(alignment: .leading) {
                                            Text(user.screenName).font(.subheadline.weight(.semibold))
                                            if !user.description.isEmpty {
                                                Text(user.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Section("搜索联想") {
                        ForEach(suggest.hotQueries, id: \.self) { term in
                            Button {
                                query = term
                                Task { await submitSearch() }
                            } label: {
                                Label(term, systemImage: "magnifyingglass")
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                } else if isSearching {
                    HStack {
                        Spacer()
                        ProgressView("搜索中…").padding()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if results.isEmpty {
                    ContentUnavailableView("未找到相关微博", systemImage: "magnifyingglass")
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(results) { item in
                        FeedCardView(
                            item: item,
                            onOpenDetail: { detailItem = $0 },
                            onOpenProfile: { profileUid = $0 },
                            onTapImage: { imgs, idx in gallerySelection = GallerySelection(images: imgs, index: idx) },
                            onPlayVideo: { playingMedia = $0 }
                        )
                        .listRowInsets(EdgeInsets())
                    }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 68) }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索微博、话题或用户")
            .onSubmit(of: .search) {
                Task { await submitSearch() }
            }
            .onChange(of: query) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    hasSubmitted = false
                    results = []
                    suggest = SearchSuggestResult(hotQueries: [], users: [])
                    return
                }
                hasSubmitted = false
                Task {
                    if let s = try? await holder.client.loadSearchSuggest(query: trimmed) {
                        suggest = s
                    }
                }
            }
            .navigationDestination(item: $detailItem) { item in
                StatusDetailView(initialItem: item)
            }
            .navigationDestination(item: $profileUid) { uid in
                ProfileView(uid: uid)
            }
            .fullScreenCover(item: $gallerySelection) { sel in
                ImageGalleryView(images: sel.images, initialIndex: sel.index)
            }
            .fullScreenCover(item: $playingMedia) { media in
                VideoPlayerSheetView(media: media)
            }
            .refreshable {
                await loadHot()
            }
            .task {
                if hotItems.isEmpty { await loadHot() }
            }
        }
    }

    private func loadHot() async {
        if let list = try? await holder.client.loadHotSearch() {
            hotItems = list
        }
    }

    private func submitSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        hasSubmitted = true
        isSearching = true
        results = (try? await holder.client.searchStatusesViaMweibo(query: trimmed))?.items ?? []
        isSearching = false
    }

    private func labelColor(_ label: String) -> Color {
        switch label {
        case "爆": return Color(red: 0.72, green: 0.08, blue: 0.12)
        case "沸": return Color.red
        case "热": return Color.orange
        case "新": return Color.pink
        default: return theme.accentColor
        }
    }
}
