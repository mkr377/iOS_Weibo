import SwiftUI
import Observation

// MARK: - Appearance & Typography Enums

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum FeedThumbnailQuality: String, CaseIterable, Identifiable {
    case saver
    case standard
    case high

    var id: String { rawValue }
    var label: String {
        switch self {
        case .saver: return "省流"
        case .standard: return "标准"
        case .high: return "原图"
        }
    }

    var subtitle: String {
        switch self {
        case .saver: return "优先加载轻量缩略图"
        case .standard: return "平衡清晰度与加载速度"
        case .high: return "信息流直接显示高清大图"
        }
    }
}

// MARK: - Original 20-Color Morandi + Vivid Palette

struct ThemeSwatch: Identifiable, Hashable {
    let id: String
    let name: String
    let primaryHex: UInt32
    let containerHex: UInt32

    var color: Color { Color(hex: primaryHex) }
    var containerColor: Color { Color(hex: containerHex) }

    var readableForeground: Color {
        let r = Double((primaryHex >> 16) & 0xFF) / 255.0
        let g = Double((primaryHex >> 8) & 0xFF) / 255.0
        let b = Double(primaryHex & 0xFF) / 255.0
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return lum > 0.62 ? Color(hex: 0x1A1A1A) : .white
    }

    static let morandiColors: [ThemeSwatch] = [
        .init(id: "wine_red", name: "酒红", primaryHex: 0xAF6060, containerHex: 0xD49A9A),
        .init(id: "olive_green", name: "橄榄绿", primaryHex: 0x7A8A61, containerHex: 0xB0B99C),
        .init(id: "tea_brown", name: "茶棕", primaryHex: 0x8C6E5D, containerHex: 0xB8A294),
        .init(id: "caramel", name: "焦糖", primaryHex: 0xC28866, containerHex: 0xDDB89C),
        .init(id: "mustard", name: "姜黄", primaryHex: 0xCDA868, containerHex: 0xE2C89F),
        .init(id: "forest_green", name: "森绿", primaryHex: 0x597A6E, containerHex: 0x94ACA2),
        .init(id: "gray_purple", name: "灰紫", primaryHex: 0x977C8C, containerHex: 0xC0A9B7),
        .init(id: "navy", name: "靛蓝", primaryHex: 0x4F6887, containerHex: 0x8A9BB3),
        .init(id: "brick_orange", name: "砖橙", primaryHex: 0xD1836B, containerHex: 0xE5B09B),
        .init(id: "gray", name: "高级灰", primaryHex: 0x73777F, containerHex: 0xD5D7DC),
    ]

    static let vividColors: [ThemeSwatch] = [
        .init(id: "vivid_rose", name: "玫红", primaryHex: 0xE91E63, containerHex: 0xF8BBD0),
        .init(id: "vivid_orange", name: "橙焰", primaryHex: 0xF06414, containerHex: 0xFFD5B5),
        .init(id: "vivid_amber", name: "琥珀", primaryHex: 0xD99400, containerHex: 0xFFE7A0),
        .init(id: "vivid_green", name: "翠绿", primaryHex: 0x00A86B, containerHex: 0xA6E8CB),
        .init(id: "vivid_blue", name: "晴蓝", primaryHex: 0x1677FF, containerHex: 0xBEDAFF),
        .init(id: "vivid_purple", name: "紫罗兰", primaryHex: 0x8B3DFF, containerHex: 0xDFC8FF),
        .init(id: "vivid_cyan", name: "青碧", primaryHex: 0x00B8D9, containerHex: 0xB3F0F7),
        .init(id: "vivid_lime", name: "青柠", primaryHex: 0x65B800, containerHex: 0xD9F2A6),
        .init(id: "vivid_coral", name: "珊瑚红", primaryHex: 0xFF4D3D, containerHex: 0xFFD1C7),
        .init(id: "vivid_magenta", name: "洋红", primaryHex: 0xD500F9, containerHex: 0xF2B8FF),
    ]

    static let all: [ThemeSwatch] = morandiColors + vividColors
}

// MARK: - Original Semantic Palette

enum AppPalette {
    static let topicBlue = Color(hex: 0x4A96CF)
    static let locationBlue = Color(hex: 0x579CF4)
    static let statusLikeRed = Color(hex: 0xE94326)
    static let destructiveRed = Color(hex: 0xD94A4A)

    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x121212) : Color(hex: 0xF6F6F7)
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x1E1E1E) : .white
    }

    static func surfaceContainer(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x262626) : Color(hex: 0xF2F2F4)
    }

    static func quotedBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x161618) : Color(hex: 0xF6F6F7)
    }

    static func primaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0xEAEAEA) : Color(hex: 0x1A1A1A)
    }

    static func secondaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x98989D) : Color(hex: 0x999999)
    }

    static func divider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x3A3A3C) : Color(hex: 0xE8E8E8)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

