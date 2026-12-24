import SwiftUI

struct FeedCardView: View {
    let item: FeedItem
    @Environment(ThemeSettings.self) private var theme

    var onOpenDetail: ((FeedItem) -> Void)? = nil
    var onOpenProfile: ((String) -> Void)? = nil
    var onTapTopic: ((String) -> Void)? = nil
    var onTapImage: (([FeedImage], Int) -> Void)? = nil
    var onPlayVideo: ((FeedMedia) -> Void)? = nil
    var onLike: ((FeedItem) -> Void)? = nil
    var onComment: ((FeedItem) -> Void)? = nil
    var onRepost: ((FeedItem) -> Void)? = nil
    var onFavorite: ((FeedItem) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 10) {
                Button {
                    if !item.authorId.isEmpty { onOpenProfile?(item.authorId) }
                } label: {
                    AvatarView(urlString: item.authorAvatarUrl, size: 40)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item.authorName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if item.verified {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption2)
                                .foregroundStyle(item.verifiedType == 0 ? .orange : .blue)
                        }
                        if item.isPinned {
                            Text("置顶")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        Text(TimeUtils.formatWeiboTime(item.createdAt))
                        if let ip = item.ipLocation, !ip.isEmpty {
                            Text("· \(ip)")
                        }
                        if let source = item.source, !source.isEmpty {
                            Text("来自 \(source)")
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Menu {
                    if let url = item.webURL {
                        ShareLink(item: url) {
                            Label("分享微博", systemImage: "square.and.arrow.up")
                        }
                        Link(destination: url) {
                            Label("在浏览器中打开", systemImage: "safari")
                        }
                    }
                    Button {
                        onFavorite?(item)
                    } label: {
                        Label(item.favorited ? "取消收藏" : "收藏", systemImage: item.favorited ? "star.slash" : "star")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
            }

            // Text
            RichTextView(
                text: item.text,
                urlEntities: item.urlEntities,
                fontSize: theme.bodyFontSize,
                lineSpacing: theme.bodyLineSpacing,
                onTapTopic: onTapTopic,
                onTapMention: { _ in }
            )

            if item.requiresLongTextFetch {
                Text("查看全文")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.accentColor)
            }

            // Location tag
            if let loc = item.locationName, !loc.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "mappin.and.ellipse")
                    Text(loc)
                }
                .font(.caption)
                .foregroundStyle(Color(red: 0.29, green: 0.59, blue: 0.81))
            }

            // Media / Images
            if !item.images.isEmpty {
                ImageGridView(images: item.images) { index in
                    onTapImage?(item.images, index)
                }
            }

            if let media = item.media {
                VideoThumbnailCard(media: media) {
                    onPlayVideo?(media)
                }
            }

            // Retweeted Status
            if let rt = item.retweetedStatus {
                VStack(alignment: .leading, spacing: 8) {
                    RichTextView(
                        text: "@\(rt.authorName): \(rt.text)",
                        urlEntities: rt.urlEntities,
                        fontSize: max(13.5, theme.bodyFontSize - 1),
                        lineSpacing: max(2.5, theme.bodyLineSpacing - 1),
                        onTapTopic: onTapTopic,
                        onTapMention: { _ in }
                    )

                    if !rt.images.isEmpty {
                        ImageGridView(images: rt.images) { index in
                            onTapImage?(rt.images, index)
                        }
                    }

                    if let media = rt.media {
                        VideoThumbnailCard(media: media) {
                            onPlayVideo?(media)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenDetail?(rt)
                }
            }

            // Action Bar
            HStack {
                actionButton(
                    icon: "arrow.2.squarepath",
                    label: item.repostsCount == "0" ? "转发" : item.repostsCount,
                    tint: .secondary
                ) {
                    onRepost?(item)
                }

                Spacer()

                actionButton(
                    icon: "bubble.right",
                    label: item.commentsCount == "0" ? "评论" : item.commentsCount,
                    tint: .secondary
                ) {
                    onComment?(item)
                }

                Spacer()

                actionButton(
                    icon: item.liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                    label: item.likesCount == "0" ? "赞" : item.likesCount,
                    tint: item.liked ? .red : .secondary
                ) {
                    onLike?(item)
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.systemBackground))
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenDetail?(item)
        }
    }

    private func actionButton(icon: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                Text(label)
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(tint)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AvatarView: View {
    let urlString: String?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: urlString.flatMap(URL.init)) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                Circle()
                    .fill(Color(.tertiarySystemFill))
                    .overlay(
                        Image(systemName: "person.fill")
                            .font(.system(size: size * 0.45))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

struct ImageGridView: View {
    let images: [FeedImage]
    let onTap: (Int) -> Void

    private var columns: [GridItem] {
        let count = images.count == 4 ? 2 : min(3, max(1, images.count))
        return Array(repeating: GridItem(.flexible(), spacing: 5), count: count)
    }

    var body: some View {
        if images.count == 1, let first = images.first {
            AsyncImage(url: URL(string: first.thumbnailUrl)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFill()
                default:
                    Color(.secondarySystemBackground)
                }
            }
            .frame(maxWidth: 260, maxHeight: 300)
            .aspectRatio(first.preferredAspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                badge(for: first)
            }
            .onTapGesture { onTap(0) }
        } else {
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(Array(images.prefix(9).enumerated()), id: \.offset) { index, image in
                    Color(.secondarySystemBackground)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            AsyncImage(url: URL(string: image.thumbnailUrl)) { phase in
                                if let img = phase.image {
                                    img.resizable().scaledToFill()
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            badge(for: image)
                        }
                        .onTapGesture { onTap(index) }
                }
            }
        }
    }

    @ViewBuilder
    private func badge(for image: FeedImage) -> some View {
        if image.isGif {
            Text("GIF")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .padding(5)
        } else if image.isLivePhoto {
            Text("LIVE")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .padding(5)
        }
    }
}

struct VideoThumbnailCard: View {
    let media: FeedMedia
    let onTap: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.9)
            if let cover = media.coverUrl, let url = URL(string: cover) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    }
                }
            }
            Image(systemName: "play.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.white.opacity(0.92))
                .shadow(radius: 6)

            VStack {
                HStack {
                    if let badge = media.liveBadgeLabel {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(media.liveStatus == 1 ? Color.red : Color.black.opacity(0.65), in: Capsule())
                    }
                    Spacer()
                }
                Spacer()
                HStack {
                    Text(media.title)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    if let dur = media.formattedDuration {
                        Text(dur)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                    }
                }
            }
            .padding(10)
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(perform: onTap)
    }
}
