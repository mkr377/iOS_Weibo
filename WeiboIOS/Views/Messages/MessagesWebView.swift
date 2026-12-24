import SwiftUI
import WebKit

struct MessagesWebView: View {
    @Environment(WeiboAccountStore.self) private var accountStore

    var body: some View {
        NavigationStack {
            Group {
                if accountStore.isLoggedIn {
                    WeiboEmbeddedWebView(url: URL(string: "https://m.weibo.cn/message/")!)
                } else {
                    ContentUnavailableView(
                        "请先登录",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("消息页与当前账号共用登录态。")
                    )
                }
            }
            .navigationTitle("消息")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct WeiboEmbeddedWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
