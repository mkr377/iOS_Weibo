import SwiftUI
import Observation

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

struct ThemeSwatch: Identifiable, Hashable {
    let id: String
    let name: String
    let hex: UInt32

    var color: Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    static let all: [ThemeSwatch] = [
        // 柔和配色 + 灰 + 鲜艳配色
        .init(id: "pink", name: "樱粉", hex: 0xFF90B8),
        .init(id: "teal", name: "青岚", hex: 0x4CAFB9),
        .init(id: "coral", name: "珊瑚", hex: 0xE9836F),
        .init(id: "sky", name: "晴空", hex: 0x5B9BD5),
        .init(id: "lavender", name: "薰衣草", hex: 0x9B87D8),
        .init(id: "sage", name: "鼠尾草", hex: 0x7BA68E),
        .init(id: "amber", name: "琥珀", hex: 0xE5A94C),
        .init(id: "rose", name: "玫瑰", hex: 0xD8748C),
        .init(id: "periwinkle", name: "长春花", hex: 0x7C8FD9),
        .init(id: "slate", name: "雾灰", hex: 0x7C8594),
        .init(id: "cyan", name: "亮青", hex: 0x00B8D4),
        .init(id: "green", name: "亮绿", hex: 0x26C281),
        .init(id: "red", name: "珊瑚红", hex: 0xFF5252),
        .init(id: "magenta", name: "洋红", hex: 0xE040FB),
        .init(id: "orange", name: "微博橙", hex: 0xFF8200),
    ]
}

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
    var autoHideTabBar: Bool {
        didSet { defaults.set(autoHideTabBar, forKey: "auto_hide_tab_bar") }
    }
    var showCommentLikes: Bool {
        didSet { defaults.set(showCommentLikes, forKey: "show_comment_likes") }
    }
    var backgroundAudio: Bool {
        didSet { defaults.set(backgroundAudio, forKey: "background_audio") }
    }

    var accentColor: Color {
        ThemeSwatch.all.first { $0.id == selectedSwatchId }?.color ?? Color(red: 1.0, green: 0.565, blue: 0.722)
    }

    init() {
        let rawMode = defaults.string(forKey: "appearance_mode") ?? AppearanceMode.system.rawValue
        self.appearance = AppearanceMode(rawValue: rawMode) ?? .system
        self.selectedSwatchId = defaults.string(forKey: "theme_swatch_id") ?? "pink"
        let size = defaults.double(forKey: "body_font_size")
        self.bodyFontSize = size >= 12 ? size : 15.5
        let spacing = defaults.double(forKey: "body_line_spacing")
        self.bodyLineSpacing = spacing >= 1 ? spacing : 4.0
        self.autoHideTabBar = defaults.object(forKey: "auto_hide_tab_bar") as? Bool ?? false
        self.showCommentLikes = defaults.object(forKey: "show_comment_likes") as? Bool ?? true
        self.backgroundAudio = defaults.object(forKey: "background_audio") as? Bool ?? false
    }
}
