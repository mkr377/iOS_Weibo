import SwiftUI

struct ContentView: View {
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme

    @State private var selectedTab: MainTab = .home
    @State private var selectedKind: TimelineKind = .following
    @State private var showCompose = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch selectedTab {
                case .home:
                    HomeTimelineView(selectedKind: $selectedKind)
                case .messages:
                    MessagesWebView()
                case .search:
                    SearchView()
                case .compose:
                    HomeTimelineView(selectedKind: $selectedKind)
                case .mine:
                    NavigationStack {
                        if let uid = accountStore.activeUid ?? accountStore.activeAccount?.uid, !uid.isEmpty {
                            ProfileView(uid: uid, isCurrentUser: true)
                        } else {
                            SettingsView()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            LiquidTabBar(
                selectedTab: $selectedTab,
                selectedKind: $selectedKind,
                onCompose: { showCompose = true }
            )
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sheet(isPresented: $showCompose) {
            ComposeView(mode: .status)
        }
    }
}
