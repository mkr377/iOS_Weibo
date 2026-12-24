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

// MARK: - True Continuous 0%..100% Variable Backdrop Blur (Matches Android 0..26dp Blur)

final class VariableIntensityVisualEffectView: UIVisualEffectView {
    private var animator: UIViewPropertyAnimator?
    private var currentIntensity: CGFloat = 0
    private var currentIsDark: Bool = false

    override init(effect: UIVisualEffect?) {
        super.init(effect: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        animator?.stopAnimation(true)
        animator = nil
    }

    func update(intensity: Double, isDark: Bool) {
        let clamped = CGFloat(min(max(intensity, 0.0), 1.0))
        let styleChanged = (isDark != currentIsDark)
        if !styleChanged && abs(clamped - currentIntensity) < 0.002 && (clamped <= 0.004 || animator != nil) {
            return
        }
        currentIntensity = clamped
        currentIsDark = isDark

        if clamped <= 0.004 {
            animator?.stopAnimation(true)
            animator = nil
            self.effect = nil
            return
        }

        let mappedFraction = min(max(CGFloat(pow(Double(clamped), 1.32) * 0.86), 0.001), 0.999)
        if !styleChanged, let existing = animator {
            existing.fractionComplete = mappedFraction
        } else {
            rebuildBlur()
        }
    }

    @objc private func handleWillEnterForeground() {
        rebuildBlur()
    }

    private func rebuildBlur() {
        animator?.stopAnimation(true)
        animator = nil

        guard currentIntensity > 0.004 else {
            self.effect = nil
            return
        }

        let targetStyle: UIBlurEffect.Style = currentIsDark ? .dark : .light
        let blurEffect = UIBlurEffect(style: targetStyle)
        self.effect = nil

        // Perceptual curve mapping 0..1 to roughly 0..26pt backdrop blur (matching Android 26dp * frost)
        let mappedFraction = CGFloat(pow(Double(currentIntensity), 1.32) * 0.86)

        let propAnimator = UIViewPropertyAnimator(duration: 1.0, curve: .linear) { [weak self] in
            self?.effect = blurEffect
        }
        propAnimator.pausesOnCompletion = true
        propAnimator.fractionComplete = min(max(mappedFraction, 0.001), 0.999)
        self.animator = propAnimator
    }
}

struct VariableBlurView: UIViewRepresentable {
    let intensity: Double
    let isDark: Bool

    func makeUIView(context: Context) -> VariableIntensityVisualEffectView {
        let view = VariableIntensityVisualEffectView(effect: nil)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.update(intensity: intensity, isDark: isDark)
        return view
    }

    func updateUIView(_ uiView: VariableIntensityVisualEffectView, context: Context) {
        uiView.update(intensity: intensity, isDark: isDark)
    }
}

// MARK: - Shared Liquid Glass Surface (Exact Formula Parity With Android BottomBarGlassSettings.kt)

struct LiquidGlassSurface: View {
    let cornerRadius: CGFloat
    let frostAmount: Double
    let glassAmount: Double
    var showShadow: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let frost = min(max(frostAmount, 0.0), 1.0)
        let glass = min(max(glassAmount, 0.0), 1.0)
        let isLight = colorScheme == .light

        // Android exact formulas:
        // surfaceAlpha = 0.60 * frost (light: #F6F6F9, dark: #1C1C20 * 1.07 capped at 0.70)
        let surfaceAlpha = 0.60 * frost
        let surfaceColor = isLight
            ? Color(hex: 0xF6F6F9).opacity(surfaceAlpha)
            : Color(hex: 0x1C1C20).opacity(min(surfaceAlpha * 1.07, 0.70))

        let topSheen = Color.white.opacity((isLight ? 0.14 : 0.06) * frost)
        let hairlineBorder = isLight
            ? Color.black.opacity(0.06 * frost)
            : Color.white.opacity(0.12 * frost)

        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            // 1. Continuous variable backdrop blur (0% = completely clear 0pt, 100% = ~26pt)
            VariableBlurView(intensity: frost, isDark: !isLight)
                .clipShape(shape)

            // 2. Android-matched tinted glass surface
            shape.fill(surfaceColor)

