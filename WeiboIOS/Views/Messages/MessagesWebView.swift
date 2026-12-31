import SwiftUI
import WebKit

struct MessagesWebView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var reloadToken = UUID()

    var body: some View {
        ZStack {
            AppPalette.background(colorScheme).ignoresSafeArea()

            if accountStore.isLoggedIn {
                WeiboEmbeddedWebView(
                    url: URL(string: "https://m.weibo.cn/message/")!,
                    darkMode: colorScheme == .dark,
                    reloadToken: reloadToken,
                    onAuthExpired: { reason in
                        accountStore.markCurrentSessionAuthExpired(reason: reason)
                    }
                )
                .padding(.bottom, 76)
                .id("\(accountStore.sessionEpoch)-\(accountStore.isLoggedIn)")
            } else {
                let isAuthExpired = accountStore.isCurrentSessionInvalidated && accountStore.activeAccount != nil
                BrandLoginPrompt(
                    title: isAuthExpired ? "微博授权已失效" : "登录后查看消息",
                    subtitle: isAuthExpired
                        ? "当前账号的登录凭证已过期，重新登录后即可继续查看私信、评论通知与互动提醒"
                        : "登录后即可查看私信、评论通知与互动提醒",
                    actionLabel: isAuthExpired ? "重新登录" : "立即登录"
                ) {
                    if isAuthExpired {
                        coordinator.openRelogin()
                    } else {
                        coordinator.openLogin(addingSecondary: false)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct WeiboEmbeddedWebView: UIViewRepresentable {
    let url: URL
    let darkMode: Bool
    let reloadToken: UUID
    let onAuthExpired: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(darkMode: darkMode, onAuthExpired: onAuthExpired)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WeiboWebViewGuard.makeGuardedConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.load(WeiboWebViewGuard.makeInternalRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.darkMode = darkMode
        context.coordinator.onAuthExpired = onAuthExpired
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.reload()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var darkMode: Bool
        var onAuthExpired: (String) -> Void
        var lastReloadToken: UUID?
        private var didReportAuthExpired = false

        init(darkMode: Bool, onAuthExpired: @escaping (String) -> Void) {
            self.darkMode = darkMode
            self.onAuthExpired = onAuthExpired
        }

        private func triggerAuthExpiredIfNeeded(reason: String) {
            guard !didReportAuthExpired else { return }
            didReportAuthExpired = true
            onAuthExpired(reason)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let targetUrl = navigationAction.request.url,
               navigationAction.targetFrame?.isMainFrame ?? true,
               WeiboAuthDetection.isLoginRedirectUrl(targetUrl.absoluteString) {
                triggerAuthExpiredIfNeeded(reason: "messages-webview-login-redirect")
                decisionHandler(.cancel)
                return
            }
            let policy = WeiboWebViewGuard.handleNavigationAction(
                navigationAction,
                in: webView,
                switchToDesktopUAOnWeiboHome: false
            )
            decisionHandler(policy)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if let url = webView.url, WeiboAuthDetection.isLoginRedirectUrl(url.absoluteString) {
                webView.stopLoading()
                triggerAuthExpiredIfNeeded(reason: "messages-webview-server-login-redirect")
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                if WeiboAuthDetection.isLoginRedirectUrl(url.absoluteString) {
                    triggerAuthExpiredIfNeeded(reason: "messages-webview-popup-login-redirect")
                    return nil
                }
                webView.load(WeiboWebViewGuard.makeInternalRequest(url: url))
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let url = webView.url, WeiboAuthDetection.isLoginRedirectUrl(url.absoluteString) {
                triggerAuthExpiredIfNeeded(reason: "messages-webview-finish-login-redirect")
                return
            }
            guard darkMode else { return }
            let js = """
            (function(){
              var id='weibo-ios-dark-style';
              if(!document.getElementById(id)){
                var s=document.createElement('style');
                s.id=id;
                s.innerHTML='html{filter:invert(0.92) hue-rotate(180deg);background:#121212!important;}img,video{filter:invert(1) hue-rotate(180deg);}';
                document.head.appendChild(s);
              }
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
