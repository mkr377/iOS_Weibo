import SwiftUI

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
        case .status: return "分享新鲜事…"
        case .comment(_, let reply): return reply == nil ? "写下你的评论…" : "回复 @\(reply!.authorName)…"
        case .repost: return "说说你的想法…（留空将自动使用「转发微博」）"
        }
    }
}

struct ComposeView: View {
    let mode: ComposeMode
    var onSuccess: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    @State private var text = ""
    @State private var visibility: WeiboPostVisibility = .public
    @State private var alsoCrossPost = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .font(.body)
                        .frame(minHeight: 160)
                        .padding(.horizontal, 8)
                    if text.isEmpty {
                        Text(mode.placeholder)
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }

                Divider()

                switch mode {
                case .status:
                    HStack {
                        Menu {
                            ForEach(WeiboPostVisibility.allCases) { option in
                                Button {
                                    visibility = option
                                } label: {
                                    Label(option.label, systemImage: option == visibility ? "checkmark" : "lock.open")
                                }
                            }
                        } label: {
                            Label(visibility.label, systemImage: visibility == .public ? "globe" : "lock.fill")
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        Text("\(text.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)

                case .comment:
                    Toggle("同时转发", isOn: $alsoCrossPost)
                        .font(.subheadline)
                        .padding(.horizontal, 16)

                case .repost:
                    Toggle("同时评论", isOn: $alsoCrossPost)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }

                Spacer()
            }
            .padding(.top, 8)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "发送中…" : "发送") {
                        Task { await submit() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSubmitting || !canSubmit)
                }
            }
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .repost: return true
        case .status, .comment: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func submit() async {
        isSubmitting = true
        errorMessage = nil
        do {
            switch mode {
            case .status:
                try await holder.client.postStatus(content: text, visibility: visibility)
            case .comment(let item, let reply):
                try await holder.client.postComment(item: item, text: text, replyToCommentId: reply?.id, alsoRepost: alsoCrossPost)
            case .repost(let item):
                try await holder.client.repost(item: item, text: text, alsoComment: alsoCrossPost)
            }
            onSuccess?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isSubmitting = false
    }
}
