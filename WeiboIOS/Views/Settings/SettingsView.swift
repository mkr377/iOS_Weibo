import SwiftUI

// MARK: - 1:1 Port of Original Card-Based Settings Screen (No Generic SwiftUI Form)

struct SettingsView: View {
    @Environment(\.tabNavigation) private var tabNavigation
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(ThemeSettings.self) private var theme
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(\.colorScheme) private var colorScheme

    @State private var accountExpanded = true
    @State private var glassExpanded = false
    @State private var imageExpanded = false
    @State private var typographyExpanded = false
    @State private var appearanceExpanded = false
    @State private var themeExpanded = false

    @State private var showLogoutConfirm = false
    @State private var pendingDeleteAccount: SavedAccount?
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        @Bindable var theme = theme

        VStack(spacing: 0) {
            // Original clean settings header with back button
            HStack {
                Button {
                    tabNavigation.pop()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("设置")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))

                Spacer()

                Color.clear.frame(width: 36, height: 36)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppPalette.background(colorScheme))

            ScrollView {
                VStack(spacing: 12) {
                    accountCard
                    toggleCard(
                        title: "自动隐藏底栏",
                        subtitle: "信息流向下滚动时自动收起底部导航栏",
                        isOn: $theme.autoHideTabBar
                    )
                    bottomBarTabsCard
                    bottomBarGlassCard
                    toggleCard(
                        title: "刷新后返回顶部",
                        subtitle: "下拉刷新完成后自动回到列表顶部",
                        isOn: $theme.refreshReturnToTop
                    )
                    toggleCard(
                        title: "浏览位置指示器",
                        subtitle: "滚动信息流时在屏幕右侧显示当前条数",
                        isOn: $theme.showFeedPositionIndicator
                    )
                    toggleCard(
                        title: "显示评论点赞数",
                        subtitle: "在评论列表右侧显示点赞数量",
                        isOn: $theme.showCommentLikes
                    )
                    toggleCard(
                        title: "后台播放声音",
                        subtitle: "切到后台时继续播放视频音频",
                        isOn: $theme.backgroundAudio
                    )
                    imageQualityCard
                    typographyCard
                    appearanceCard
                    themeColorCard
                    cacheCard
                    aboutCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 32)
            }
            .background(AppPalette.background(colorScheme))
        }
        .background(AppPalette.background(colorScheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            refreshCacheSize()
        }
        .alert("退出当前账号", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) {
                Task {
                    holder.client.resetSessionCache()
                    await accountStore.logoutCurrentAccount()
                    coordinator.resetForAccountChange(uid: nil)
                    coordinator.showToast("已退出登录", allowWhenSignedOut: true)
                    refreshCacheSize()
                }
            }
        } message: {
            Text("确定退出当前微博登录态吗？将清除本地登录凭证与首页缓存，重新登录即可恢复。")
        }
        .alert(
            pendingDeleteAccount?.uid == accountStore.activeUid ? "退出并移除账号" : "移除本地账号",
            isPresented: Binding(
                get: { pendingDeleteAccount != nil },
                set: { if !$0 { pendingDeleteAccount = nil } }
            )
        ) {
            Button("取消", role: .cancel) { pendingDeleteAccount = nil }
            Button("移除", role: .destructive) {
                guard let target = pendingDeleteAccount else { return }
                pendingDeleteAccount = nil
                Task {
                    holder.client.resetSessionCache()
                    await accountStore.removeAccount(uid: target.uid)
                    coordinator.resetForAccountChange(uid: accountStore.activeUid)
                    coordinator.showToast("已移除账号", allowWhenSignedOut: true)
                    refreshCacheSize()
                }
            }
        } message: {
            Text("仅清除本机保存的登录凭证与缓存，不会注销微博账号。")
        }
    }

    // MARK: - 1. Account Management Card

    private var accountCard: some View {
        let active = accountStore.activeAccount
        let isAuthExpired = accountStore.isCurrentSessionInvalidated && active != nil
        let status: String = {
            if isAuthExpired { return "授权已失效" }
            if accountStore.isLoggedIn && accountStore.accounts.count > 1 { return "\(accountStore.accounts.count) 个账号" }
            if accountStore.isLoggedIn { return "已登录" }
            if !accountStore.accounts.isEmpty { return "已退出" }
            return "未登录"
        }()
        let subtitle: String = {
            if let active {
                return isAuthExpired ? "\(active.screenName) · 登录状态已失效，请重新登录" : active.screenName
            }
            if !accountStore.accounts.isEmpty { return "已退出登录，点击可切换或重新登录" }
            return "登录微博以读取主页、信息流与评论"
        }()

        return settingsCard {
            expandableHeader(
                title: "账号管理",
                subtitle: subtitle,
                trailingText: status,
                trailingColor: isAuthExpired ? AppPalette.destructiveRed : nil,
                expanded: $accountExpanded
            )

            if accountExpanded {
                cardDivider

                VStack(spacing: 0) {
                    ForEach(accountStore.accounts) { account in
                        let isActive = account.uid == accountStore.activeUid
                        let isExpiredActive = isActive && isAuthExpired
                        HStack(spacing: 11) {
                            Button {
                                if isExpiredActive {
                                    coordinator.openRelogin()
                                } else {
                                    Task {
                                        holder.client.resetSessionCache()
                                        await accountStore.switchAccount(to: account.uid)
                                        coordinator.resetForAccountChange(uid: account.uid)
                                        coordinator.showToast("已切换至 \(account.screenName)")
                                    }
                                }
                            } label: {
                                HStack(spacing: 11) {
                                    WeiboAvatarView(urlString: account.avatarUrl, size: 36)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.screenName)
                                            .font(.system(size: 15, weight: isActive ? .semibold : .regular))
                                            .foregroundStyle(AppPalette.primaryText(colorScheme))
                                        Text(isExpiredActive ? "授权已失效，点击重新登录" : (isActive ? "当前使用中" : "点击切换账号"))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(
                                                isExpiredActive
                                                    ? AppPalette.destructiveRed
                                                    : (isActive ? theme.accentColor : AppPalette.secondaryText(colorScheme))
                                            )
                                    }
                                    Spacer()
                                    if isExpiredActive {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(AppPalette.destructiveRed)
                                    } else if isActive {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundStyle(theme.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                pendingDeleteAccount = account
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14))
                                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider
                    }

                    HStack(spacing: 12) {
                        Button {
                            if isAuthExpired {
                                coordinator.openRelogin()
                            } else {
                                coordinator.openLogin(addingSecondary: accountStore.isLoggedIn)
                            }
                        } label: {
                            Text(isAuthExpired ? "重新登录" : (accountStore.isLoggedIn ? "添加账号" : "立即登录"))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.currentSwatch.readableForeground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(theme.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        if accountStore.activeAccount != nil {
                            Button {
                                showLogoutConfirm = true
                            } label: {
                                Text("退出登录")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(AppPalette.destructiveRed)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(AppPalette.destructiveRed.opacity(0.11), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    // MARK: - 2. Bottom Bar Optional Tabs Card (Hide Messages & Compose)

    private var bottomBarTabsCard: some View {
        @Bindable var theme = theme
        return settingsCard {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("底部导航栏项目")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text("按需显示或隐藏「消息」与「写微博」入口")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                cardDivider

                Toggle("显示「消息」", isOn: $theme.showMessagesTab)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .tint(theme.accentColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .onChange(of: theme.showMessagesTab) { _, show in
                        if !show && coordinator.selectedTab == .messages {
                            coordinator.selectedTab = .home
                        }
                    }

                cardDivider

                Toggle("显示「写微博」", isOn: $theme.showComposeTab)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .tint(theme.accentColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .onChange(of: theme.showComposeTab) { _, show in
                        if !show && coordinator.selectedTab == .compose {
                            coordinator.selectedTab = .home
                        }
                    }
            }
        }
    }

    // MARK: - 3. Bottom Bar Liquid Glass Card (Exact Parity With Android SettingsBottomBarGlassCard)

    private var bottomBarGlassCard: some View {
        @Bindable var theme = theme

        return settingsCard {
            expandableHeader(
                title: "底栏 Liquid Glass",
                subtitle: "展开调整底栏磨砂和玻璃效果",
                trailingText: nil,
                expanded: $glassExpanded
            )

            if glassExpanded {
                cardDivider

                VStack(alignment: .leading, spacing: 14) {
                    glassSliderRow(
                        title: "磨砂效果",
                        value: $theme.bottomBarFrostAmount,
                        leftLabel: "透明",
                        rightLabel: "磨砂"
                    )

                    Rectangle()
                        .fill(AppPalette.divider(colorScheme).opacity(0.45))
                        .frame(height: 0.5)

                    glassSliderRow(
                        title: "玻璃效果",
                        value: $theme.bottomBarGlassAmount,
                        leftLabel: "无折射",
                        rightLabel: "强折射"
                    )

                    // Live preview of the floating bottom bar over sample feed text & color blocks
                    bottomBarGlassPreview
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
    }

    private func glassSliderRow(
        title: String,
        value: Binding<Double>,
        leftLabel: String,
        rightLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                Spacer()
                Text("\(Int((min(max(value.wrappedValue, 0), 1) * 100).rounded()))%")
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
            }

            HStack(spacing: 8) {
                Text(leftLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(width: 40, alignment: .leading)

                Slider(value: value, in: 0.0...1.0)
                    .tint(theme.accentColor)

                Text(rightLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }

    private var bottomBarGlassPreview: some View {
        ZStack {
            // Simulated colorful feed content underneath the glass bar
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.accentColor.opacity(0.75))
                    .frame(width: 64, height: 52)
                VStack(alignment: .leading, spacing: 5) {
                    Text("底栏玻璃实时预览 · 滑动上方滑块对比")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text("#微博热搜# @实时效果 0% 为透明，100% 为磨砂")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppPalette.topicBlue)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 80)
            .background(AppPalette.quotedBackground(colorScheme))

            // Live mini bottom bar using the exact LiquidGlassSurface
            HStack(spacing: 0) {
                ForEach(["最新微博", "搜索", "我的"], id: \.self) { label in
                    let isFirst = label == "最新微博"
                    VStack(spacing: 2) {
                        Image(isFirst ? "tab_home" : (label == "搜索" ? "tab_search" : "tab_mine"))
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 18, height: 18)
                        Text(label)
                            .font(.system(size: 9.5, weight: isFirst ? .semibold : .regular))
                    }
                    .foregroundStyle(isFirst ? theme.accentColor : (colorScheme == .dark ? Color(hex: 0xD0D0D0) : Color(hex: 0x111111)))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background {
                        if isFirst {
                            Capsule()
                                .fill(colorScheme == .light ? Color.black.opacity(0.075) : Color.white.opacity(0.13))
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 54)
            .background(
                LiquidGlassSurface(
                    cornerRadius: 27,
                    frostAmount: theme.bottomBarFrostAmount,
                    glassAmount: theme.bottomBarGlassAmount,
                    showShadow: true
                )
            )
            .padding(.horizontal, 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 4. Image Quality Card

    private var imageQualityCard: some View {
        settingsCard {
            expandableHeader(
                title: "图片清晰度",
                subtitle: theme.thumbnailQuality.subtitle,
                trailingText: theme.thumbnailQuality.label,
                expanded: $imageExpanded
            )
            if imageExpanded {
                cardDivider
                HStack(spacing: 10) {
                    ForEach(FeedThumbnailQuality.allCases) { q in
                        let selected = theme.thumbnailQuality == q
                        Button {
                            theme.thumbnailQuality = q
                        } label: {
                            Text(q.label)
                                .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? theme.currentSwatch.readableForeground : AppPalette.primaryText(colorScheme))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(selected ? theme.accentColor : AppPalette.surfaceContainer(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 5. Typography Card with Live Preview

    private var typographyCard: some View {
        @Bindable var theme = theme
        return settingsCard {
            expandableHeader(
                title: "正文排版",
                subtitle: "字号 \(String(format: "%.1f", theme.bodyFontSize)) · 行距 \(String(format: "%.1f", theme.bodyLineSpacing))",
                trailingText: nil,
                expanded: $typographyExpanded
            )
            if typographyExpanded {
                cardDivider
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("正文字号").font(.system(size: 13)).foregroundStyle(AppPalette.secondaryText(colorScheme))
                            Spacer()
                            Text("\(theme.bodyFontSize, specifier: "%.1f") pt")
                                .font(.system(size: 12.5).monospacedDigit())
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        }
                        Slider(value: $theme.bodyFontSize, in: 13.5...20.0, step: 0.5)
                            .tint(theme.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("正文行距").font(.system(size: 13)).foregroundStyle(AppPalette.secondaryText(colorScheme))
                            Spacer()
                            Text("\(theme.bodyLineSpacing, specifier: "%.1f")")
                                .font(.system(size: 12.5).monospacedDigit())
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        }
                        Slider(value: $theme.bodyLineSpacing, in: 2.0...9.0, step: 0.5)
                            .tint(theme.accentColor)
                    }

                    // Live Typography Preview Box
                    RichTextView(
                        text: "植物早于人类存在亿万年，早已深谙生存之道。 #阅读排版预览# @微博小助手",
                        urlEntities: [],
                        fontSize: theme.bodyFontSize,
                        lineSpacing: theme.bodyLineSpacing
                    )
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppPalette.quotedBackground(colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(14)
            }
        }
    }

    // MARK: - 6. Appearance Card

    private var appearanceCard: some View {
        settingsCard {
            expandableHeader(
                title: "外观模式",
                subtitle: "浅色、深色或跟随系统自动切换",
                trailingText: theme.appearance.label,
                expanded: $appearanceExpanded
            )
            if appearanceExpanded {
                cardDivider
                HStack(spacing: 10) {
                    ForEach(AppearanceMode.allCases) { mode in
                        let selected = theme.appearance == mode
                        Button {
                            theme.appearance = mode
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? theme.currentSwatch.readableForeground : AppPalette.primaryText(colorScheme))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(selected ? theme.accentColor : AppPalette.surfaceContainer(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 7. 20-Color Morandi + Vivid Theme Swatch Grid Card

    private var themeColorCard: some View {
        settingsCard {
            expandableHeader(
                title: "主题颜色",
                subtitle: "莫兰迪低饱和与鲜艳主题色",
                trailingText: theme.currentSwatch.name,
                expanded: $themeExpanded
            )
            if themeExpanded {
                cardDivider
                VStack(alignment: .leading, spacing: 14) {
                    swatchSection(title: "莫兰迪柔和", swatches: ThemeSwatch.morandiColors)
                    swatchSection(title: "鲜艳主题", swatches: ThemeSwatch.vividColors)
                }
                .padding(16)
            }
        }
    }

    private func swatchSection(title: String, swatches: [ThemeSwatch]) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: 5)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(swatches) { swatch in
                    let isSelected = theme.selectedSwatchId == swatch.id
                    Circle()
                        .fill(swatch.color)
                        .frame(width: 38, height: 38)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    isSelected ? swatch.readableForeground.opacity(0.9) : Color.white.opacity(0.5),
                                    lineWidth: isSelected ? 1.8 : 0.8
                                )
                        }
                        .overlay {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(swatch.readableForeground)
                            }
                        }
                        .onTapGesture {
                            theme.selectedSwatchId = swatch.id
                        }
                }
            }
        }
    }

    // MARK: - 8. Cache Management & About Cards

    private var cacheCard: some View {
        settingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地缓存")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text("图片与信息流缓存：\(formatBytes(cacheBytes))")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                Spacer()
                Button {
                    WeiboImageLoader.shared.clearAll()
                    TimelineCacheStore.shared.clearAll()
                    refreshCacheSize()
                    coordinator.showToast("缓存已清理", allowWhenSignedOut: true)
                } label: {
                    Text("清理")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(theme.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
    }

    private var appVersionLabel: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = (info?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildVersion = (info?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (shortVersion.isEmpty, buildVersion.isEmpty) {
        case (false, false):
            return "\(shortVersion) (Build \(buildVersion))"
        case (false, true):
            return shortVersion
        case (true, false):
            return "Build \(buildVersion)"
        case (true, true):
            return "未知"
        }
    }

    private var aboutCard: some View {
        settingsCard {
            HStack(spacing: 12) {
                Image("AppBrandIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("微博 iOS 极简版")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text("版本 \(appVersionLabel) · 登录凭证仅存于本机钥匙串")
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
    }

    // MARK: - Shared Card Building Blocks

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity)
        .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(AppPalette.divider(colorScheme).opacity(0.45))
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }

    private func expandableHeader(
        title: String,
        subtitle: String,
        trailingText: String?,
        trailingColor: Color? = nil,
        expanded: Binding<Bool>
    ) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) {
                expanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .lineLimit(1)
                }
                Spacer()
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 13, weight: trailingColor != nil ? .semibold : .regular))
                        .foregroundStyle(trailingColor ?? AppPalette.secondaryText(colorScheme))
                }
                Image("ic_chevron_down")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleCard(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        settingsCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(AppPalette.primaryText(colorScheme))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                }
                Spacer()
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .tint(theme.accentColor)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func refreshCacheSize() {
        cacheBytes = WeiboImageLoader.shared.diskCacheSizeBytes() + TimelineCacheStore.shared.diskSizeBytes()
    }

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }
}
