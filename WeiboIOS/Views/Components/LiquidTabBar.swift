import SwiftUI

enum MainTab: Int, CaseIterable, Identifiable {
    case home
    case messages
    case search
    case compose
    case mine

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: return "首页"
        case .messages: return "消息"
        case .search: return "搜索"
        case .compose: return "写微博"
        case .mine: return "我的"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .messages: return "bubble.left.and.bubble.right"
        case .search: return "magnifyingglass"
        case .compose: return "square.and.pencil"
        case .mine: return "person"
        }
    }

    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .messages: return "bubble.left.and.bubble.right.fill"
        case .search: return "magnifyingglass"
        case .compose: return "square.and.pencil"
        case .mine: return "person.fill"
        }
    }
}

struct LiquidTabBar: View {
    @Binding var selectedTab: MainTab
    @Binding var selectedKind: TimelineKind
    var onCompose: () -> Void
    @Environment(ThemeSettings.self) private var theme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    if tab == .compose {
                        onCompose()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            selectedTab = tab
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: isSelected ? tab.selectedIcon : tab.icon)
                            .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                        Text(tab == .home ? shortKindLabel : tab.title)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? theme.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected && tab != .compose {
                            Capsule()
                                .fill(theme.accentColor.opacity(0.14))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if tab == .home {
                        ForEach(TimelineKind.allCases) { kind in
                            Button {
                                selectedKind = kind
                                selectedTab = .home
                            } label: {
                                Label(kind.label, systemImage: kind == selectedKind ? "checkmark" : kind.systemImage)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 14, x: 0, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var shortKindLabel: String {
        switch selectedKind {
        case .following: return "最新"
        case .original: return "原创"
        case .friendsCircle: return "好友圈"
        case .favorites: return "收藏"
        case .liked: return "赞"
        case .hot: return "热门"
        }
    }
}
