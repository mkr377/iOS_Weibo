import Foundation

enum UserFriendlyMessages {
    private static let technicalMarkers: [String] = [
        "nsurlerror", "cfnetwork", "http ", "status=", "statuscode",
        "cookie", "xsrf", "html", "json", "uid", "exception", "error ",
        "weibo.com", "weibo.cn", "http://", "https://", "<!doctype", "<html", "{", "}", "nil"
    ]

    static func isAuthRelatedMessage(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return lower.contains("notloggedin")
            || lower.contains("未登录")
            || lower.contains("请先登录")
            || lower.contains("登录态")
            || lower.contains("登录已过期")
            || lower.contains("登录状态已失效")
            || lower.contains("授权已失效")
            || lower.contains("过期")
            || lower.contains("ok=-100")
            || lower.contains("weibo.com/login.php")
            || lower.contains("passport.weibo")
            || lower.contains("login.sina.com.cn")
            || lower.contains("redirected-to-login")
            || WeiboAuthDetection.isAuthHintMessage(trimmed)
    }

    static func sanitize(_ raw: String?, fallback: String = "操作失败，请稍后重试") -> String {
        guard let raw else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let lower = trimmed.lowercased()
        if isAuthRelatedMessage(trimmed) {
            return "登录状态已失效，请重新登录"
        }
        if lower.contains("offline") || lower.contains("internet") || lower.contains("timed out") || lower.contains("network") || lower.contains("连接") || lower.contains("超时") {
            return "网络连接不稳定，请稍后重试"
        }
        if lower.contains("401") {
            return "登录状态已失效，请重新登录"
        }
        if lower.contains("403") {
            return "当前内容暂无访问权限，请稍后再试"
        }
        if lower.contains("429") || lower.contains("频繁") {
            return "操作太频繁了，请稍等片刻再试"
        }

        for marker in technicalMarkers where lower.contains(marker) {
            return fallback
        }
        if trimmed.count > 44 {
            return fallback
        }
        return trimmed
    }

    static func sanitizeError(_ error: Error, fallback: String = "加载失败，请稍后重试") -> String {
        if WeiboAuthDetection.isAuthExpiredError(error) {
            return "登录状态已失效，请重新登录"
        }
        if let clientError = error as? WeiboClientError {
            switch clientError {
            case .notLoggedIn:
                return "请先登录微博账号"
            case .authExpired, .htmlResponse:
                return "登录状态已失效，请重新登录"
            case .invalidURL:
                return fallback
            case .httpError(let code, let detail):
                if code == 401 {
                    return "登录状态已失效，请重新登录"
                }
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308),
                   WeiboAuthDetection.isLoginRedirectUrl(detail) {
                    return "登录状态已失效，请重新登录"
                }
                if code == 403 {
                    return "当前内容暂无访问权限，请稍后再试"
                }
                if code == 429 {
                    return "请求过于频繁，请稍后再试"
                }
                return "网络请求异常，请稍后重试"
            case .serverError(let message):
                return sanitize(message, fallback: fallback)
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "当前无网络连接，请检查网络设置"
            case NSURLErrorTimedOut:
                return "网络响应超时，请稍后重试"
            case NSURLErrorCancelled:
                return ""
            default:
                return "网络连接异常，请稍后重试"
            }
        }
        return sanitize(error.localizedDescription, fallback: fallback)
    }
}
