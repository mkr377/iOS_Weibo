import Foundation
import SwiftUI
import WebKit

/// Lightweight hidden desktop `weibo.com` WKWebView session bridge (mirrors Android `WeiboWebSession`).
/// Keeps `.weibo.com` session cookies (`XSRF-TOKEN`, `WBPSESS`, `SUB`, `PC_TOKEN`) fresh and provides
/// a same-origin browser `fetch()` fallback whenever native `URLSession` requests are rejected or empty.
@MainActor
final class WeiboDesktopBridge: NSObject {
    private let accountStore: WeiboAccountStore
    private(set) var webView: WKWebView?
    private var isWeiboOriginReady = false
    private var lastSyncedCookieSignature: String = ""
    private var readyContinuation: [CheckedContinuation<Bool, Never>] = []
    private var isLoadingHome = false
    private var loadGeneration = 0

    init(accountStore: WeiboAccountStore) {
        self.accountStore = accountStore
        super.init()
    }

    func attachWebViewIfNeeded() -> WKWebView {
        if let existing = webView {
            return existing
        }
        let config = WeiboWebViewGuard.makeGuardedConfiguration()
        config.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.navigationDelegate = self
        wv.customUserAgent = WeiboClient.desktopUserAgent
        wv.isHidden = true
        wv.isUserInteractionEnabled = false
        self.webView = wv
        return wv
    }

    func resetSession() {
        loadGeneration += 1
        isWeiboOriginReady = false
        isLoadingHome = false
        lastSyncedCookieSignature = ""
        let pending = readyContinuation
        readyContinuation.removeAll()
        for cont in pending {
            cont.resume(returning: false)
        }
        webView?.stopLoading()
        if let blank = URL(string: "about:blank") {
            webView?.load(URLRequest(url: blank))
        }
    }

    /// Loads `https://weibo.com/` with the active account's `.weibo.com` cookies so Weibo issues/refreshes
    /// `XSRF-TOKEN` and `WBPSESS`, then syncs the fresh `.weibo.com` cookies back to `WeiboAccountStore`.
    @discardableResult
    func ensureWeiboOriginReady(forceReload: Bool = false) async -> Bool {
        guard let cookieHeader = accountStore.activeAccount?.cookieHeader,
              WeiboAccountStore.hasAuthenticatedCookie(cookieHeader) else {
            return false
        }

        let wv = attachWebViewIfNeeded()
        let onWeiboHost = (wv.url?.host?.lowercased().hasSuffix("weibo.com") == true)

        if !forceReload && isWeiboOriginReady && onWeiboHost && lastSyncedCookieSignature == cookieHeader {
            await harvestWeiboComCookies()
            return true
        }

        if isLoadingHome && !forceReload {
            return await withCheckedContinuation { cont in
                readyContinuation.append(cont)
            }
        }

        isLoadingHome = true
        isWeiboOriginReady = false
        loadGeneration += 1
        let expectedGen = loadGeneration

        // Seed only clean `.weibo.com` cookies into WKWebsiteDataStore before loading weibo.com
        let cleanDesktopCookie = WeiboAccountStore.sanitizeWeiboComCookieHeader(cookieHeader)
        await accountStore.syncDesktopCookieHeaderToWKWebView(cleanDesktopCookie)
        lastSyncedCookieSignature = cleanDesktopCookie

        guard let homeURL = URL(string: WeiboEndpoints.home) else {
            finishLoadingHome(success: false, generation: expectedGen)
            return false
        }

        wv.customUserAgent = WeiboClient.desktopUserAgent
        wv.load(WeiboWebViewGuard.makeInternalRequest(url: homeURL))

        // Timeout guard so a slow network never hangs callers indefinitely
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.loadGeneration == expectedGen, self.isLoadingHome else { return }
            let reachedWeibo = self.webView?.url?.host?.lowercased().hasSuffix("weibo.com") == true
            if reachedWeibo {
                await self.harvestWeiboComCookies()
            }
            self.finishLoadingHome(success: reachedWeibo, generation: expectedGen)
        }

