import SwiftUI
import PhotosUI
import UIKit

enum ComposeMode: Identifiable {
    case status
    case comment(FeedItem, replyTo: CommentItem?)
    case repost(FeedItem)

    var id: String {
        switch self {
        case .status: return "status"
        case .comment(let item, let reply): return "comment-\(item.id)-\(reply?.id ?? "root")"
        case .repost(let item): return "repost-\(item.id)"
        }
    }

    var title: String {
        switch self {
        case .status: return "写微博"
        case .comment(_, let reply): return reply == nil ? "写评论" : "回复 @\(reply!.authorName)"
        case .repost: return "转发微博"
        }
    }

    var placeholder: String {
        switch self {
        case .status: return "分享此刻的想法…"
        case .comment(_, let reply): return reply == nil ? "写下你的评论…" : "回复 @\(reply!.authorName)…"
        case .repost: return "说说你的想法…（留空将自动使用「转发微博」）"
        }
    }
}

struct ComposeView: View {
    let mode: ComposeMode
    var isEmbeddedTab: Bool = false
    var onSuccess: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var text = ""
    @State private var visibility: WeiboPostVisibility = .public
    @State private var alsoCrossPost = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var pickedImages: [PickedPhoto] = []
    @State private var isSubmitting = false
    @FocusState private var isEditorFocused: Bool

    var body: some View {
        Group {
            if isEmbeddedTab && !accountStore.isLoggedIn {
                let isAuthExpired = accountStore.isCurrentSessionInvalidated && accountStore.activeAccount != nil
                BrandLoginPrompt(
                    title: isAuthExpired ? "微博授权已失效" : "登录后发微博",
                    subtitle: isAuthExpired
                        ? "当前账号的登录凭证已过期，重新登录后即可继续发布图文与动态"
                        : "登录微博账号即可发布图文、动态与互动",
                    actionLabel: isAuthExpired ? "重新登录" : "立即登录"
                ) {
                    if isAuthExpired {
                        coordinator.openRelogin()
                    } else {
                        coordinator.openLogin(addingSecondary: false)
                    }
                }
            } else {
                composerBody
            }
        }
    }

    private var composerBody: some View {
        VStack(spacing: 0) {
            // Original clean compose header
            HStack(spacing: 10) {
                if !isEmbeddedTab {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(AppPalette.primaryText(colorScheme))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                } else {
                    WeiboAvatarView(urlString: accountStore.activeAccount?.avatarUrl, size: 34)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(isEmbeddedTab ? (accountStore.activeAccount?.screenName ?? "写微博") : mode.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                        .lineLimit(1)

                    if case .status = mode {
                        Menu {
                            ForEach(WeiboPostVisibility.allCases) { option in
                                Button {
                                    visibility = option
                                } label: {
                                    Label(option.label, systemImage: option == visibility ? "checkmark" : "eye")
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(visibility.label)
                                    .font(.system(size: 11.5))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(theme.accentColor)
                        }
                    }
                }

                Spacer()

                Button {
                    Task { await submit() }
                } label: {
                    Text(isSubmitting ? "发布中" : "发布")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canSubmit ? theme.currentSwatch.readableForeground : AppPalette.secondaryText(colorScheme))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            canSubmit ? theme.accentColor : AppPalette.surfaceContainer(colorScheme),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting || !canSubmit)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppPalette.surface(colorScheme))

            Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $text)
                            .font(.system(size: theme.bodyFontSize))
                            .foregroundStyle(AppPalette.primaryText(colorScheme))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 170)
                            .focused($isEditorFocused)

                        if text.isEmpty {
                            Text(mode.placeholder)
                                .font(.system(size: theme.bodyFontSize))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme).opacity(0.65))
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    if case .status = mode, !pickedImages.isEmpty {
                        photoPreviewGrid
                            .padding(.horizontal, 16)
                    }

                    switch mode {
                    case .comment:
                        Toggle("同时转发到微博", isOn: $alsoCrossPost)
                            .font(.system(size: 14))
                            .tint(theme.accentColor)
                            .padding(.horizontal, 16)
                    case .repost:
                        Toggle("同时评论原微博", isOn: $alsoCrossPost)
                            .font(.system(size: 14))
                            .tint(theme.accentColor)
                            .padding(.horizontal, 16)
                    case .status:
                        EmptyView()
                    }
                }
                .padding(.bottom, 20)
            }
            .background(AppPalette.surface(colorScheme))
            .scrollDismissesKeyboard(.interactively)

            // Minimalist Compose Bottom Toolbar
            HStack(spacing: 18) {
                if case .status = mode {
                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: max(1, 9 - pickedImages.count),
                        matching: .images
                    ) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 19))
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    }
                    .onChange(of: selectedPhotoItems) { _, newItems in
                        Task { await loadPickedPhotos(newItems) }
                    }
                }

                Button {
                    text += "##"
                    isEditorFocused = true
                } label: {
                    Text("#")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                .buttonStyle(.plain)

                Button {
                    text += "@"
                    isEditorFocused = true
                } label: {
                    Text("@")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                .buttonStyle(.plain)

                Spacer()

                if !text.isEmpty {
                    Text("\(text.count)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(AppPalette.surface(colorScheme))
            .overlay(alignment: .top) {
                Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))
            }
            .padding(.bottom, isEmbeddedTab && !isEditorFocused ? 82 : 0)
        }
        .background(AppPalette.surface(colorScheme))
    }

    private var photoPreviewGrid: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return LazyVGrid(columns: cols, spacing: 6) {
            ForEach(pickedImages) { photo in
                ZStack(alignment: .topTrailing) {
                    Image(uiImage: photo.image)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button {
                        pickedImages.removeAll { $0.id == photo.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .repost: return true
        case .status: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pickedImages.isEmpty
        case .comment: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        for item in items {
            if pickedImages.count >= 9 { break }
            if let data = try? await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data),
               let jpeg = uiImage.jpegData(compressionQuality: 0.85) {
                pickedImages.append(PickedPhoto(image: uiImage, jpegData: jpeg))
            }
        }
        selectedPhotoItems = []
    }

    private func submit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            switch mode {
            case .status:
                var uploadedIds: [String] = []
                for photo in pickedImages {
                    let pid = try await holder.client.uploadStatusImage(photo.jpegData)
                    uploadedIds.append(pid)
                }
                try await holder.client.postStatus(content: text, visibility: visibility, picIds: uploadedIds)
                text = ""
                pickedImages = []
                isEditorFocused = false
                coordinator.showToast("发布成功")
                coordinator.homeRefreshTrigger += 1
                coordinator.profileRefreshTrigger += 1
                if isEmbeddedTab {
                    coordinator.selectedTab = .home
                } else {
                    onSuccess?()
                    dismiss()
                }
            case .comment(let item, let reply):
                try await holder.client.postComment(item: item, text: text, replyToCommentId: reply?.id, alsoRepost: alsoCrossPost)
                onSuccess?()
                dismiss()
            case .repost(let item):
                try await holder.client.repost(item: item, text: text, alsoComment: alsoCrossPost)
                onSuccess?()
                dismiss()
            }
        } catch {
            coordinator.showToast(UserFriendlyMessages.sanitizeError(error, fallback: "发布失败，请稍后重试"))
        }
    }
}

private struct PickedPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
    let jpegData: Data
}
