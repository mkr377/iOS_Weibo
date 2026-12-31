import SwiftUI
import Observation

@Observable
@MainActor
final class AppCoordinator {
    var selectedTab: MainTab = .home
    var timelineSelection: TimelineSelection = .builtIn(.following)
    var customGroups: [TimelineGroup] = []
    var timelineMenuExpanded: Bool = false

    var isTabBarHiddenByScroll: Bool = false
    private(set) var tabNavDepth: [MainTab: Int] = [:]

    var showLoginSheet: Bool = false
    var addingSecondaryAccount: Bool = false
    var reloginMode: Bool = false

    var showAuthExpiredAlert: Bool = false
    var authExpiredBannerVisible: Bool = false
    var authExpiredMessage: String = "当前微博登录授权已失效，请重新登录以继续浏览和互动。"
    private var authExpiredAlertShownForEpoch: Int?

    var galleryPresentation: GalleryPresentation?
    var hiddenGallerySource: GallerySourceIdentity?

    var videoPresentation: VideoPresentation?
    var hiddenVideoSourceGroupId: String?

    var pendingSearchTopic: String?
    var homeScrollToTopTrigger: Int = 0
    var homeRefreshTrigger: Int = 0
    var profileRefreshTrigger: Int = 0

    var toastMessage: String?
    private var lastToastText: String?
    private var lastToastAt: Date = .distantPast
    private var toastDismissTask: Task<Void, Never>?

    var shouldShowBottomBar: Bool {
        tabNavDepth[selectedTab, default: 0] == 0 && !isTabBarHiddenByScroll
    }

    func setNavigationDepth(_ depth: Int, for tab: MainTab) {
        let clamped = max(0, depth)
        if tabNavDepth[tab, default: 0] != clamped {
            tabNavDepth[tab] = clamped
        }
    }

    init() {
        restoreLastSelection()
    }

    func selectTimeline(_ selection: TimelineSelection) {
        timelineSelection = selection
        timelineMenuExpanded = false
        selectedTab = .home
        if let data = try? JSONEncoder().encode(selection) {
            UserDefaults.standard.set(data, forKey: "last_timeline_selection_v1")
        }
    }

