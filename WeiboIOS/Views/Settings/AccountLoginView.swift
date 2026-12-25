import SwiftUI
import WebKit

// MARK: - Shared Anti-App-Jump Helpers for WKWebView (Blocks sinaweibo:// & iOS Universal Links)

enum WeiboWebViewGuard {
    static let internalHeaderKey = "X-WeiboIOS-InApp"
    static let universalLinkHosts: Set<String> = [
        "weibo.com",
        "www.weibo.com",
        "m.weibo.cn",
        "weibo.cn",
        "h5.sinaimg.cn",
        "t.cn",
    ]

    static let antiJumpUserScriptSource = """
    (function() {
      var blockedSchemes = /^(sinaweibo|weibointernational|weibo|itms-apps|itms-appss|itmss|weixin|alipays):/i;
      var origOpen = window.open;
      window.open = function(url) {
        if (typeof url === 'string' && blockedSchemes.test(url.trim())) {
          return null;
        }
        return origOpen ? origOpen.apply(this, arguments) : null;
      };
      var origCreate = document.createElement.bind(document);
      document.createElement = function(tag) {
        var el = origCreate(tag);
        if (String(tag).toLowerCase() === 'iframe') {
          var desc = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, 'src');
          if (desc && desc.set) {
            Object.defineProperty(el, 'src', {
              get: function() { return desc.get.call(this); },
              set: function(v) {
                if (typeof v === 'string' && blockedSchemes.test(v.trim())) {
                  return;
                }
                desc.set.call(this, v);
              }
            });
          }
        }
        return el;
      };
    })();
    """

    static func makeGuardedConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let script = WKUserScript(
            source: antiJumpUserScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(script)
        return config
    }

    static func makeInternalRequest(url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("1", forHTTPHeaderField: internalHeaderKey)
        return req
    }

    static func makeInternalRequest(from original: URLRequest) -> URLRequest {
        var req = original
        req.setValue("1", forHTTPHeaderField: internalHeaderKey)
        return req
    }

    /// Evaluates navigation policy so WKWebView never jumps out to the official Weibo app or App Store.
    /// Returns true if navigation was intercepted & handled manually (caller should cancel).
    @MainActor
    static func handleNavigationAction(
        _ navigationAction: WKNavigationAction,
        in webView: WKWebView,
        switchToDesktopUAOnWeiboHome: Bool
    ) -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else {
            return .allow
        }
        let scheme = (url.scheme ?? "").lowercased()
        let allowedSchemes: Set<String> = ["http", "https", "about", "blob", "data"]
        guard allowedSchemes.contains(scheme) else {
            // Block sinaweibo://, weibointernational://, itms-apps://, etc.
            return .cancel
        }

        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()

        // Block App Store and official "open in Weibo app" download bounce pages
        if host == "apps.apple.com" || host == "itunes.apple.com"
            || path.contains("/feature/downloadapp")
            || path.contains("/download") && host.contains("weibo")
        {
            return .cancel
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let method = (navigationAction.request.httpMethod ?? "GET").uppercased()
        let alreadyInternal = navigationAction.request.value(forHTTPHeaderField: internalHeaderKey) == "1"

        if isMainFrame && method == "GET" && !alreadyInternal {
            let isUniversalLinkHost = universalLinkHosts.contains(host)
                || (host.hasSuffix(".weibo.com") && host != "passport.weibo.com")
                || (host.hasSuffix(".weibo.cn") && host != "passport.weibo.cn")
            let isLinkClick = navigationAction.navigationType == .linkActivated

            // Programmatic webView.load() never triggers iOS Universal Links to launch the official app.
            if isLinkClick || isUniversalLinkHost {
                if switchToDesktopUAOnWeiboHome && (host == "weibo.com" || host == "www.weibo.com") {
                    webView.customUserAgent = WeiboClient.desktopUserAgent
                }
                webView.load(makeInternalRequest(from: navigationAction.request))
                return .cancel
            }
        }

        // Open target="_blank" links inside the same WKWebView instead of leaving the app
        if navigationAction.targetFrame == nil && method == "GET" {
            webView.load(makeInternalRequest(from: navigationAction.request))
            return .cancel
        }

        return .allow
    }
}