// MARK: - ThemeSettings Store

@Observable
final class ThemeSettings {
    private let defaults = UserDefaults.standard

    var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance_mode") }
    }
    var selectedSwatchId: String {
        didSet { defaults.set(selectedSwatchId, forKey: "theme_swatch_id") }
    }
    var bodyFontSize: Double {
        didSet { defaults.set(bodyFontSize, forKey: "body_font_size") }
    }
    var bodyLineSpacing: Double {
        didSet { defaults.set(bodyLineSpacing, forKey: "body_line_spacing") }
    }
    var thumbnailQuality: FeedThumbnailQuality {
        didSet { defaults.set(thumbnailQuality.rawValue, forKey: "thumbnail_quality") }
    }
    var autoHideTabBar: Bool {
        didSet { defaults.set(autoHideTabBar, forKey: "auto_hide_tab_bar") }
    }
    var showMessagesTab: Bool {
        didSet { defaults.set(showMessagesTab, forKey: "show_messages_tab") }
    }
    var showComposeTab: Bool {
        didSet { defaults.set(showComposeTab, forKey: "show_compose_tab") }
    }
    var bottomBarFrostAmount: Double {
        didSet { defaults.set(bottomBarFrostAmount, forKey: "bottom_bar_frost_amount_v2") }
    }
    var bottomBarGlassAmount: Double {
        didSet { defaults.set(bottomBarGlassAmount, forKey: "bottom_bar_glass_amount_v2") }
    }
    var refreshReturnToTop: Bool {
        didSet { defaults.set(refreshReturnToTop, forKey: "refresh_return_to_top") }
    }
    var showFeedPositionIndicator: Bool {
        didSet { defaults.set(showFeedPositionIndicator, forKey: "show_feed_position_indicator") }
    }
    var showCommentLikes: Bool {
        didSet { defaults.set(showCommentLikes, forKey: "show_comment_likes") }
    }
    var backgroundAudio: Bool {
        didSet { defaults.set(backgroundAudio, forKey: "background_audio") }
    }

    var currentSwatch: ThemeSwatch {
        ThemeSwatch.all.first { $0.id == selectedSwatchId } ?? ThemeSwatch.morandiColors[0]
    }

    var accentColor: Color {
        currentSwatch.color
    }

    var visibleTabs: [MainTab] {
        var result: [MainTab] = [.home]
        if showMessagesTab { result.append(.messages) }
        result.append(.search)
        if showComposeTab { result.append(.compose) }
        result.append(.mine)
        return result
    }

    init() {
        let rawMode = defaults.string(forKey: "appearance_mode") ?? AppearanceMode.system.rawValue
        self.appearance = AppearanceMode(rawValue: rawMode) ?? .system
        let storedSwatch = defaults.string(forKey: "theme_swatch_id")
        if let storedSwatch, ThemeSwatch.all.contains(where: { $0.id == storedSwatch }) {
            self.selectedSwatchId = storedSwatch
        } else {
            self.selectedSwatchId = "wine_red"
        }
        let size = defaults.double(forKey: "body_font_size")
        self.bodyFontSize = size >= 12 ? size : 15.5
        let spacing = defaults.double(forKey: "body_line_spacing")
        self.bodyLineSpacing = spacing >= 1 ? spacing : 5.0
        let rawQuality = defaults.string(forKey: "thumbnail_quality") ?? FeedThumbnailQuality.standard.rawValue
        self.thumbnailQuality = FeedThumbnailQuality(rawValue: rawQuality) ?? .standard
        self.autoHideTabBar = defaults.object(forKey: "auto_hide_tab_bar") as? Bool ?? false
        self.showMessagesTab = defaults.object(forKey: "show_messages_tab") as? Bool ?? true
        self.showComposeTab = defaults.object(forKey: "show_compose_tab") as? Bool ?? true
        let frost = defaults.object(forKey: "bottom_bar_frost_amount_v2") as? Double
        self.bottomBarFrostAmount = min(max(frost ?? 0.75, 0.0), 1.0)
        let glass = defaults.object(forKey: "bottom_bar_glass_amount_v2") as? Double
        self.bottomBarGlassAmount = min(max(glass ?? 0.0, 0.0), 1.0)
        self.refreshReturnToTop = defaults.object(forKey: "refresh_return_to_top") as? Bool ?? true
        self.showFeedPositionIndicator = defaults.object(forKey: "show_feed_position_indicator") as? Bool ?? true
        self.showCommentLikes = defaults.object(forKey: "show_comment_likes") as? Bool ?? true
        self.backgroundAudio = defaults.object(forKey: "background_audio") as? Bool ?? false
    }
}
