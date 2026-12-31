import CoreFoundation
import Foundation

/// Unified detection rules for expired / revoked Weibo sessions across HTTP responses,
/// JSON payloads, HTML login/visitor redirects, and thrown client errors.
/// Mirrors Android `WeiboAuthDetection` while keeping plain business errors and generic HTTP 403
/// from falsely triggering a sign-out prompt.
enum WeiboAuthDetection {
    private static let authErrorCodes: Set<Int> = [
        100003, // Insufficient / invalid auth
        21301,  // Auth failed
        21302,  // Username or password error
        21314,  // Token already used
        21315,  // Token expired
        21316,  // Token revoked
        21317,  // Token rejected
        21327,  // Expired token
        21332,  // Access token invalid
    ]

    private static let authHintKeywords: [String] = [
        "ok=-100",
        "ok: -100",
        "weibo.com/login.php",
        "passport.weibo.com",
        "passport.weibo.cn",
        "login.sina.com.cn",
        "redirected-to-login",
        "未登录",
        "请先登录",
        "请登录",
        "重新登录",
        "登录态",
        "登录已过期",
        "登录状态已失效",
        "登录状态可能已失效",
        "授权已失效",
        "please login",
        "not logged in",
        "login required",
        "session expired",
        "need login",
    ]

    private static let htmlLoginMarkers: [String] = [
        "passport.weibo.com",
        "passport.weibo.cn",
        "login.sina.com.cn",
        "weibo.com/login.php",
        "sina visitor system",
        "访客系统",
        "/sso/signin",
        "/signin/signin",
        "genvisitor",
    ]

