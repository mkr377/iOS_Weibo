import SwiftUI
import UIKit

struct FeedCardView: View {
    let item: FeedItem
    var showAuthorRow: Bool = true
    var showActions: Bool = true
    var isCurrentUserPost: Bool = false
    var isExpandingLongText: Bool = false

    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var onOpenDetail: ((FeedItem) -> Void)? = nil
    var onOpenProfile: ((String) -> Void)? = nil
    var onTapTopic: ((String) -> Void)? = nil
    var onTapMention: ((String) -> Void)? = nil
    var onExpandLongText: ((FeedItem) -> Void)? = nil
    var onTapImage: (([FeedImage], Int) -> Void)? = nil
    var onPlayVideo: ((FeedMedia) -> Void)? = nil
    var onLike: ((FeedItem) -> Void)? = nil
    var onComment: ((FeedItem) -> Void)? = nil
    var onLongPressComment: ((FeedItem) -> Void)? = nil
    var onRepost: ((FeedItem) -> Void)? = nil
    var onLongPressRepost: ((FeedItem) -> Void)? = nil
    var onFavorite: ((FeedItem) -> Void)? = nil
    var onDelete: ((FeedItem) -> Void)? = nil
    var onCopyText: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Optional visibility pill (e.g. 好友圈 / 仅自己可见)
            if showAuthorRow, let visibility = item.visibility, visibility != .public {
                HStack(spacing: 4) {
                    Image(systemName: visibility == .private ? "lock.fill" : "person.2.fill")
                        .font(.system(size: 10))
                    Text(visibility.label)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AppPalette.surfaceContainer(colorScheme), in: Capsule())
            }

            // Author Header Row (Original Minimalist Layout)
            if showAuthorRow {
                HStack(alignment: .center, spacing: 10) {
                    Button {
                        if !item.authorId.isEmpty { onOpenProfile?(item.authorId) }
                    } label: {
                        WeiboAvatarView(
                            urlString: item.authorAvatarUrl,
                            size: 42,
                            verification: item.verification
                        )
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(item.authorName)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(AppPalette.primaryText(colorScheme))
                                .lineLimit(1)

                            if item.isPinned {
                                Text("置顶")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(theme.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(theme.accentColor.opacity(0.13), in: Capsule())
                            }
                        }

                        if !item.metadataLine.isEmpty {
                            Text(item.metadataLine)
                                .font(.system(size: 11.5))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onOpenDetail?(item)
                    }

                    // Original subtle light-gray chevron menu trigger
                    Menu {
                        Button {
                            onFavorite?(item)
                        } label: {
                            Label(item.favorited ? "取消收藏" : "收藏", systemImage: item.favorited ? "star.slash" : "star")
                        }
                        Button {
                            UIPasteboard.general.string = item.text
                            onCopyText?("已复制微博正文")
                        } label: {
                            Label("复制正文", systemImage: "doc.on.doc")
                        }
                        if let url = item.webURL {
                            ShareLink(item: url) {
                                Label("分享链接", systemImage: "square.and.arrow.up")
                            }
                            Link(destination: url) {
                                Label("在浏览器中打开", systemImage: "safari")
                            }
                        }
                        if isCurrentUserPost, let onDelete {
                            Divider()
                            Button(role: .destructive) {
                                onDelete(item)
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
                            .foregroundStyle(AppPalette.secondaryText(colorScheme).opacity(0.75))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                }
            }

            // Main Post Text
            if !item.text.isEmpty || item.requiresLongTextFetch {
                RichTextView(
                    text: item.text,
                    urlEntities: item.urlEntities,
                    fontSize: theme.bodyFontSize,
                    lineSpacing: theme.bodyLineSpacing,
                    showExpandSuffix: item.requiresLongTextFetch,
                    isExpandingLongText: isExpandingLongText,
                    onTapTopic: onTapTopic,
                    onTapMention: onTapMention,
                    onTapExpandLongText: {
                        if let onExpandLongText {
                            onExpandLongText(item)
                        } else {
                            onOpenDetail?(item)
                        }
                    }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenDetail?(item)
                }
            }

            // Images / Media
            if !item.images.isEmpty {
                ImageGridView(
                    images: item.images,
                    quality: theme.thumbnailQuality,
                    onTap: { idx in onTapImage?(item.images, idx) }
                )
            }

            if let media = item.media {
                VideoThumbnailCard(media: media) {
                    onPlayVideo?(media)
                }
            }

            // Quoted / Retweeted Status Card (Original Rounded Light-Gray Block)
            if let rt = item.retweetedStatus {
                VStack(alignment: .leading, spacing: 8) {
                    RichTextView(
                        text: rt.text,
                        urlEntities: rt.urlEntities,
                        fontSize: max(14, theme.bodyFontSize - 0.5),
                        lineSpacing: max(3, theme.bodyLineSpacing - 0.5),
                        leadingAuthorName: rt.authorName,
                        showExpandSuffix: rt.requiresLongTextFetch,
                        onTapTopic: onTapTopic,
                        onTapMention: onTapMention,
                        onTapLeadingAuthor: {
                            if !rt.authorId.isEmpty { onOpenProfile?(rt.authorId) }
                        },
                        onTapExpandLongText: { onOpenDetail?(rt) }
                    )

                    if !rt.images.isEmpty {
                        ImageGridView(
                            images: rt.images,
                            quality: theme.thumbnailQuality,
                            onTap: { idx in onTapImage?(rt.images, idx) }
                        )
                    }

                    if let media = rt.media {
                        VideoThumbnailCard(media: media) {
                            onPlayVideo?(media)
                        }
                    }

                    if let loc = rt.locationName, !loc.isEmpty {
                        FeedLocationCapsule(name: loc)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    AppPalette.quotedBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenDetail?(rt)
                }
            }

            // Location Capsule
            if let loc = item.locationName, !loc.isEmpty {
                FeedLocationCapsule(name: loc)
            }

            // Minimalist Text-Only Action Row (Matches Original "转发 X  评论 X  赞 X")
            if showActions {
                StatusActionsBar(
                    item: item,
                    onRepost: { onRepost?(item) },
                    onLongPressRepost: { (onLongPressRepost ?? onRepost)?(item) },
                    onComment: { onComment?(item) },
                    onLongPressComment: { (onLongPressComment ?? onComment)?(item) },
                    onLike: { onLike?(item) }
                )
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, showAuthorRow ? 11 : 4)
        .padding(.bottom, showActions ? 8 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppPalette.surface(colorScheme))
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenDetail?(item)
        }
    }
}

// MARK: - Original Minimalist Text-Only Status Action Row

struct StatusActionsBar: View {
    let item: FeedItem
    let onRepost: () -> Void
    let onLongPressRepost: () -> Void
    let onComment: () -> Void
    let onLongPressComment: () -> Void
    let onLike: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var mutedColor: Color {
        AppPalette.secondaryText(colorScheme).opacity(0.85)
    }

    var body: some View {
        HStack(spacing: 0) {
            actionCell(
                text: "转发 \(item.repostsCount)",
                color: mutedColor,
                onTap: onRepost,
                onLongPress: onLongPressRepost
            )

            actionCell(
                text: "评论 \(item.commentsCount)",
                color: mutedColor,
                onTap: onComment,
                onLongPress: onLongPressComment
            )

            // Like cell with original animated thumb badge when liked
            HStack(spacing: 3) {
                Text("赞 \(item.likesCount)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(item.liked ? AppPalette.statusLikeRed : mutedColor)

                if item.liked {
                    Image("ic_status_like")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                        .transition(.scale(scale: 0.55).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.62), value: item.liked)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .contentShape(Rectangle())
            .onTapGesture {
                let impact = UIImpactFeedbackGenerator(style: .light)
                impact.impactOccurred()
                onLike()
            }
        }
        .frame(height: 26)
    }

    private func actionCell(
        text: String,
        color: Color,
        onTap: @escaping () -> Void,
        onLongPress: @escaping () -> Void
    ) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.35) {
                let impact = UIImpactFeedbackGenerator(style: .medium)
                impact.impactOccurred()
                onLongPress()
            }
    }
}

// MARK: - Original Location Capsule

struct FeedLocationCapsule: View {
    let name: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            Image("ic_feed_location")
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AppPalette.surface(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppPalette.primaryText(colorScheme).opacity(0.08), lineWidth: 0.75)
        )
    }
}

// MARK: - Image Grid (Referer-Safe + Original Proportions)

struct ImageGridView: View {
    let images: [FeedImage]
    let quality: FeedThumbnailQuality
    let onTap: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var columns: [GridItem] {
        let count = images.count == 4 ? 2 : min(3, max(1, images.count))
        return Array(repeating: GridItem(.flexible(), spacing: 5), count: count)
    }