// MARK: - 1:1 Port of Refined Original AccountLoginScreen (Official Logo + Anti-App-Jump + Auto Cookie Sync)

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
    @State private var lastAutoTriedCookieSignature: String = ""
    @State private var pageFinishRetryUsed = false
    @State private var loginCompleted = false

    var body: some View {
        ZStack {
            AppPalette.background(colorScheme).ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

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
                        command: webCommand,
                        onProgress: { loadProgress = $0 },
                        onCanGoBack: { canGoBack = $0 },
                        onError: { msg in pageError = msg },
                        onPageFinished: { url in
                            pageError = nil
                            let host = url?.host?.lowercased() ?? ""
                            let allowPageRetry = !pageFinishRetryUsed && (host.contains("weibo.com") || host.contains("m.weibo.cn"))
                            if allowPageRetry { pageFinishRetryUsed = true }
                            Task { await checkCookiesAndFinalize(manual: false, forceRetry: allowPageRetry) }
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
        while !Task.isCancelled && !loginCompleted {
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled || loginCompleted || isVerifying { continue }
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            if WeiboAccountStore.hasWeiboComSubCookie(in: cookies) {
                let sig = WeiboAccountStore.buildCookieHeader(from: cookies, forHost: "weibo.com")
                // If `.weibo.com` has `SUB` but hasn't finished issuing `XSRF-TOKEN`/`WBPSESS` yet,
                // load `https://weibo.com/` once in desktop mode so desktop session tokens are captured cleanly.
                if !crossDomainTriggered && !WeiboAccountStore.hasWeiboDesktopSessionTokens(sig) {
                    crossDomainTriggered = true
                    isSyncingCrossDomain = true
                    statusBanner = "正在同步微博网页会话…"
                    webCommand.syncDesktopWeiboSession()
                    continue
                }
                if sig != lastAutoTriedCookieSignature {
                    await checkCookiesAndFinalize(manual: false)
                    if loginCompleted { break }
                }
            } else if !crossDomainTriggered && WeiboAccountStore.hasAnyWeiboSessionCookie(in: cookies) {
                crossDomainTriggered = true
                isSyncingCrossDomain = true
                webCommand.syncDesktopWeiboSession()
            }
        }
    }

    private func checkCookiesAndFinalize(manual: Bool, forceRetry: Bool = false) async {
        guard !isVerifying, !loginCompleted else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let desktopHeader = WeiboAccountStore.buildCookieHeader(from: cookies, forHost: "weibo.com")
        let mobileHeader = WeiboAccountStore.buildCookieHeader(from: cookies, forHost: "m.weibo.cn")

        guard WeiboAccountStore.hasAuthenticatedCookie(desktopHeader) else {
            if manual {
                if WeiboAccountStore.hasAnyWeiboSessionCookie(in: cookies) && !crossDomainTriggered {
                    crossDomainTriggered = true
                    isSyncingCrossDomain = true
                    statusBanner = "正在同步登录凭证，请稍候…"
                    webCommand.syncDesktopWeiboSession()
                } else {
                    statusBanner = "请先在下方完成微博登录，再点击「完成」"
                }
            }
            return
        }

        if !manual && !forceRetry && desktopHeader == lastAutoTriedCookieSignature {
            return
        }
        lastAutoTriedCookieSignature = desktopHeader

        isVerifying = true
        statusBanner = nil
        do {
            let pageFallback = await webCommand.readLoadedUserConfig()
            let info = try await holder.client.fetchCurrentUserConfig(
                cookie: desktopHeader,
                mweiboCookie: mobileHeader,
                webPageFallback: pageFallback
            )
            holder.client.resetSessionCache()
            await accountStore.upsertAccount(
                uid: info.uid,
                screenName: info.screenName,
                avatarUrl: info.avatarUrl,
                cookieHeader: desktopHeader
            )
            loginCompleted = true
            coordinator.resetForAccountChange(uid: info.uid)
            coordinator.showToast("已登录 \(info.screenName)", allowWhenSignedOut: true)
            onLoginSuccess?()
            dismiss()
        } catch {
            if manual {
                statusBanner = UserFriendlyMessages.sanitizeError(error, fallback: "登录校验未通过，请稍后重试")
            } else {
                statusBanner = "已完成网页登录，若未自动返回请点击右上角「完成」"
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
        webView?.customUserAgent = nil
        webView?.load(WeiboWebViewGuard.makeInternalRequest(url: initialURL))
    }

    /// Loads weibo.com using desktop User-Agent programmatically so it syncs .weibo.com cookies
    /// without ever triggering mobile "Open in Official Weibo App" redirects or Universal Links.
    func syncDesktopWeiboSession() {
        guard let url = URL(string: WeiboEndpoints.home) else { return }
        webView?.customUserAgent = WeiboClient.desktopUserAgent
        webView?.load(WeiboWebViewGuard.makeInternalRequest(url: url))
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

    /// Reads logged-in user info directly from the loaded weibo.com / m.weibo.cn page context as fallback.
    func readLoadedUserConfig() async -> (uid: String, screenName: String, avatarUrl: String?)? {
        guard let webView else { return nil }
        let js = """
        (function(){
          try {
            var c = window.$CONFIG || window.config || {};
            var u = c.user || (window.$render_data && window.$render_data.user) || {};
            var uid = String(c.uid || u.idstr || u.id || '');
            if (!uid || uid === '0' || uid === 'undefined' || uid === 'null') {
              var m = document.cookie.match(/(?:^|;\\s*)SUBP=([^;]+)/);
              var htmlMatch = document.documentElement && document.documentElement.innerHTML.match(/"uid"\\s*:\\s*"?(\\d{5,15})"?/);
              if (htmlMatch) uid = htmlMatch[1];
            }
            var name = String(u.screen_name || c.nick || '');
            var avatar = String(u.avatar_large || u.avatar_hd || u.profile_image_url || '');
            return JSON.stringify({uid: uid || '', screen_name: name || '', avatar: avatar || ''});
          } catch(e) { return ''; }
        })();
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uid = obj["uid"] as? String,
              !uid.isEmpty, uid != "0", uid != "undefined", uid != "null" else {
            return nil
        }
        let rawName = (obj["screen_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawAvatar = (obj["avatar"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedAvatar: String? = {
            if rawAvatar.isEmpty || rawAvatar == "undefined" || rawAvatar == "null" { return nil }
            if rawAvatar.hasPrefix("//") { return "https:" + rawAvatar }
            return rawAvatar
        }()
        return (
            uid: uid,
            screenName: (rawName.isEmpty || rawName == "undefined" || rawName == "null") ? "微博用户" : rawName,
            avatarUrl: normalizedAvatar
        )
    }
}

private struct LoginWKWebView: UIViewRepresentable {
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
        let config = WeiboWebViewGuard.makeGuardedConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(webView)
        command.webView = webView
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        command.webView = uiView
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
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

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let policy = WeiboWebViewGuard.handleNavigationAction(
                navigationAction,
                in: webView,
                switchToDesktopUAOnWeiboHome: true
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
            onCanGoBack(webView.canGoBack)
            onPageFinished(webView.url)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            // Ignore intentional cancels (code -999) and WebKit policy cancellations (code 102)
            if ns.code == NSURLErrorCancelled || ns.code == 102 { return }
            onError("请检查网络连接后重试")
        }
    }
}
