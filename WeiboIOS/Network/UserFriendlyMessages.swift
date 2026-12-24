import Foundation

enum UserFriendlyMessages {
    private static let technicalMarkers: [String] = [
        "nsurlerror", "cfnetwork", "http ", "status=", "statuscode",
        "cookie", "xsrf", "html", "json", "uid", "exception", "error ",
        "weibo.com", "weibo.cn", "http://", "https://", "<!doctype", "<html", "{", "}", "nil"
    ]

    static func sanitize(_ raw: String?, fallback: String = "操作失败，请稍后重试") -> String {
        guard let raw else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let lower = trimmed.lowercased()
        if lower.contains("notloggedin") || lower.contains("未登录") || lower.contains("登录态") || lower.contains("过期") {
            return "登录状态已失效，请重新登录"
        }
        if lower.contains("offline") || lower.contains("internet") || lower.contains("timed out") || lower.contains("network") || lower.contains("连接") || lower.contains("超时") {
            return "网络连接不稳定，请稍后重试"
        }
        if lower.contains("403") || lower.contains("401") {
            return "当前账号访问受限，请重新登录后再试"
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
        if let clientError = error as? WeiboClientError {
            switch clientError {
            case .notLoggedIn, .htmlResponse:
                return "登录状态已失效，请重新登录"
            case .invalidURL:
                return fallback
            case .httpError(let code, _):
                if code == 401 || code == 403 {
                    return "登录状态已失效，请重新登录"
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
