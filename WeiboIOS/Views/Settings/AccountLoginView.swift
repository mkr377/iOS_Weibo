import SwiftUI
import WebKit

// MARK: - 1:1 Port of Refined Original AccountLoginScreen (Official Logo + Auto Cookie Sync + Offline Retry)

struct AccountLoginView: View {
    var addingSecondaryAccount: Bool = false
    var onLoginSuccess: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var loadProgress: Double = 0.0
    @State private var canGoBack = false
    @State private var pageError: String?
    @State private var isVerifying = false
    @State private var isSyncingCrossDomain = false
    @State private var statusBanner: String?

    @State private var webCommand = LoginWebCommand()
    @State private var crossDomainTriggered = false

    var body: some View {
        ZStack {
            AppPalette.background(colorScheme).ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                // Subtle 2pt progress bar
                if loadProgress > 0.02 && loadProgress < 0.99 || isSyncingCrossDomain {
                    ProgressView(value: isSyncingCrossDomain ? 0.85 : loadProgress)
                        .tint(theme.accentColor)
                        .frame(height: 2)
                } else {
                    Divider().overlay(AppPalette.divider(colorScheme).opacity(0.4))
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.system(size: 12.5))
                        .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(AppPalette.surfaceContainer(colorScheme))
                }

                ZStack {
                    LoginWKWebView(
                        initialURL: URL(string: WeiboEndpoints.passportLogin)!,
                        command: webCommand,
                        onProgress: { loadProgress = $0 },
                        onCanGoBack: { canGoBack = $0 },
                        onError: { msg in pageError = msg },
                        onPageFinished: { _ in
                            pageError = nil
                            Task { await checkCookiesAndFinalize(manual: false) }
                        }
                    )
                    .opacity(pageError == nil ? 1 : 0)

                    if let pageError {
                        offlineRetryView(message: pageError)
                    }
                }
            }

            if isVerifying {
                ZStack {
                    Color.black.opacity(0.28).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(theme.accentColor)
                            .scaleEffect(1.1)
                        Text("正在同步账号信息…")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AppPalette.primaryText(colorScheme))
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .task {
            // Prepare clean cookie jar when adding a fresh or secondary account
            await accountStore.clearWKWebViewSessionData()
            webCommand.loadInitial()
            await pollLoginCookies()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button {
                if !isVerifying && canGoBack {
                    webCommand.goBack()
                } else if !isVerifying {
                    dismiss()
                }
            } label: {
                Image(systemName: canGoBack ? "chevron.left" : "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .frame(width: 34, height: 36)
            }
            .buttonStyle(.plain)
            .disabled(isVerifying)

            Image("AppBrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(addingSecondaryAccount ? "添加微博账号" : "登录微博")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppPalette.primaryText(colorScheme))
                    .lineLimit(1)

                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                    Text("微博官方安全登录 · 完成后自动返回")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
            }

            Spacer(minLength: 4)

            Button {
                pageError = nil
                webCommand.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppPalette.secondaryText(colorScheme))
                    .frame(width: 34, height: 36)
            }
            .buttonStyle(.plain)
            .disabled(isVerifying)

            Button {
                Task { await checkCookiesAndFinalize(manual: true) }
            } label: {
                Text("完成")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.accentColor)
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.plain)
            .disabled(isVerifying)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppPalette.surface(colorScheme))
    }

    private func offlineRetryView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 36))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
            Text("登录页面加载失败")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AppPalette.primaryText(colorScheme))
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                pageError = nil
                webCommand.loadInitial()
            } label: {
                Text("重新加载")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.currentSwatch.readableForeground)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(theme.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.background(colorScheme))
    }

    private func pollLoginCookies() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled || isVerifying { continue }
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            if WeiboAccountStore.hasWeiboComSubCookie(in: cookies) {
                await checkCookiesAndFinalize(manual: false)
                if accountStore.isLoggedIn { break }
            } else if !crossDomainTriggered && WeiboAccountStore.hasAnyWeiboSessionCookie(in: cookies) {
                crossDomainTriggered = true
                isSyncingCrossDomain = true
                webCommand.loadURL(URL(string: WeiboEndpoints.home)!)
            }
        }
    }

    private func checkCookiesAndFinalize(manual: Bool) async {
        guard !isVerifying else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let header = WeiboAccountStore.buildCookieHeader(from: cookies)

        guard WeiboAccountStore.hasAuthenticatedCookie(header) else {
            if manual {
                if WeiboAccountStore.hasAnyWeiboSessionCookie(in: cookies) && !crossDomainTriggered {
                    crossDomainTriggered = true
                    isSyncingCrossDomain = true
                    statusBanner = "正在同步登录凭证，请稍候…"
                    webCommand.loadURL(URL(string: WeiboEndpoints.home)!)
                } else {
                    statusBanner = "请先在下方完成微博登录，再点击「完成」"
                }
            }
            return
        }

        isVerifying = true
        statusBanner = nil
        do {
            let info = try await holder.client.fetchCurrentUserConfig(cookie: header)
            holder.client.resetSessionCache()
            await accountStore.upsertAccount(
                uid: info.uid,
                screenName: info.screenName,
                avatarUrl: info.avatarUrl,
                cookieHeader: header
            )
            coordinator.resetForAccountChange(uid: info.uid)
            coordinator.showToast("已登录 \(info.screenName)", allowWhenSignedOut: true)
            onLoginSuccess?()
            dismiss()
        } catch {
            if manual {
                statusBanner = UserFriendlyMessages.sanitizeError(error, fallback: "登录校验未通过，请重试")
            }
        }
        isVerifying = false
        isSyncingCrossDomain = false
    }
}

@MainActor
private final class LoginWebCommand {
    weak var webView: WKWebView?
    let initialURL = URL(string: WeiboEndpoints.passportLogin)!

    func loadInitial() {
        webView?.load(URLRequest(url: initialURL))
    }

    func loadURL(_ url: URL) {
        webView?.load(URLRequest(url: url))
    }

    func reload() {
        if webView?.url != nil {
            webView?.reload()
        } else {
            loadInitial()
        }
    }

    func goBack() {
        webView?.goBack()
    }
}

private struct LoginWKWebView: UIViewRepresentable {
    let initialURL: URL
    let command: LoginWebCommand
    let onProgress: (Double) -> Void
    let onCanGoBack: (Bool) -> Void
    let onError: (String) -> Void
    let onPageFinished: (URL?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onProgress: onProgress,
            onCanGoBack: onCanGoBack,
            onError: onError,
            onPageFinished: onPageFinished
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(webView)
        command.webView = webView
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        command.webView = uiView
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onProgress: (Double) -> Void
        let onCanGoBack: (Bool) -> Void
        let onError: (String) -> Void
        let onPageFinished: (URL?) -> Void
        private var progressObs: NSKeyValueObservation?
        private var backObs: NSKeyValueObservation?

        init(
            onProgress: @escaping (Double) -> Void,
            onCanGoBack: @escaping (Bool) -> Void,
            onError: @escaping (String) -> Void,
            onPageFinished: @escaping (URL?) -> Void
        ) {
            self.onProgress = onProgress
            self.onCanGoBack = onCanGoBack
            self.onError = onError
            self.onPageFinished = onPageFinished
        }

        func observe(_ webView: WKWebView) {
            progressObs = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.onProgress(wv.estimatedProgress) }
            }
            backObs = webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in self?.onCanGoBack(wv.canGoBack) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onCanGoBack(webView.canGoBack)
            onPageFinished(webView.url)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.code == NSURLErrorCancelled { return }
            onError("请检查网络连接后重试")
        }
    }
}