        let ready = await withCheckedContinuation { cont in
            readyContinuation.append(cont)
        }
        timeoutTask.cancel()
        return ready
    }

    /// Executes a same-origin `fetch()` inside `https://weibo.com/` with `credentials: 'include'`
    /// and `cache: 'no-store'`, mirroring Android's `webViewFetchJson`.
    func fetchDesktopJson(path: String, params: [String: String]) async throws -> String {
        do {
            return try await runBridgeFetch(path: path, params: params, forceReload: false)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            // If the cached desktop page session expired in the background, reload https://weibo.com/
            // once to renew XSRF-TOKEN/WBPSESS and retry the same-origin fetch.
            return try await runBridgeFetch(path: path, params: params, forceReload: true)
        }
    }

    private func runBridgeFetch(path: String, params: [String: String], forceReload: Bool) async throws -> String {
        let ready = await ensureWeiboOriginReady(forceReload: forceReload)
        guard ready, let wv = webView else {
            throw WeiboClientError.serverError("微博网页会话未就绪")
        }

        let targetURL = try buildWeiboURLString(path: path, params: params)
        let xsrf = accountStore.activeAccount.flatMap {
            WeiboAccountStore.extractDesktopXsrfToken($0.cookieHeader)
        } ?? ""

        let script = """
        const headers = {
          'accept': 'application/json, text/plain, */*',
          'x-requested-with': 'XMLHttpRequest'
        };
        let token = xsrf;
        if (!token && document.cookie) {
          const m = document.cookie.match(/(?:^|;\\s*)XSRF-TOKEN=([^;]+)/);
          if (m && m[1]) {
            try { token = decodeURIComponent(m[1]); } catch (_) { token = m[1]; }
          }
        }
        if (token) {
          headers['x-xsrf-token'] = token;
        }
        const resp = await fetch(url, {
          method: 'GET',
          credentials: 'include',
          cache: 'no-store',
          headers: headers
        });
        const body = await resp.text();
        return { ok: resp.ok, status: resp.status, body: body, finalUrl: resp.url || '' };
        """

        let rawResult = try await wv.callAsyncJavaScript(
            script,
            arguments: ["url": targetURL, "xsrf": xsrf],
            in: nil,
            contentWorld: .page
        )

        await harvestWeiboComCookies()

        guard let dict = rawResult as? [String: Any] else {
            throw WeiboClientError.serverError("微博接口响应异常")
        }
        let status = (dict["status"] as? NSNumber)?.intValue ?? 0
        let body = (dict["body"] as? String) ?? ""
        guard (200...299).contains(status) else {
            throw WeiboClientError.httpError(status, String(body.prefix(80)))
        }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            throw WeiboClientError.htmlResponse
        }
        if let reason = WeiboJsonParser.timelineRejectionReason(body) {
            throw WeiboClientError.serverError(reason)
        }
        return body
    }

    func harvestWeiboComCookies() async {
        let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        accountStore.mergeWeiboComCookies(allCookies)
        if let updated = accountStore.activeAccount?.cookieHeader {
            lastSyncedCookieSignature = updated
        }
    }

    private func buildWeiboURLString(path: String, params: [String: String]) throws -> String {
        let baseString = path.hasPrefix("http") ? path : "https://weibo.com\(path.hasPrefix("/") ? path : "/\(path)")"
        guard var components = URLComponents(string: baseString) else {
            throw WeiboClientError.invalidURL
        }
        if !params.isEmpty {
            var items = components.queryItems ?? []
            let existingNames = Set(items.map(\.name))
            for key in params.keys.sorted() where !existingNames.contains(key) {
                items.append(URLQueryItem(name: key, value: params[key]))
            }
            components.queryItems = items
        }
        guard let urlString = components.url?.absoluteString else {
            throw WeiboClientError.invalidURL
        }
        return urlString
    }

    private func finishLoadingHome(success: Bool, generation: Int) {
        guard generation == loadGeneration else { return }
        isLoadingHome = false
        isWeiboOriginReady = success
        let waiters = readyContinuation
        readyContinuation.removeAll()
        for cont in waiters {
            cont.resume(returning: success)
        }
    }
}

@MainActor
extension WeiboDesktopBridge: WKNavigationDelegate {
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let gen = self.loadGeneration
        let host = webView.url?.host?.lowercased() ?? ""
        let isWeiboDesktop = (host == "weibo.com" || host == "www.weibo.com")
        let path = webView.url?.path ?? ""
        if isWeiboDesktop {
            Task { @MainActor in
                // Give Weibo SPA a brief moment to settle XSRF-TOKEN/WBPSESS cookies if issued asynchronously
                try? await Task.sleep(for: .milliseconds(250))
                await self.harvestWeiboComCookies()
                self.finishLoadingHome(success: true, generation: gen)
            }
        } else if host.contains("passport.weibo.cn") || (host.contains("passport.weibo.com") && (path.contains("signin") || path.contains("visitor"))) {
            self.finishLoadingHome(success: false, generation: gen)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || ns.code == 102 { return }
        self.finishLoadingHome(success: false, generation: self.loadGeneration)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || ns.code == 102 { return }
        self.finishLoadingHome(success: false, generation: self.loadGeneration)
    }
}

/// Mounts the hidden 1x1 `WeiboDesktopBridge` WKWebView inside the active SwiftUI window hierarchy
/// so iOS WebKit does not suspend background JS/fetch execution.
struct WeiboDesktopBridgeHostView: UIViewRepresentable {
    let bridge: WeiboDesktopBridge

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        container.isUserInteractionEnabled = false
        container.backgroundColor = .clear
        let wv = bridge.attachWebViewIfNeeded()
        if wv.superview !== container {
            wv.removeFromSuperview()
            wv.frame = container.bounds
            container.addSubview(wv)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let wv = bridge.attachWebViewIfNeeded()
        if wv.superview !== uiView {
            wv.removeFromSuperview()
            wv.frame = uiView.bounds
            uiView.addSubview(wv)
        }
    }
}
