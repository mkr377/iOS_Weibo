import SwiftUI
import UIKit

enum MainTab: Int, CaseIterable, Identifiable {
    case home
    case messages
    case search
    case compose
    case mine

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: return "最新微博"
        case .messages: return "消息"
        case .search: return "搜索"
        case .compose: return "写微博"
        case .mine: return "我的"
        }
    }

    var assetName: String {
        switch self {
        case .home: return "tab_home"
        case .messages: return "tab_messages"
        case .search: return "tab_search"
        case .compose: return "tab_compose"
        case .mine: return "tab_mine"
        }
    }
}

// MARK: - Original iOS Liquid Frosted Capsule Tab Bar (Zero Scale-Up On Tap/Drag)

struct LiquidTabBar: View {
    @Binding var selectedTab: MainTab
    let visibleTabs: [MainTab]
    let timelineLabel: String
    let isMenuExpanded: Bool
    let onTapTab: (MainTab) -> Void
    let onLongPressHome: () -> Void

    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var dragHoverIndex: Int?

    private let barHeight: CGFloat = 64

    var body: some View {
        let tabs = visibleTabs.isEmpty ? MainTab.allCases : visibleTabs
        let activeIndex = tabs.firstIndex(of: selectedTab) ?? 0
        let displayIndex = dragHoverIndex ?? activeIndex

        GeometryReader { geo in
            let horizontalInset: CGFloat = 5
            let usableWidth = max(1, geo.size.width - horizontalInset * 2)
            let slotWidth = usableWidth / CGFloat(tabs.count)
            let pillWidth = max(56, slotWidth - 2)
            let pillCenterX = horizontalInset + slotWidth * (CGFloat(displayIndex) + 0.5)

            ZStack(alignment: .leading) {
                // Base iOS frosted liquid capsule
                liquidBarBackground

                // Sliding glass selection capsule (no magnification/zoom)
                selectionCapsule
                    .frame(width: pillWidth, height: barHeight - 10)
                    .position(x: pillCenterX, y: barHeight / 2)
                    .animation(.spring(response: 0.30, dampingFraction: 0.82), value: displayIndex)

                // Tab icons & labels
                HStack(spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        let isHighlighted = (index == displayIndex)
                        tabItemView(tab: tab, isHighlighted: isHighlighted)
                            .frame(width: slotWidth, height: barHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onTapTab(tab)
                            }
                            .onLongPressGesture(minimumDuration: 0.36) {
                                if tab == .home {
                                    let feedback = UIImpactFeedbackGenerator(style: .medium)
                                    feedback.impactOccurred()
                                    onLongPressHome()
                                }
                            }
                    }
                }
                .padding(.horizontal, horizontalInset)
            }
            .frame(height: barHeight)
            .contentShape(Capsule())
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        let localX = value.location.x - horizontalInset
                        let rawIdx = Int(floor(localX / slotWidth))
                        let clamped = min(max(rawIdx, 0), tabs.count - 1)
                        if dragHoverIndex != clamped {
                            dragHoverIndex = clamped
                            let feedback = UISelectionFeedbackGenerator()
                            feedback.selectionChanged()
                        }
                    }
                    .onEnded { _ in
                        if let target = dragHoverIndex, tabs.indices.contains(target) {
                            onTapTab(tabs[target])
                        }
                        dragHoverIndex = nil
                    }
            )
        }
        .frame(height: barHeight)
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private var liquidBarBackground: some View {
        let frost = min(max(theme.bottomBarFrostAmount, 0.15), 1.0)
        let glass = min(max(theme.bottomBarGlassAmount, 0.0), 1.0)
        let tintAlpha = colorScheme == .dark
            ? (0.28 + frost * 0.34)
            : (0.36 + frost * 0.34)
        let borderOpacity = colorScheme == .dark
            ? (0.14 + glass * 0.14)
            : (0.45 + glass * 0.30)

        return Capsule()
            .fill(.ultraThinMaterial)
            .overlay(
                Capsule()
                    .fill(
                        colorScheme == .dark
                            ? Color(hex: 0x1C1C1E).opacity(tintAlpha)
                            : Color.white.opacity(tintAlpha)
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(borderOpacity), Color.white.opacity(0.06)]
                                : [Color.white.opacity(borderOpacity), Color.black.opacity(0.07)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.11),
                radius: 16,
                x: 0,
                y: 6
            )
    }

    private var selectionCapsule: some View {
        let glass = min(max(theme.bottomBarGlassAmount, 0.0), 1.0)
        return Capsule()
            .fill(
                colorScheme == .dark
                    ? Color.white.opacity(0.11 + glass * 0.06)
                    : Color.black.opacity(0.055 + glass * 0.03)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(0.14)
                            : Color.white.opacity(0.75),
                        lineWidth: 0.6
                    )
            )
    }

    private func tabItemView(tab: MainTab, isHighlighted: Bool) -> some View {
        let activeColor = theme.accentColor
        let inactiveColor = colorScheme == .dark ? Color(hex: 0xD0D0D0) : Color(hex: 0x111111)
        let tint = isHighlighted ? activeColor : inactiveColor
        let label = tab == .home ? timelineLabel : tab.title

        return VStack(spacing: 3) {
            Image(tab.assetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(tint)

            Text(label)
                .font(.system(size: 10, weight: isHighlighted ? .semibold : .regular))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Long-Press Floating Frosted Timeline Channel & Custom Groups Menu

struct TimelineMenuOverlay: View {
    let selection: TimelineSelection
    let customGroups: [TimelineGroup]
    let onSelect: (TimelineSelection) -> Void
    let onDismiss: () -> Void

    @Environment(ThemeSettings.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(TimelineKind.primaryMenuKinds) { kind in
                        menuRow(
                            title: kind.label,
                            isSelected: selection == .builtIn(kind)
                        ) {
                            onSelect(.builtIn(kind))
                        }
                    }

                    if !customGroups.isEmpty {
                        menuDivider

                        Text("我的分组")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppPalette.secondaryText(colorScheme))
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                            .padding(.bottom, 4)

                        ForEach(customGroups) { group in
                            menuRow(
                                title: group.name,
                                isSelected: selection == .customGroup(group)
                            ) {
                                onSelect(.customGroup(group))
                            }
                        }
                    }

                    menuDivider

                    ForEach(TimelineKind.secondaryMenuKinds) { kind in
                        menuRow(
                            title: kind.label,
                            isSelected: selection == .builtIn(kind)
                        ) {
                            onSelect(.builtIn(kind))
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(width: 168)
            .frame(maxHeight: 480)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(colorScheme == .dark ? Color(hex: 0x1C1C1E).opacity(0.45) : Color.white.opacity(0.42))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.75),
                                lineWidth: 0.75
                            )
                    )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 22, x: 0, y: 10)
            .padding(.leading, 22)
            .padding(.bottom, 80)
            .transition(
                .asymmetric(
                    insertion: .scale(scale: 0.86, anchor: .bottomLeading).combined(with: .opacity),
                    removal: .scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity)
                )
            )
        }
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
    }

    private func menuRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.accentColor : AppPalette.primaryText(colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
