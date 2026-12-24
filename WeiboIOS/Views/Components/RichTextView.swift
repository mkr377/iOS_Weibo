import SwiftUI

struct RichTextView: View {
    let text: String
    let urlEntities: [FeedUrlEntity]
    let fontSize: Double
    let lineSpacing: Double
    var leadingAuthorName: String? = nil
    var showExpandSuffix: Bool = false
    var isExpandingLongText: Bool = false
    var lineLimit: Int? = nil
    var onTapTopic: ((String) -> Void)? = nil
    var onTapMention: ((String) -> Void)? = nil
    var onTapLeadingAuthor: (() -> Void)? = nil
    var onTapExpandLongText: (() -> Void)? = nil
    var onTapURL: ((URL) -> Void)? = nil

    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(attributedText)
            .font(.system(size: fontSize))
            .lineSpacing(lineSpacing)
            .foregroundStyle(AppPalette.primaryText(colorScheme))
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                handleCustomURL(url)
            })
    }

    private var attributedText: AttributedString {
        var result = AttributedString()
        let accent = theme.accentColor
        let topicBlue = AppPalette.topicBlue

        if let leadingAuthorName, !leadingAuthorName.isEmpty {
            var prefix = AttributedString("@\(leadingAuthorName): ")
            prefix.foregroundColor = accent
            if let encoded = leadingAuthorName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "weiboios://leading?name=\(encoded)") {
                prefix.link = url
            }
            result.append(prefix)
        }

        var display = text
        var entityLookup: [String: URL] = [:]
        for entity in urlEntities {
            if display.contains(entity.shortUrl) {
                let replacement = " \(entity.displayTitle) "
                display = display.replacingOccurrences(of: entity.shortUrl, with: replacement)
                if let url = URL(string: entity.targetUrl) {
                    entityLookup[entity.displayTitle] = url
                }
            }
        }

        var bodyAttr = AttributedString(display)

        // Highlight #topic# in classic Weibo blue (#4A96CF)
        applyPattern("#[^#\\n]{1,45}#", in: &bodyAttr, source: display, color: topicBlue) { match in
            let topic = match.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            let encoded = topic.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? topic
            return URL(string: "weiboios://topic?q=\(encoded)")
        }

        // Highlight @username in user's selected Morandi/Vivid theme accent
        applyPattern("@[\\u{4e00}-\\u{9fa5}A-Za-z0-9_\\-]{1,30}", in: &bodyAttr, source: display, color: accent) { match in
            let name = String(match.dropFirst())
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            return URL(string: "weiboios://mention?name=\(encoded)")
        }

        // Highlight raw URLs in blue
        applyPattern("https?://[^\\s\\u{4e00}-\\u{9fa5}]+", in: &bodyAttr, source: display, color: topicBlue) { match in
            URL(string: match)
        }

        // Highlight replaced url_struct titles in blue
        for (title, url) in entityLookup where !title.isEmpty {
            var searchStart = display.startIndex
            while let range = display.range(of: title, range: searchStart..<display.endIndex) {
                if let attrRange = Range(range, in: bodyAttr) {
                    bodyAttr[attrRange].foregroundColor = topicBlue
                    bodyAttr[attrRange].link = url
                }
                searchStart = range.upperBound
            }
        }

        result.append(bodyAttr)

        if showExpandSuffix {
            var dots = AttributedString(" ...")
            dots.foregroundColor = AppPalette.primaryText(colorScheme)
            result.append(dots)

            var expand = AttributedString(isExpandingLongText ? "展开中" : "全文")
            expand.foregroundColor = accent
            if let url = URL(string: "weiboios://expand") {
                expand.link = url
            }
            result.append(expand)
        }

        return result
    }

    private func applyPattern(
        _ pattern: String,
        in attr: inout AttributedString,
        source: String,
        color: Color,
        urlBuilder: (String) -> URL?
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let ns = source as NSString
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            guard let stringRange = Range(match.range, in: source),
                  let attrRange = Range(stringRange, in: attr) else { continue }
            let matched = String(source[stringRange])
            attr[attrRange].foregroundColor = color
            if let url = urlBuilder(matched) {
                attr[attrRange].link = url
            }
        }
    }

    private func handleCustomURL(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == "weiboios" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            switch url.host {
            case "topic":
                if let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value {
                    onTapTopic?(q)
                    return .handled
                }
            case "mention":
                if let name = comps?.queryItems?.first(where: { $0.name == "name" })?.value {
                    onTapMention?(name)
                    return .handled
                }
            case "leading":
                if let onTapLeadingAuthor {
                    onTapLeadingAuthor()
                    return .handled
                }
                if let name = comps?.queryItems?.first(where: { $0.name == "name" })?.value {
                    onTapMention?(name)
                    return .handled
                }
            case "expand":
                onTapExpandLongText?()
                return .handled
            default:
                break
            }
        }
        if let onTapURL {
            onTapURL(url)
            return .handled
        }
        return .systemAction
    }
}
