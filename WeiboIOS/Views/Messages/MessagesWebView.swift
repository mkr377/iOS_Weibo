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
                    reloadToken: reloadToken
                )
                .padding(.bottom, 76)
                .id(accountStore.sessionEpoch)
            } else {
                BrandLoginPrompt(
                    title: "登录后查看消息",
                    subtitle: "登录后即可查看私信、评论通知与互动提醒"
                ) {
                    coordinator.openLogin(addingSecondary: false)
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

    func makeCoordinator() -> Coordinator { Coordinator(darkMode: darkMode) }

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
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var darkMode: Bool
        var lastReloadToken: UUID?

        init(darkMode: Bool) {
            self.darkMode = darkMode
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let policy = WeiboWebViewGuard.handleNavigationAction(
                navigationAction,
                in: webView,
                switchToDesktopUAOnWeiboHome: false
            )
            decisionHandler(policy)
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
                webView.load(WeiboWebViewGuard.makeInternalRequest(url: url))
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