    func openTopicSearch(_ topic: String) {
        let cleaned = topic.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines))
        guard !cleaned.isEmpty else { return }
        timelineMenuExpanded = false
        pendingSearchTopic = cleaned
        selectedTab = .search
    }

    func openLogin(addingSecondary: Bool = false, relogin: Bool = false) {
        addingSecondaryAccount = addingSecondary
        reloginMode = relogin
        showAuthExpiredAlert = false
        showLoginSheet = true
    }

    func openRelogin() {
        openLogin(addingSecondary: false, relogin: true)
    }

    func handleAuthExpired(reason: String? = nil, sessionEpoch: Int, hasActiveAccount: Bool) {
        guard hasActiveAccount else { return }
        if showLoginSheet { return }
        authExpiredBannerVisible = true
        timelineMenuExpanded = false
        if authExpiredAlertShownForEpoch != sessionEpoch {
            authExpiredAlertShownForEpoch = sessionEpoch
            showAuthExpiredAlert = true
        }
    }

    func dismissAuthExpiredAlert() {
        showAuthExpiredAlert = false
    }

    func clearAuthExpiredNotice() {
        showAuthExpiredAlert = false
        authExpiredBannerVisible = false
        authExpiredAlertShownForEpoch = nil
        reloginMode = false
    }

    func openGallery(
        images: [FeedImage],
        index: Int,
        sourceCollector: GalleryBoundsCollector? = nil,
        cornerRadius: CGFloat? = nil
    ) {
        guard !images.isEmpty else { return }
        let clampedIndex = min(max(index, 0), images.count - 1)
        videoPresentation = nil
        hiddenVideoSourceGroupId = nil
        InlineVideoPlaybackManager.shared.stopAll()
        if timelineMenuExpanded {
            timelineMenuExpanded = false
        }
        let initialRect = sourceCollector?.currentGlobalFrame(for: clampedIndex)
        let radius = cornerRadius ?? sourceCollector?.cornerRadius ?? 8
        galleryPresentation = GalleryPresentation(
            images: images,
            initialIndex: clampedIndex,
            sourceCollector: sourceCollector,
            initialSourceRect: initialRect,
            sourceCornerRadius: radius
        )
    }

    func openVideo(_ presentation: VideoPresentation) {
        galleryPresentation = nil
        hiddenGallerySource = nil
        if timelineMenuExpanded {
            timelineMenuExpanded = false
        }
        if let groupId = presentation.sourceCollector?.groupId,
           presentation.initialSourceRect != nil {
            hiddenVideoSourceGroupId = groupId
        }
        videoPresentation = presentation
    }

    func setHiddenVideoSource(groupId: String?) {
        if hiddenVideoSourceGroupId != groupId {
            hiddenVideoSourceGroupId = groupId
        }
    }

    func isVideoSourceHidden(groupId: String) -> Bool {
        hiddenVideoSourceGroupId == groupId
    }

    func finishVideoDismiss(id: UUID) {
        guard videoPresentation?.id == id else { return }
        hiddenVideoSourceGroupId = nil
        videoPresentation = nil
    }

    func setHiddenGallerySource(groupId: String?, index: Int?) {
        if let groupId, let index {
            let next = GallerySourceIdentity(groupId: groupId, index: index)
            if hiddenGallerySource != next {
                hiddenGallerySource = next
            }
        } else if hiddenGallerySource != nil {
            hiddenGallerySource = nil
        }
    }

    func isGallerySourceHidden(groupId: String, index: Int) -> Bool {
        hiddenGallerySource?.groupId == groupId && hiddenGallerySource?.index == index
    }

    func finishGalleryDismiss(id: UUID) {
        guard galleryPresentation?.id == id else { return }
        hiddenGallerySource = nil
        galleryPresentation = nil
    }

    func showToast(_ rawMessage: String, isLoggedIn: Bool = true, allowWhenSignedOut: Bool = false) {
        let clean = UserFriendlyMessages.sanitize(rawMessage, fallback: rawMessage)
        guard !clean.isEmpty else { return }
        if showAuthExpiredAlert && UserFriendlyMessages.isAuthRelatedMessage(clean) {
            return
        }
        if !isLoggedIn && !allowWhenSignedOut { return }
        let now = Date()
        if lastToastText == clean && now.timeIntervalSince(lastToastAt) < 4.0 {
            return
        }
        lastToastText = clean
        lastToastAt = now
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = clean
        }
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.2)) {
                    self?.toastMessage = nil
                }
            }
        }
    }

    func refreshGroupsIfNeeded(client: WeiboClient, uid: String?) async {
        guard let uid, !uid.isEmpty else {
            customGroups = []
            return
        }
        if customGroups.isEmpty {
            customGroups = TimelineCacheStore.shared.readGroups(uid: uid)
        }
        if let loaded = try? await client.loadTimelineGroups() {
            customGroups = loaded
            TimelineCacheStore.shared.writeGroups(loaded, uid: uid)
            if case .customGroup(let activeGroup) = timelineSelection,
               !loaded.contains(where: { $0.id == activeGroup.id }) {
                selectTimeline(.builtIn(.following))
            }
        }
    }

    func resetForAccountChange(uid: String?) {
        clearAuthExpiredNotice()
        timelineMenuExpanded = false
        isTabBarHiddenByScroll = false
        tabNavDepth = [:]
        galleryPresentation = nil
        hiddenGallerySource = nil
        videoPresentation = nil
        hiddenVideoSourceGroupId = nil
        if let uid, !uid.isEmpty {
            customGroups = TimelineCacheStore.shared.readGroups(uid: uid)
        } else {
            customGroups = []
            if case .customGroup = timelineSelection {
                timelineSelection = .builtIn(.following)
            }
        }
    }

    private func restoreLastSelection() {
        if let data = UserDefaults.standard.data(forKey: "last_timeline_selection_v1"),
           let decoded = try? JSONDecoder().decode(TimelineSelection.self, from: data) {
            timelineSelection = decoded
        }
    }
}

// MARK: - Brand Login Prompt (Matches Original Clean Official Logo Prompt)

struct BrandLoginPrompt: View {
    let title: String
    let subtitle: String
    var actionLabel: String = "立即登录"
    let onLogin: () -> Void

    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            Image("AppBrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 12, x: 0, y: 5)

            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))

                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            }

            Button(action: onLogin) {
                Text(actionLabel)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.currentSwatch.readableForeground)
                    .padding(.horizontal, 34)
                    .padding(.vertical, 12)
                    .background(theme.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            Spacer()
            Spacer().frame(height: 52)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.background(colorScheme))
    }
}

// MARK: - Floating Capsule Toast Hint (Matches Original OpaqueHintCapsule)

struct FloatingHintCapsule: View {
    let message: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(message)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(colorScheme == .dark ? Color(hex: 0xF2F2F2) : Color(hex: 0x1A1A1A))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                Capsule()
                    .fill(.regularMaterial)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                lineWidth: 0.75
                            )
                    )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.10), radius: 12, x: 0, y: 4)
    }
}