    static func isAuthExpiredError(_ error: Error) -> Bool {
        if let clientError = error as? WeiboClientError {
            switch clientError {
            case .authExpired:
                return true
            case .htmlResponse:
                return true
            case .httpError(let code, let detail):
                if code == 401 {
                    return true
                }
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308),
                   isLoginRedirectUrl(detail) {
                    return true
                }
                return isAuthHintMessage(detail)
            case .serverError(let message):
                return isAuthHintMessage(message)
            case .notLoggedIn, .invalidURL:
                return false
            }
        }
        return isAuthHintMessage(error.localizedDescription)
    }

    static func isLoginRedirectUrl(_ rawUrl: String?) -> Bool {
        guard let rawUrl else { return false }
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()

        if lower.contains("passport.weibo.com")
            || lower.contains("passport.weibo.cn")
            || lower.contains("login.sina.com.cn")
            || lower.contains("weibo.com/login")
            || lower.contains("weibo.cn/login")
            || lower.contains("/login.php")
            || lower.contains("/sso/signin")
            || lower.contains("/signin/signin")
            || lower.contains("/signin/login")
            || lower.contains("/visitor/visitor")
            || lower.contains("genvisitor") {
            return true
        }
        return false
    }

    static func isAuthHintMessage(_ message: String?) -> Bool {
        guard let message else { return false }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return authHintKeywords.contains { lower.contains($0) }
    }

    static func detectAuthExpiredInHttp(
        statusCode: Int,
        locationHeader: String?,
        finalUrl: String?,
        body: String,
        expectJson: Bool = true,
        checkMobileConfigLogin: Bool = false
    ) -> String? {
        if statusCode == 401 {
            return "http-401"
        }

        if statusCode == 301 || statusCode == 302 || statusCode == 303 || statusCode == 307 || statusCode == 308 {
            if isLoginRedirectUrl(locationHeader) || isLoginRedirectUrl(finalUrl) {
                return "http-\(statusCode)-redirect-to-login"
            }
            if expectJson, let loc = locationHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty {
                let lowerLoc = loc.lowercased()
                if !lowerLoc.contains("/ajax/") && !lowerLoc.contains("/api/") {
                    return "http-\(statusCode)-unexpected-ajax-redirect"
                }
            }
            return nil
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBody.hasPrefix("<") {
            if let htmlReason = detectAuthExpiredInHtml(trimmedBody, finalUrl: finalUrl) {
                return htmlReason
            }
            if expectJson {
                return "html-instead-of-json"
            }
            return nil
        }

        // Plain HTTP 403 without an auth-expired payload may indicate content restriction or rate limit;
        // only classify 403 as auth expiry when the response explicitly indicates login invalidation.
        if statusCode == 403 {
            if isLoginRedirectUrl(finalUrl) || isLoginRedirectUrl(locationHeader) {
                return "http-403-login-redirect"
            }
            if let jsonReason = detectAuthExpiredInJson(trimmedBody, checkMobileConfigLogin: checkMobileConfigLogin) {
                return "http-403-\(jsonReason)"
            }
            if isAuthHintMessage(trimmedBody) {
                return "http-403-auth-hint"
            }
            return nil
        }

        if (200...299).contains(statusCode) {
            if isLoginRedirectUrl(finalUrl) {
                return "final-url-login-redirect"
            }
            return detectAuthExpiredInJson(trimmedBody, checkMobileConfigLogin: checkMobileConfigLogin)
        }

        return nil
    }

    static func detectAuthExpiredInHtml(_ body: String, finalUrl: String? = nil) -> String? {
        if isLoginRedirectUrl(finalUrl) {
            return "html-login-redirect-url"
        }
        let lower = body.prefix(8192).lowercased()
        for marker in htmlLoginMarkers where lower.contains(marker) {
            return "html-login-marker:\(marker)"
        }
        return nil
    }

    static func detectAuthExpiredInJson(_ raw: String, checkMobileConfigLogin: Bool = false) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let ok = parseInt(root["ok"])
        let inner = root["data"] as? [String: Any]

        // Desktop Weibo AJAX auth-expired signature: {"ok":-100,"url":"https://weibo.com/login.php?..."}
        if ok == -100 {
            return "json-ok=-100"
        }

        // m.weibo.cn/api/config returns {"preferQuickapp":0,"data":{"login":false,"loginUrl":"..."}}
        if checkMobileConfigLogin, let inner {
            let hasValidUid: Bool = {
                if let uid = parseString(inner["uid"]), !uid.isEmpty, uid != "0" { return true }
                if let user = inner["user"] as? [String: Any],
                   let uid = parseString(user["idstr"]) ?? parseString(user["id"]),
                   !uid.isEmpty, uid != "0" {
                    return true
                }
                return false
            }()
            if !hasValidUid {
                if let loginBool = parseBool(inner["login"]), loginBool == false {
                    return "mweibo-config-login-false"
                }
                if let loginUrl = parseString(inner["loginUrl"]), isLoginRedirectUrl(loginUrl) {
                    return "mweibo-config-login-url"
                }
            }
        }

        // Explicit auth error codes
        for key in ["errno", "error_code", "code"] {
            if let code = parseInt(root[key]) ?? parseInt(inner?[key]), authErrorCodes.contains(code) {
                return "json-auth-code-\(code)"
            }
        }

        // Non-ok response pointing to login URL or containing explicit auth-expiry text (without feed payload)
        if let ok, ok != 1 {
            if let url = parseString(root["url"]) ?? parseString(inner?["url"]),
               isLoginRedirectUrl(url) {
                return "json-ok=\(ok)-login-url"
            }
            if !hasTimelinePayload(root: root, data: inner) {
                let msg = parseString(root["msg"])
                    ?? parseString(root["message"])
                    ?? parseString(root["error"])
                    ?? parseString(inner?["msg"])
                    ?? parseString(inner?["message"])
                if isAuthHintMessage(msg) {
                    return "json-ok=\(ok)-auth-msg"
                }
            }
        }

        return nil
    }

    private static func hasTimelinePayload(root: [String: Any], data: [String: Any]?) -> Bool {
        let candidates: [Any?] = [
            root["statuses"],
            data?["statuses"],
            data?["list"],
            root["list"],
            data?["cards"],
            root["cards"],
        ]
        for candidate in candidates {
            if let arr = candidate as? [Any], !arr.isEmpty {
                return true
            }
        }
        return false
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = value as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func parseBool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            return n.intValue != 0
        }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private static func parseString(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = value as? NSNumber {
            return n.stringValue
        }
        return nil
    }
}
