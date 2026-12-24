import SwiftUI
import WebKit

struct AccountLoginView: View {
    var onLoginSuccess: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder

    @State private var statusText = "请在下方完成微博登录，成功后会自动保存账号"
    @State private var isChecking = false
    @State private var reloadToken = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if isChecking { ProgressView().scaleEffect(0.8) }
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("完成检查") {
                        Task { await captureCookiesAndVerify() }
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(isChecking)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))

                LoginWKWebView(
                    url: URL(string: WeiboEndpoints.passportLogin)!,
                    reloadToken: reloadToken
                ) { _ in
                    Task { await captureCookiesAndVerify(silent: true) }
                }
            }
            .navigationTitle("微博登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }

    private func captureCookiesAndVerify(silent: Bool = false) async {
        guard !isChecking else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let header = WeiboAccountStore.buildCookieHeader(from: cookies)
        guard WeiboAccountStore.hasAuthenticatedCookie(header) else {
            if !silent {
                statusText = "尚未检测到登录态，请先完成登录再点击「完成检查」"
            }
            return
        }

        isChecking = true
        statusText = "检测到登录态，正在同步账号信息…"
        do {
            let info = try await holder.client.fetchCurrentUserConfig(cookie: header)
            accountStore.upsertAccount(
                uid: info.uid,
                screenName: info.screenName,
                avatarUrl: info.avatarUrl,
                cookieHeader: header
            )
            onLoginSuccess?()
            dismiss()
        } catch {
            statusText = "账号同步失败：\(error.localizedDescription)"
        }
        isChecking = false
    }
}

private struct LoginWKWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: UUID
    let onPageFinished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPageFinished: onPageFinished) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onPageFinished: (URL?) -> Void
        var lastReloadToken: UUID?

        init(onPageFinished: @escaping (URL?) -> Void) {
            self.onPageFinished = onPageFinished
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onPageFinished(webView.url)
        }
    }
}
