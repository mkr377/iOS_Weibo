import ObjectiveC
import SwiftUI
import UIKit

// MARK: - Unified Value-Based Navigation Routes (Single Root NavigationStack per Tab)

enum AppRoute: Hashable {
    case statusDetail(FeedItem)
    case profile(String)
    case settings
    case relationList(uid: String, initialFollowers: Bool, screenName: String)
}

struct TabNavigationActions {
    var push: (AppRoute) -> Void = { _ in }
    var pop: () -> Void = {}
    var popToRoot: () -> Void = {}
}

private struct TabNavigationActionsKey: EnvironmentKey {
    static let defaultValue = TabNavigationActions()
}

extension EnvironmentValues {
    var tabNavigation: TabNavigationActions {
        get { self[TabNavigationActionsKey.self] }
        set { self[TabNavigationActionsKey.self] = newValue }
    }
}

struct AppRouteDestinationView: View {
    let route: AppRoute

    var body: some View {
        Group {
            switch route {
            case .statusDetail(let item):
                StatusDetailView(initialItem: item)
            case .profile(let uid):
                ProfileView(uid: uid)
            case .settings:
                SettingsView()
            case .relationList(let uid, let initialFollowers, let screenName):
                FollowFansListView(uid: uid, initialFollowers: initialFollowers, screenName: screenName)
            }
        }
        .enableNativeSwipeBack()
    }
}

// MARK: - Safe Native Edge-Swipe-Back Restorer (Never Overrides UINavigationController Methods)

@MainActor
private final class NavigationSwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController,
              gestureRecognizer === nav.interactivePopGestureRecognizer else {
            return false
        }
        guard nav.viewControllers.count > 1,
              nav.transitionCoordinator == nil,
              nav.presentedViewController == nil else {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let nav = navigationController,
              gestureRecognizer === nav.interactivePopGestureRecognizer else {
            return false
        }
        return otherGestureRecognizer is UIPanGestureRecognizer
    }
}

private struct NavigationSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> HelperViewController {
        HelperViewController()
    }

    func updateUIViewController(_ uiViewController: HelperViewController, context: Context) {
        uiViewController.attachIfNeeded()
    }

    final class HelperViewController: UIViewController {
        private static var assocKey: UInt8 = 0

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard let nav = resolveNavigationController() else { return }
            if let transition = nav.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.attachIfNeeded()
                }
                return
            }
            guard let popGesture = nav.interactivePopGestureRecognizer else { return }

            let delegate: NavigationSwipeBackDelegate
            if let existing = objc_getAssociatedObject(nav, &Self.assocKey) as? NavigationSwipeBackDelegate {
                delegate = existing
            } else {
                let created = NavigationSwipeBackDelegate(navigationController: nav)
                objc_setAssociatedObject(nav, &Self.assocKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                delegate = created
            }
            delegate.navigationController = nav

            if popGesture.delegate !== delegate {
                popGesture.delegate = delegate
            }
            if !popGesture.isEnabled {
                popGesture.isEnabled = true
            }
        }

        private func resolveNavigationController() -> UINavigationController? {
            if let nav = navigationController {
                return nav
            }
            var current = parent
            while let vc = current {
                if let nav = vc as? UINavigationController {
                    return nav
                }
                if let nav = vc.navigationController {
                    return nav
                }
                current = vc.parent
            }
            return nil
        }
    }
}

extension View {
    /// Safely re-enables UIKit's edge-swipe-back gesture on a SwiftUI `NavigationStack`
    /// whose system navigation bar is hidden via `.toolbar(.hidden, for: .navigationBar)`.
    func enableNativeSwipeBack() -> some View {
        background(
            NavigationSwipeBackEnabler()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }
}
