import UIKit

/// Restores the native iOS edge-swipe-back gesture (`interactivePopGestureRecognizer`)
/// for SwiftUI `NavigationStack` pages that hide the system navigation bar via
/// `.toolbar(.hidden, for: .navigationBar)`.
extension UINavigationController: UIGestureRecognizerDelegate {
    open override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    open override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if interactivePopGestureRecognizer?.delegate !== self {
            interactivePopGestureRecognizer?.delegate = self
        }
        interactivePopGestureRecognizer?.isEnabled = viewControllers.count > 1
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}
