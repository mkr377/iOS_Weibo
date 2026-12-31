import SwiftUI
import Observation

@Observable
@MainActor
final class WeiboClientHolder {
    let client: WeiboClient
    init(accountStore: WeiboAccountStore) {
        self.client = WeiboClient(accountStore: accountStore)
    }
}

@main
struct WeiboIOSApp: App {
    @State private var accountStore: WeiboAccountStore
    @State private var clientHolder: WeiboClientHolder
    @State private var coordinator: AppCoordinator
    @State private var theme = ThemeSettings()

    init() {
        let store = WeiboAccountStore()
        let coord = AppCoordinator()
        store.onAuthExpired = { [weak store, weak coord] reason in
            guard let store, let coord else { return }
            coord.handleAuthExpired(
                reason: reason,
                sessionEpoch: store.sessionEpoch,
                hasActiveAccount: store.activeAccount != nil
            )
        }
        _accountStore = State(initialValue: store)
        _clientHolder = State(initialValue: WeiboClientHolder(accountStore: store))
        _coordinator = State(initialValue: coord)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(accountStore)
                .environment(clientHolder)
                .environment(coordinator)
                .environment(theme)
                .tint(theme.accentColor)
                .preferredColorScheme(theme.appearance.colorScheme)
        }
    }
}