            // 3. Soft vertical top sheen
            if frost > 0.004 {
                shape.fill(
                    LinearGradient(
                        colors: [topSheen, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }

            // 4. Frosted specular rim when frost > 0 & glass == 0
            if frost > 0.004 && glass <= 0.004 {
                shape.strokeBorder(
                    Color.white.opacity((isLight ? 0.42 : 0.10) * frost),
                    lineWidth: 0.75
                )
                shape.strokeBorder(hairlineBorder, lineWidth: 0.75)
            } else if frost > 0.004 {
                shape.strokeBorder(hairlineBorder, lineWidth: 0.75)
            }

            // 5. Liquid Glass edge refraction & specular dispersion when glassAmount > 0
            if glass > 0.004 {
                // Top-left to bottom-right refractive rim highlight
                shape.strokeBorder(
                    LinearGradient(
                        colors: isLight
                            ? [
                                Color.white.opacity(0.45 + 0.50 * glass),
                                Color.white.opacity(0.08 * glass),
                                Color.black.opacity(0.06 * glass),
                                Color.white.opacity(0.32 + 0.45 * glass),
                            ]
                            : [
                                Color.white.opacity(0.28 + 0.45 * glass),
                                Color.white.opacity(0.05 * glass),
                                Color.black.opacity(0.18 * glass),
                                Color.white.opacity(0.20 + 0.35 * glass),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9 + 1.35 * glass
                )

                // Inner curved lens refraction arc (top highlight + bottom caustic)
                shape
                    .inset(by: 1.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity((isLight ? 0.35 : 0.22) * glass),
                                .clear,
                                .clear,
                                Color.white.opacity((isLight ? 0.20 : 0.12) * glass),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.2 + 1.8 * glass
                    )
                    .blur(radius: 0.6 + 1.2 * glass)
                    .clipShape(shape)
            } else if frost <= 0.004 {
                // At 0% frost & 0% glass: barely visible glass contour so bar boundaries stay legible
                shape.strokeBorder(
                    isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.10),
                    lineWidth: 0.5
                )
            }
        }
        .shadow(
            color: showShadow
                ? Color.black.opacity((isLight ? 0.10 : 0.30) * max(0.35, max(frost, glass)))
                : .clear,
            radius: 18,
            x: 0,
            y: 5
        )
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
    @State private var isPressing = false

    private let barHeight: CGFloat = 64

    var body: some View {
        let tabs = visibleTabs.ifEmpty(MainTab.allCases)
        let activeIndex = tabs.firstIndex(of: selectedTab) ?? 0
        let displayIndex = dragHoverIndex ?? activeIndex

        GeometryReader { geo in
            let horizontalInset: CGFloat = 4
            let usableWidth = max(1, geo.size.width - horizontalInset * 2)
            let slotWidth = usableWidth / CGFloat(tabs.count)
            let pillWidth = max(56, slotWidth)
            let pillCenterX = horizontalInset + slotWidth * (CGFloat(displayIndex) + 0.5)

            ZStack(alignment: .leading) {
                // Exact Android-matched Liquid Glass backdrop
                LiquidGlassSurface(
                    cornerRadius: barHeight / 2,
                    frostAmount: theme.bottomBarFrostAmount,
                    glassAmount: theme.bottomBarGlassAmount
                )

                // Exact Android-matched selection pill (height 56pt, alpha 0.075 light / 0.13 dark, zero scale-up)
                selectionCapsule
                    .frame(width: pillWidth, height: 56)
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
                        isPressing = true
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
                        isPressing = false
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

    private var selectionCapsule: some View {
        let pressDelta = isPressing ? 1.0 : 0.0
        let fill: Color = colorScheme == .light
            ? Color.black.opacity(0.075 + 0.03 * pressDelta)
            : Color.white.opacity(0.13 + 0.05 * pressDelta)
        return Capsule().fill(fill)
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

private extension Array {
    func ifEmpty(_ fallback: [Element]) -> [Element] {
        isEmpty ? fallback : self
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
            .background(
                LiquidGlassSurface(
                    cornerRadius: 24,
                    frostAmount: max(theme.bottomBarFrostAmount, 0.55),
                    glassAmount: theme.bottomBarGlassAmount
                )
            )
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
