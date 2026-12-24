import SwiftUI

struct RichTextView: View {
    let text: String
    let urlEntities: [FeedUrlEntity]
    let fontSize: Double
    let lineSpacing: Double
    var lineLimit: Int? = nil
    var onTapTopic: ((String) -> Void)? = nil
    var onTapMention: ((String) -> Void)? = nil
    var onTapURL: ((URL) -> Void)? = nil

    var body: some View {
        Text(attributedText)
            .font(.system(size: fontSize))
            .lineSpacing(lineSpacing)
            .lineLimit(lineLimit)
            .tint(Color(red: 0.29, green: 0.59, blue: 0.81))
            .environment(\.openURL, OpenURLAction { url in
                handleCustomURL(url)
            })
    }

    private var attributedText: AttributedString {
        var display = text
        for entity in urlEntities {
            if display.contains(entity.shortUrl) {
                display = display.replacingOccurrences(of: entity.shortUrl, with: " \(entity.displayTitle) ")
            }
        }

        var attr = AttributedString(display)
        let highlightColor = Color(red: 0.29, green: 0.59, blue: 0.81)

        // Highlight #topic#
        applyPattern("#[^#\\n]{1,40}#", in: &attr, source: display, color: highlightColor) { match in
            let topic = match.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            let encoded = topic.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? topic
            return URL(string: "weiboios://topic?q=\(encoded)")
        }

        // Highlight @username
        applyPattern("@[\\u{4e00}-\\u{9fa5}A-Za-z0-9_\\-]{1,30}", in: &attr, source: display, color: highlightColor) { match in
            let name = String(match.dropFirst())
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            return URL(string: "weiboios://mention?name=\(encoded)")
        }

        // Highlight URLs
        applyPattern("https?://[^\\s\\u{4e00}-\\u{9fa5}]+", in: &attr, source: display, color: highlightColor) { match in
            URL(string: match)
        }

        return attr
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
            if url.host == "topic", let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value {
                onTapTopic?(q)
                return .handled
            }
            if url.host == "mention", let name = comps?.queryItems?.first(where: { $0.name == "name" })?.value {
                onTapMention?(name)
                return .handled
            }
        }
        if let onTapURL {
            onTapURL(url)
            return .handled
        }
        return .systemAction
    }
}