    var body: some View {
        if images.count == 1, let first = images.first {
            let ratio = max(first.preferredAspectRatio, 0.75)
            WeiboRemoteImage(
                urlString: first.displayUrl(for: quality),
                fallbackUrlString: first.thumbnailUrl,
                contentMode: .fill
            )
            .frame(maxWidth: 255, maxHeight: 300)
            .aspectRatio(ratio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                badge(for: first)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture { onTap(0) }
        } else {
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(Array(images.prefix(9).enumerated()), id: \.offset) { index, image in
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            WeiboRemoteImage(
                                urlString: image.displayUrl(for: quality),
                                fallbackUrlString: image.thumbnailUrl,
                                contentMode: .fill
                            )
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            badge(for: image)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onTapGesture { onTap(index) }
                }
            }
            .frame(maxWidth: images.count == 4 ? 255 : .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func badge(for image: FeedImage) -> some View {
        if image.isGif {
            Text("GIF")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                .padding(5)
        } else if image.isLivePhoto {
            Text("LIVE")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                .padding(5)
        }
    }
}

// MARK: - Original Clean Video Thumbnail Card (Top-Right "点击播放 1:46", No Giant Center Overlay)

struct VideoThumbnailCard: View {
    let media: FeedMedia
    let onTap: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.88)

            if let cover = media.coverUrl {
                WeiboRemoteImage(urlString: cover, contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }

            // Subtle top-right gradient for text legibility without obstructing center frame
            LinearGradient(
                colors: [.black.opacity(0.36), .clear, .black.opacity(0.28)],
                startPoint: .top,
                endPoint: .bottom
            )

            // Original clean top-right play hint ("点击播放 1:46" or "直播中")
            HStack(spacing: 4) {
                if media.type == .live && media.liveStatus == 1 {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                }
                Text(media.playHintLabel)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 215)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onTap)
    }
}
