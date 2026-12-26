import SwiftUI

struct ContentView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        @Bindable var coordinator = coordinator

        ZStack(alignment: .bottom) {
            // Hidden 1x1 desktop weibo.com session bridge (keeps .weibo.com cookies fresh & powers fallback fetch)
            WeiboDesktopBridgeHostView(bridge: holder.client.desktopBridge)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Keep top-level tab states alive so switching tabs preserves scroll position
            ZStack {
                HomeTimelineView()
                    .opacity(coordinator.selectedTab == .home ? 1 : 0)
                    .allowsHitTesting(coordinator.selectedTab == .home)

                if theme.showMessagesTab {
                    MessagesWebView()
                        .opacity(coordinator.selectedTab == .messages ? 1 : 0)
                        .allowsHitTesting(coordinator.selectedTab == .messages)
                }

                SearchView()
                    .opacity(coordinator.selectedTab == .search ? 1 : 0)
                    .allowsHitTesting(coordinator.selectedTab == .search)

                if theme.showComposeTab {
                    ComposeView(mode: .status, isEmbeddedTab: true)
                        .opacity(coordinator.selectedTab == .compose ? 1 : 0)
                        .allowsHitTesting(coordinator.selectedTab == .compose)
                }

                MineTabContainer()
                    .opacity(coordinator.selectedTab == .mine ? 1 : 0)
                    .allowsHitTesting(coordinator.selectedTab == .mine)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Long-press Home timeline & custom groups frosted menu
            if coordinator.timelineMenuExpanded {
                TimelineMenuOverlay(
                    selection: coordinator.timelineSelection,
                    customGroups: coordinator.customGroups,
                    onSelect: { selection in
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            coordinator.selectTimeline(selection)
                        }
                    },
                    onDismiss: {
                        withAnimation(.easeOut(duration: 0.18)) {
                            coordinator.timelineMenuExpanded = false
                        }
                    }
                )
                .zIndex(40)
            }

            // Floating iOS Liquid Frosted Bottom Capsule Bar (kept mounted so backdrop blur animates smoothly without flashing)
            let showBottomBar = coordinator.shouldShowBottomBar
            LiquidTabBar(
                selectedTab: $coordinator.selectedTab,
                visibleTabs: theme.visibleTabs,
                timelineLabel: coordinator.timelineSelection.label,
                isMenuExpanded: coordinator.timelineMenuExpanded,
                onTapTab: { tab in
                    if coordinator.timelineMenuExpanded {
                        withAnimation(.easeOut(duration: 0.18)) {
                            coordinator.timelineMenuExpanded = false
                        }
                    }
                    if tab == .home && coordinator.selectedTab == .home {
                        coordinator.homeScrollToTopTrigger += 1
                    } else {
                        InlineVideoPlaybackManager.shared.stopAll()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            coordinator.selectedTab = tab
                        }
                    }
                },
                onLongPressHome: {
                    guard accountStore.isLoggedIn else { return }
                    if coordinator.selectedTab != .home {
                        coordinator.selectedTab = .home
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                        coordinator.timelineMenuExpanded.toggle()
                    }
                    Task {
                        await coordinator.refreshGroupsIfNeeded(
                            client: holder.client,
                            uid: accountStore.activeUid
                        )
                    }
                }
            )
            .offset(y: showBottomBar ? 0 : 130)
            .scaleEffect(showBottomBar ? 1.0 : 0.95, anchor: .bottom)
            .opacity(showBottomBar ? 1.0 : 0.0)
            .allowsHitTesting(showBottomBar)
            .accessibilityHidden(!showBottomBar)
            .animation(
                showBottomBar
                    ? .spring(response: 0.38, dampingFraction: 0.84)
                    : .easeOut(duration: 0.22),
                value: showBottomBar
            )
            .zIndex(30)

            // Top floating hint capsule (matches original OpaqueHintCapsule)
            if let message = coordinator.toastMessage {
                VStack {
                    FloatingHintCapsule(message: message)
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(60)
            }

            // Fullscreen transparent root-level image gallery overlay (source-rect zoom + live-background drag dismiss)
            if let presentation = coordinator.galleryPresentation {
                ImageGalleryView(presentation: presentation)
                    .id(presentation.id)
                    .ignoresSafeArea()
                    .zIndex(100)
            }

            // Fullscreen transparent root-level video overlay (source-rect zoom + seamless player handoff + drag dismiss)
            if let videoPresentation = coordinator.videoPresentation {
                FullscreenVideoOverlayView(presentation: videoPresentation)
                    .id(videoPresentation.id)
                    .ignoresSafeArea()
                    .zIndex(101)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(isPresented: $coordinator.showLoginSheet) {
            AccountLoginView(addingSecondaryAccount: coordinator.addingSecondaryAccount) {
                coordinator.homeRefreshTrigger += 1
            }
        }
        .task(id: accountStore.sessionEpoch) {
            holder.client.resetSessionCache()
            if let cookie = accountStore.activeAccount?.cookieHeader, accountStore.isLoggedIn {
                await accountStore.syncCookieHeaderToWKWebView(cookie)
            }
        }
    }
}

private struct MineTabContainer: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var navPath: [AppRoute] = []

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
                navPath.removeAll()
            }
        )
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if let uid = accountStore.activeUid, accountStore.isLoggedIn {
                    ProfileView(uid: uid, isCurrentUser: true)
                } else {
                    ZStack(alignment: .topTrailing) {
                        BrandLoginPrompt(
                            title: "登录查看个人主页",
                            subtitle: "登录后可查看你的微博、相册、视频、赞过与多账号管理"
                        ) {
                            coordinator.openLogin(addingSecondary: false)
                        }

                        Button {
                            navPath.append(.settings)
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(AppPalette.primaryText(colorScheme))
                                .frame(width: 40, height: 40)
                                .background(AppPalette.surface(colorScheme).opacity(0.9), in: Circle())
                                .shadow(color: .black.opacity(0.08), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 12)
                        .padding(.trailing, 16)
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
            .enableNativeSwipeBack()
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteDestinationView(route: route)
            }
        }
        .environment(\.tabNavigation, navActions)
        .onChange(of: navPath.count) { _, newCount in
            coordinator.setNavigationDepth(newCount, for: .mine)
        }
        .onChange(of: accountStore.sessionEpoch) { _, _ in
            navPath = []
            coordinator.setNavigationDepth(0, for: .mine)
        }
    }
}
