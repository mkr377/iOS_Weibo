import SwiftUI
import UIKit

// MARK: - Root Gallery Presentation & Live Source Bounds Tracking

struct GallerySourceIdentity: Equatable {
    let groupId: String
    let index: Int
}

struct GalleryPresentation: Identifiable {
    let id = UUID()
    let images: [FeedImage]
    let initialIndex: Int
    let sourceCollector: GalleryBoundsCollector?
    let initialSourceRect: CGRect?
    let sourceCornerRadius: CGFloat
}

/// Pure reference collector that holds weak references to lightweight UIView anchors
/// placed behind thumbnails. Querying `currentGlobalFrame(for:)` reads the exact
/// live window coordinates on demand with zero scroll-time overhead or SwiftUI re-renders.
final class GalleryBoundsCollector {
    private final class WeakViewBox {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    let groupId: String
    var cornerRadius: CGFloat
    private var anchors: [Int: WeakViewBox] = [:]

    init(groupId: String = UUID().uuidString, cornerRadius: CGFloat = 8) {
        self.groupId = groupId
        self.cornerRadius = cornerRadius
    }

    @MainActor
    func register(_ view: UIView, for index: Int) {
        anchors[index] = WeakViewBox(view)
    }

    @MainActor
    func unregister(_ view: UIView, for index: Int) {
        if let existing = anchors[index]?.view {
            if existing === view {
                anchors.removeValue(forKey: index)
            }
        } else {
            anchors.removeValue(forKey: index)
        }
    }

    @MainActor
    func currentGlobalFrame(for index: Int) -> CGRect? {
        guard let view = anchors[index]?.view,
              let window = view.window,
              !view.isHidden,
              view.bounds.width > 1,
              view.bounds.height > 1 else {
            return nil
        }
        let rect = view.convert(view.bounds, to: window)
        guard rect.width > 1,
              rect.height > 1,
              rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              window.bounds.intersects(rect) else {
            return nil
        }
        return rect
    }
}

private struct GallerySourceAnchor: UIViewRepresentable {
    let collector: GalleryBoundsCollector
    let index: Int

    func makeUIView(context: Context) -> AnchorUIView {
        let view = AnchorUIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.configure(collector: collector, index: index)
        return view
    }

    func updateUIView(_ uiView: AnchorUIView, context: Context) {
        uiView.configure(collector: collector, index: index)
    }

    final class AnchorUIView: UIView {
        private weak var collector: GalleryBoundsCollector?
        private var trackedIndex: Int = -1

        func configure(collector: GalleryBoundsCollector, index: Int) {
            if let oldCollector = self.collector,
               (oldCollector !== collector || trackedIndex != index) {
                oldCollector.unregister(self, for: trackedIndex)
            }
            self.collector = collector
            self.trackedIndex = index
            if window != nil {
                collector.register(self, for: index)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let collector, trackedIndex >= 0 else { return }
            if window != nil {
                collector.register(self, for: trackedIndex)
            } else {
                collector.unregister(self, for: trackedIndex)
            }
        }
    }
}

extension View {
    /// Registers a thumbnail's live window frame for shared-element zoom transitions
    /// and hides the source thumbnail while it is lifted into the fullscreen gallery.
    func trackGallerySource(
        collector: GalleryBoundsCollector,
        index: Int,
        isHidden: Bool
    ) -> some View {
        self
            .opacity(isHidden ? 0.0 : 1.0)
            .background(GallerySourceAnchor(collector: collector, index: index))
    }
}

// MARK: - Helpers

private struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

private enum GalleryTransitionPhase: Equatable {
    case opening
    case interactive
    case closing
}

@MainActor
private func currentWindowSafeAreaInsets() -> UIEdgeInsets {
    for scene in UIApplication.shared.connectedScenes {
        guard let windowScene = scene as? UIWindowScene else { continue }
        if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
            return keyWindow.safeAreaInsets
        }
        if let firstWindow = windowScene.windows.first {
            return firstWindow.safeAreaInsets
        }
    }
    return UIEdgeInsets(top: 54, left: 0, bottom: 34, right: 0)
}

private func cachedDisplayImage(for image: FeedImage) -> UIImage? {
    let loader = WeiboImageLoader.shared
    return loader.cachedImage(for: image.largeUrl)
        ?? loader.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: true))
        ?? loader.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: false))
        ?? loader.cachedImage(for: image.displayUrl(for: .saver, isSingleImage: true))
        ?? loader.cachedImage(for: image.displayUrl(for: .saver, isSingleImage: false))
        ?? loader.cachedImage(for: image.thumbnailUrl)
}

private func computeGalleryFitRect(containerSize: CGSize, imageAspect: CGFloat) -> CGRect {
    let safeW = max(containerSize.width, 1)
    let safeH = max(containerSize.height, 1)
    let safeAspect = max(0.08, min(imageAspect.isFinite && imageAspect > 0 ? imageAspect : 1.0, 12.0))
    let containerAspect = safeW / safeH
    let fitW: CGFloat
    let fitH: CGFloat
    if safeAspect > containerAspect {
        fitW = safeW
        fitH = safeW / safeAspect
    } else {
        fitH = safeH
        fitW = safeH * safeAspect
    }
    return CGRect(
        x: (safeW - fitW) / 2,
        y: (safeH - fitH) / 2,
        width: fitW,
        height: fitH
    )
}

private func imageAspectRatio(uiImage: UIImage?, feedImage: FeedImage?) -> CGFloat {
    if let uiImage, uiImage.size.width > 0, uiImage.size.height > 0 {
        return uiImage.size.width / uiImage.size.height
    }
    if let feedImage, let w = feedImage.width, let h = feedImage.height, w > 0, h > 0 {
        return CGFloat(w) / CGFloat(h)
    }
    return 1.0
}

// MARK: - Synchronized Source-Rect <-> Fullscreen Morph Layer

private struct GalleryMorphTransitionLayer: View, Animatable {
    let image: UIImage?
    let startRect: CGRect       // thumbnail rect in overlay coords (progress = 0)
    let endRect: CGRect         // expanded or drag-release rect in overlay coords (progress = 1)
    let startCornerRadius: CGFloat
    let maxBackdropAlpha: CGFloat
    let fadeOutOnZero: Bool
    var progress: CGFloat       // 0 = thumbnail, 1 = expanded

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = progress
        let clamped = min(max(t, 0), 1)
        let width = max(1, startRect.width + (endRect.width - startRect.width) * t)
        let height = max(1, startRect.height + (endRect.height - startRect.height) * t)
        let centerX = startRect.midX + (endRect.midX - startRect.midX) * t
        let centerY = startRect.midY + (endRect.midY - startRect.midY) * t
        let rawRadius = startCornerRadius * (1.0 - clamped)
        let cornerRadius = min(max(rawRadius, 0), min(width, height) / 2.0)
        let imageOpacity: CGFloat = fadeOutOnZero ? clamped : 1.0

        ZStack(alignment: .topLeading) {
            Color.black
                .opacity(maxBackdropAlpha * clamped)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .opacity(imageOpacity)
                    .position(x: centerX, y: centerY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Fullscreen Image Gallery Overlay (Transparent Backdrop + Source-Rect Zoom)

struct ImageGalleryView: View {
    let presentation: GalleryPresentation

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore

    @State private var currentIndex: Int
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var dragOffset: CGSize = .zero
    @State private var showActionMenu = false
    @State private var menuOpenedAt: Date = .distantPast
    @State private var isBusy = false
    @State private var statusToast: String?
    @State private var toastHideTask: Task<Void, Never>?
    @State private var shareItem: ShareFileItem?

    // Shared-element morph state
    @State private var phase: GalleryTransitionPhase
    @State private var morphProgress: CGFloat
    @State private var morphImage: UIImage?
    @State private var morphStartGlobalRect: CGRect?
    @State private var morphEndLocalRect: CGRect?
    @State private var morphStartCornerRadius: CGFloat
    @State private var morphMaxBackdropAlpha: CGFloat = 1.0
    @State private var morphFadeOutOnZero = false
    @State private var loadedImagesByIndex: [Int: UIImage] = [:]
    @State private var transitionTask: Task<Void, Never>?
    @State private var safeAreaInsets: UIEdgeInsets = .zero

    private var images: [FeedImage] { presentation.images }

    init(presentation: GalleryPresentation) {
        self.presentation = presentation
        let clamped = min(max(presentation.initialIndex, 0), max(0, presentation.images.count - 1))
        _currentIndex = State(initialValue: clamped)

        let initialFeedImage = presentation.images.indices.contains(clamped) ? presentation.images[clamped] : nil
        let initialUIImage = initialFeedImage.flatMap { cachedDisplayImage(for: $0) }
        let canMorphOpen = presentation.initialSourceRect != nil && initialUIImage != nil

        _phase = State(initialValue: .opening)
        _morphProgress = State(initialValue: 0.0)
        _morphImage = State(initialValue: initialUIImage)
        _morphStartGlobalRect = State(initialValue: canMorphOpen ? presentation.initialSourceRect : nil)
        _morphStartCornerRadius = State(initialValue: presentation.sourceCornerRadius)
        if let initialUIImage {
            _loadedImagesByIndex = State(initialValue: [clamped: initialUIImage])
        }
    }

    private var currentImage: FeedImage? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    private func dragDismissProgress(dragHeight: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let denom = max(containerHeight * 0.45, 220)
        return min(max(abs(dragHeight) / denom, 0), 1)
    }

    private func dragDismissScale(dragHeight: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let p = dragDismissProgress(dragHeight: dragHeight, containerHeight: containerHeight)
        let eased = 1.0 - pow(1.0 - p, 2.0)
        return 1.0 - 0.28 * eased
    }

    private func interactiveBackdropAlpha(dragHeight: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let p = dragDismissProgress(dragHeight: dragHeight, containerHeight: containerHeight)
        return max(0.0, 1.0 - p * 1.15)
    }

    private func chromeOpacity(containerHeight: CGFloat) -> CGFloat {
        switch phase {
        case .opening:
            return min(max(morphProgress, 0), 1)
        case .interactive:
            let p = dragDismissProgress(dragHeight: dragOffset.height, containerHeight: containerHeight)
            return max(0.0, 1.0 - p * 3.5)
        case .closing:
            return 0.0
        }
    }

    var body: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let overlayOrigin = geo.frame(in: .global).origin
            let dragScale = dragDismissScale(dragHeight: dragOffset.height, containerHeight: containerSize.height)
            let backdropAlpha = interactiveBackdropAlpha(dragHeight: dragOffset.height, containerHeight: containerSize.height)
            let uiChromeOpacity = chromeOpacity(containerHeight: containerSize.height)

            ZStack {
                // Interactive backdrop (transparent-friendly: reveals real feed underneath on drag!)
                if phase == .interactive {
                    Color.black
                        .opacity(backdropAlpha)
                }

                // Keep TabView mounted during opening so large image & Live Photo load immediately,
                // hidden until the opening morph lands at progress == 1.
                TabView(selection: $currentIndex) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                        ZoomableImagePage(
                            image: image,
                            isActive: index == currentIndex,
                            isInteractive: phase == .interactive,
                            bottomSafeInset: safeAreaInsets.bottom,
                            chromeOpacity: uiChromeOpacity,
                            scale: index == currentIndex ? $scale : .constant(1.0),
                            lastScale: index == currentIndex ? $lastScale : .constant(1.0),
                            canVerticalDismiss: {
                                phase == .interactive && !showActionMenu && scale <= 1.02
                            },
                            onImageResolved: { resolved in
                                loadedImagesByIndex[index] = resolved
                                if index == currentIndex && phase == .opening && morphImage == nil {
                                    morphImage = resolved
                                }
                            },
                            onSingleTap: {
                                guard phase == .interactive else { return }
                                if showActionMenu {
                                    dismissActionMenu()
                                } else {
                                    beginDismiss(
                                        containerSize: containerSize,
                                        overlayOrigin: overlayOrigin,
                                        dragTranslation: .zero
                                    )
                                }
                            },
                            onLongPressBegan: {
                                guard phase == .interactive, dragOffset == .zero else { return }
                                openActionMenu()
                            },
                            onVerticalDragChanged: { translation in
                                guard phase == .interactive, !showActionMenu, scale <= 1.02 else { return }
                                dragOffset = translation
                            },
                            onVerticalDragEnded: { translation, velocity in
                                guard phase == .interactive, !showActionMenu else {
                                    dragOffset = .zero
                                    return
                                }
                                let threshold = max(96.0, containerSize.height * 0.12)
                                if abs(translation.height) > threshold || abs(velocity.y) > 780.0 {
                                    beginDismiss(
                                        containerSize: containerSize,
                                        overlayOrigin: overlayOrigin,
                                        dragTranslation: translation
                                    )
                                } else {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                        dragOffset = .zero
                                    }
                                }
                            },
                            onLivePhotoFailed: {
                                showTransientToast("实况视频加载失败，可点击实况按钮重试")
                            }
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                .frame(width: containerSize.width, height: containerSize.height)
                .scaleEffect(phase == .interactive ? dragScale : 1.0)
                .offset(
                    x: phase == .interactive ? dragOffset.width * 0.85 : 0,
                    y: phase == .interactive ? dragOffset.height : 0
                )
                .opacity(phase == .interactive ? 1.0 : 0.0)
                .allowsHitTesting(phase == .interactive)

                // Dedicated shared-element morph layer during open & close transitions
                if phase != .interactive {
                    let activeImage = morphImage ?? loadedImagesByIndex[currentIndex]
                    let activeAspect = imageAspectRatio(uiImage: activeImage, feedImage: currentImage)
                    let defaultFitRect = computeGalleryFitRect(containerSize: containerSize, imageAspect: activeAspect)
                    let targetEndRect = morphEndLocalRect ?? defaultFitRect
                    let localStartRect: CGRect = {
                        if let globalRect = morphStartGlobalRect {
                            return CGRect(
                                x: globalRect.origin.x - overlayOrigin.x,
                                y: globalRect.origin.y - overlayOrigin.y,
                                width: globalRect.width,
                                height: globalRect.height
                            )
                        }
                        // Fallback when source rect is off-screen: subtle scale/fade around current position
                        let w = targetEndRect.width * 0.78
                        let h = targetEndRect.height * 0.78
                        let driftY: CGFloat = dragOffset.height == 0 ? 0 : (dragOffset.height > 0 ? 44 : -44)
                        return CGRect(
                            x: targetEndRect.midX - w / 2,
                            y: targetEndRect.midY + driftY - h / 2,
                            width: w,
                            height: h
                        )
                    }()

                    GalleryMorphTransitionLayer(
                        image: activeImage,
                        startRect: localStartRect,
                        endRect: targetEndRect,
                        startCornerRadius: morphStartGlobalRect != nil ? morphStartCornerRadius : 12,
                        maxBackdropAlpha: morphMaxBackdropAlpha,
                        fadeOutOnZero: morphFadeOutOnZero || morphStartGlobalRect == nil,
                        progress: morphProgress
                    )
                    .contentShape(Rectangle())
                }

                // Minimal top indicator & bottom toast (Android-matching: no close/save buttons at top)
                VStack {
                    if images.count > 1 {
                        Text("\(currentIndex + 1) / \(images.count)")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                            .padding(.top, max(safeAreaInsets.top, 14) + 8)
                            .opacity(uiChromeOpacity)
                    }

                    Spacer()

                    if let statusToast {
                        HStack(spacing: 8) {
                            if isBusy {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.8)
                            }
                            Text(statusToast)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.76), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                        )
                        .padding(.bottom, max(safeAreaInsets.bottom, 16) + 22)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .allowsHitTesting(false)

                // Android-style long-press action menu (Save / Save All / Share)
                if showActionMenu && phase == .interactive {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if Date().timeIntervalSince(menuOpenedAt) > 0.15 {
                                dismissActionMenu()
                            }
                        }
                        .transition(.opacity)

                    actionMenuCard
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
        }
        .ignoresSafeArea()
        .onAppear {
            safeAreaInsets = currentWindowSafeAreaInsets()
            InlineVideoPlaybackManager.shared.stopAll()
            startOpeningTransition()
        }
        .onDisappear {
            transitionTask?.cancel()
            transitionTask = nil
            toastHideTask?.cancel()
            toastHideTask = nil
            if coordinator.galleryPresentation?.id != presentation.id {
                coordinator.setHiddenGallerySource(groupId: nil, index: nil)
            }
        }
        .task(id: currentIndex) {
            let cookie = accountStore.activeAccount?.cookieHeader
            await WeiboLivePhotoCache.shared.prefetch(images: images, around: currentIndex, cookie: cookie)
        }
        .onChange(of: currentIndex) { _, newIndex in
            scale = 1.0
            lastScale = 1.0
            dragOffset = .zero
            if showActionMenu {
                showActionMenu = false
            }
            if phase != .closing, let groupId = presentation.sourceCollector?.groupId {
                coordinator.setHiddenGallerySource(groupId: groupId, index: newIndex)
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
                .ignoresSafeArea()
        }
    }

    // MARK: - Open & Close Shared-Element Transitions

    @MainActor
    private func startOpeningTransition() {
        transitionTask?.cancel()

        if let groupId = presentation.sourceCollector?.groupId,
           morphStartGlobalRect != nil {
            coordinator.setHiddenGallerySource(groupId: groupId, index: currentIndex)
        }

        let hasSourceMorph = morphStartGlobalRect != nil && morphImage != nil
        morphMaxBackdropAlpha = 1.0
        morphFadeOutOnZero = !hasSourceMorph
        morphEndLocalRect = nil
        morphProgress = 0.0

        transitionTask = Task { @MainActor in
            // Wait one display tick so SwiftUI commits the initial progress == 0 frame at sourceRect
            // before launching the spring expansion (prevents CATransaction coalescing).
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, phase == .opening else { return }

            if hasSourceMorph {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                    morphProgress = 1.0
                }
                try? await Task.sleep(for: .milliseconds(275))
            } else {
                withAnimation(.easeOut(duration: 0.20)) {
                    morphProgress = 1.0
                }
                try? await Task.sleep(for: .milliseconds(210))
            }

            guard !Task.isCancelled, phase == .opening else { return }
            phase = .interactive
            if let groupId = presentation.sourceCollector?.groupId {
                coordinator.setHiddenGallerySource(groupId: groupId, index: currentIndex)
            }
        }
    }

    @MainActor
    private func beginDismiss(
        containerSize: CGSize,
        overlayOrigin: CGPoint,
        dragTranslation: CGSize
    ) {
        guard phase != .closing else { return }
        transitionTask?.cancel()
        showActionMenu = false

        let activeDisplayImage = loadedImagesByIndex[currentIndex]
            ?? currentImage.flatMap { cachedDisplayImage(for: $0) }
            ?? morphImage
        let aspect = imageAspectRatio(uiImage: activeDisplayImage, feedImage: currentImage)
        let fitRect = computeGalleryFitRect(containerSize: containerSize, imageAspect: aspect)

        // Exact current displayed rect matching interactive `.scaleEffect(dragScale).offset(...)`
        let dragScale = dragDismissScale(dragHeight: dragTranslation.height, containerHeight: containerSize.height)
        let currentW = fitRect.width * dragScale
        let currentH = fitRect.height * dragScale
        let releaseLocalRect = CGRect(
            x: containerSize.width / 2 + dragTranslation.width * 0.85 - currentW / 2,
            y: containerSize.height / 2 + dragTranslation.height - currentH / 2,
            width: currentW,
            height: currentH
        )
        let startBackdropAlpha = interactiveBackdropAlpha(dragHeight: dragTranslation.height, containerHeight: containerSize.height)

        // Resolve live target thumbnail rect for the currently viewed page
        let liveTargetGlobalRect: CGRect? = presentation.sourceCollector?.currentGlobalFrame(for: currentIndex)
            ?? (currentIndex == presentation.initialIndex ? presentation.initialSourceRect : nil)

        morphImage = activeDisplayImage
        morphEndLocalRect = releaseLocalRect
        morphStartGlobalRect = liveTargetGlobalRect
        morphStartCornerRadius = presentation.sourceCornerRadius
        morphMaxBackdropAlpha = startBackdropAlpha
        morphFadeOutOnZero = (liveTargetGlobalRect == nil || activeDisplayImage == nil)
        morphProgress = 1.0

        if let groupId = presentation.sourceCollector?.groupId, liveTargetGlobalRect != nil {
            coordinator.setHiddenGallerySource(groupId: groupId, index: currentIndex)
        } else {
            coordinator.setHiddenGallerySource(groupId: nil, index: nil)
        }

        phase = .closing

        transitionTask = Task { @MainActor in
            // Commit one seamless handoff frame at progress == 1 before flying back to targetRect.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }

            if liveTargetGlobalRect != nil && activeDisplayImage != nil {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.90)) {
                    morphProgress = 0.0
                }
                try? await Task.sleep(for: .milliseconds(255))
            } else {
                withAnimation(.easeOut(duration: 0.20)) {
                    morphProgress = 0.0
                }
                try? await Task.sleep(for: .milliseconds(210))
            }

            guard !Task.isCancelled else { return }
            // Reveal the underlying thumbnail first, wait ~2 frames so it renders underneath,
            // then remove the overlay cleanly without flashing an empty hole.
            coordinator.setHiddenGallerySource(groupId: nil, index: nil)
            try? await Task.sleep(for: .milliseconds(32))
            guard !Task.isCancelled else { return }
            coordinator.finishGalleryDismiss(id: presentation.id)
        }
    }

    // MARK: - Long-Press Menu Card

    private var actionMenuCard: some View {
        VStack(spacing: 0) {
            actionMenuRow(
                title: "保存",
                systemImage: "arrow.down.to.line",
                disabled: isBusy
            ) {
                dismissActionMenu()
                Task { await saveCurrentImage() }
            }

            if images.count > 1 {
                Divider()
                    .background(.white.opacity(0.16))
                    .padding(.horizontal, 14)

                actionMenuRow(
                    title: "保存全部",
                    systemImage: "square.and.arrow.down.on.square",
                    disabled: isBusy
                ) {
                    dismissActionMenu()
                    Task { await saveAllImages() }
                }
            }

            Divider()
                .background(.white.opacity(0.16))
                .padding(.horizontal, 14)

            actionMenuRow(
                title: "分享",
                systemImage: "square.and.arrow.up",
                disabled: isBusy
            ) {
                dismissActionMenu()
                Task { await shareCurrentImage() }
            }
        }
        .frame(width: 224)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.45), radius: 22, x: 0, y: 10)
    }

    private func actionMenuRow(
        title: String,
        systemImage: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1.0)
    }

    private func openActionMenu() {
        guard !showActionMenu else { return }
        menuOpenedAt = Date()
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
            showActionMenu = true
        }
    }

    private func dismissActionMenu() {
        withAnimation(.easeOut(duration: 0.16)) {
            showActionMenu = false
        }
    }

    // MARK: - Save / Save All / Share Actions

    private func saveCurrentImage() async {
        guard !isBusy, let target = currentImage else { return }
        isBusy = true
        if target.isLivePhoto {
            showPersistentToast("正在保存实况照片…")
        }
        defer { isBusy = false }

        do {
            let outcome = try await WeiboMediaSaver.saveImage(
                target,
                cookie: accountStore.activeAccount?.cookieHeader
            )
            switch outcome {
            case .savedLivePhoto:
                showTransientToast("已保存实况照片到相册")
            case .savedGif:
                showTransientToast("已保存动图到相册")
            case .savedPhoto:
                showTransientToast("已保存到相册")
            }
        } catch {
            showTransientToast(error.localizedDescription)
        }
    }

    private func saveAllImages() async {
        guard !isBusy, !images.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }

        guard await WeiboMediaSaver.ensurePhotoAddPermission() else {
            showTransientToast(WeiboMediaSaveError.permissionDenied.localizedDescription)
            return
        }

        let cookie = accountStore.activeAccount?.cookieHeader
        let total = images.count
        var savedCount = 0

        for (index, item) in images.enumerated() {
            showPersistentToast("正在保存 \(index + 1) / \(total)…")
            if (try? await WeiboMediaSaver.saveImage(item, cookie: cookie)) != nil {
                savedCount += 1
            }
        }

        if savedCount == total {
            showTransientToast("已保存全部 \(total) 张图片")
        } else if savedCount > 0 {
            showTransientToast("已保存 \(savedCount) / \(total) 张图片")
        } else {
            showTransientToast("保存失败，请稍后重试")
        }
    }

    private func shareCurrentImage() async {
        guard !isBusy, let target = currentImage else { return }
        isBusy = true
        showPersistentToast("正在准备分享…")
        defer { isBusy = false }

        do {
            let fileURL = try await WeiboMediaSaver.prepareShareItem(for: target)
            clearToastImmediately()
            shareItem = ShareFileItem(url: fileURL)
        } catch {
            showTransientToast("分享失败，请稍后重试")
        }
    }

    private func showPersistentToast(_ text: String) {
        toastHideTask?.cancel()
        toastHideTask = nil
        withAnimation(.easeOut(duration: 0.16)) {
            statusToast = text
        }
    }

    private func showTransientToast(_ text: String) {
        toastHideTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            statusToast = text
        }
        toastHideTask = Task {
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.18)) {
                    statusToast = nil
                }
            }
        }
    }

    private func clearToastImmediately() {
        toastHideTask?.cancel()
        toastHideTask = nil
        withAnimation(.easeOut(duration: 0.12)) {
            statusToast = nil
        }
    }
}

// MARK: - Single Zoomable Page with Live Photo Support

private struct ZoomableImagePage: View {
    let image: FeedImage
    let isActive: Bool
    let isInteractive: Bool
    let bottomSafeInset: CGFloat
    let chromeOpacity: CGFloat
    @Binding var scale: CGFloat
    @Binding var lastScale: CGFloat
    let canVerticalDismiss: () -> Bool
    let onImageResolved: (UIImage) -> Void
    let onSingleTap: () -> Void
    let onLongPressBegan: () -> Void
    let onVerticalDragChanged: (CGSize) -> Void
    let onVerticalDragEnded: (CGSize, CGPoint) -> Void
    let onLivePhotoFailed: () -> Void

    @State private var fullImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var failed = false
    @State private var isLivePlaying: Bool
    @State private var isLiveLoading = false
    @State private var livePlayToken: Int

    init(
        image: FeedImage,
        isActive: Bool,
        isInteractive: Bool,
        bottomSafeInset: CGFloat,
        chromeOpacity: CGFloat,
        scale: Binding<CGFloat>,
        lastScale: Binding<CGFloat>,
        canVerticalDismiss: @escaping () -> Bool,
        onImageResolved: @escaping (UIImage) -> Void,
        onSingleTap: @escaping () -> Void,
        onLongPressBegan: @escaping () -> Void,
        onVerticalDragChanged: @escaping (CGSize) -> Void,
        onVerticalDragEnded: @escaping (CGSize, CGPoint) -> Void,
        onLivePhotoFailed: @escaping () -> Void
    ) {
        self.image = image
        self.isActive = isActive
        self.isInteractive = isInteractive
        self.bottomSafeInset = bottomSafeInset
        self.chromeOpacity = chromeOpacity
        self._scale = scale
        self._lastScale = lastScale
        self.canVerticalDismiss = canVerticalDismiss
        self.onImageResolved = onImageResolved
        self.onSingleTap = onSingleTap
        self.onLongPressBegan = onLongPressBegan
        self.onVerticalDragChanged = onVerticalDragChanged
        self.onVerticalDragEnded = onVerticalDragEnded
        self.onLivePhotoFailed = onLivePhotoFailed

        let cachedFull = WeiboImageLoader.shared.cachedImage(for: image.largeUrl)
        let cachedPreview = cachedFull ?? cachedDisplayImage(for: image)

        _fullImage = State(initialValue: cachedFull)
        _previewImage = State(initialValue: cachedPreview)
        let autoPlay = isActive && isInteractive && image.isLivePhoto
        _isLivePlaying = State(initialValue: autoPlay)
        _livePlayToken = State(initialValue: autoPlay ? 1 : 0)
    }

    var body: some View {
        ZStack {
            if let display = fullImage ?? previewImage {
                ZStack {
                    Color.clear

                    Image(uiImage: display)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            if image.isLivePhoto {
                                LivePhotoOverlayPlayer(
                                    image: image,
                                    isPlaying: isActive && isInteractive && isLivePlaying,
                                    playToken: livePlayToken,
                                    videoGravity: .resizeAspectFill,
                                    muted: false,
                                    onLoadingChanged: { loading in
                                        isLiveLoading = loading
                                    },
                                    onEnded: {
                                        isLiveLoading = false
                                        isLivePlaying = false
                                    },
                                    onFailed: {
                                        isLiveLoading = false
                                        onLivePhotoFailed()
                                    }
                                )
                            }
                        }
                        .clipped()
                        .scaleEffect(scale)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    GalleryTouchOverlay(
                        longPressDuration: 0.30,
                        canVerticalDismiss: canVerticalDismiss,
                        onSingleTap: {
                            if scale <= 1.05 { onSingleTap() }
                        },
                        onDoubleTap: {
                            toggleDoubleTapZoom()
                        },
                        onLongPressBegan: {
                            onLongPressBegan()
                        },
                        onVerticalDragChanged: onVerticalDragChanged,
                        onVerticalDragEnded: onVerticalDragEnded
                    )
                }
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            scale = min(max(lastScale * value.magnification, 1.0), 5.0)
                        }
                        .onEnded { _ in
                            lastScale = scale
                        }
                )

                if fullImage == nil {
                    ProgressView()
                        .tint(.white)
                        .allowsHitTesting(false)
                }
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.gray)
                    Text("图片加载失败")
                        .font(.footnote)
                        .foregroundStyle(.gray)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { onSingleTap() }
            } else {
                ZStack {
                    Color.clear
                    if image.isLivePhoto {
                        // Start downloading & playing immediately even while still image finishes decoding.
                        LivePhotoOverlayPlayer(
                            image: image,
                            isPlaying: isActive && isInteractive && isLivePlaying,
                            playToken: livePlayToken,
                            videoGravity: .resizeAspect,
                            muted: false,
                            onLoadingChanged: { loading in
                                isLiveLoading = loading
                            },
                            onEnded: {
                                isLiveLoading = false
                                isLivePlaying = false
                            },
                            onFailed: {
                                isLiveLoading = false
                                onLivePhotoFailed()
                            }
                        )
                    }
                    ProgressView().tint(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { onSingleTap() }
            }

            // Live Photo click-to-play / replay button (sits above touch overlay so clicks never dismiss)
            if image.isLivePhoto {
                VStack {
                    Spacer()
                    HStack {
                        Button {
                            toggleLivePlayback()
                        } label: {
                            HStack(spacing: 5) {
                                if isLiveLoading {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.72)
                                        .frame(width: 14, height: 14)
                                } else {
                                    Image(systemName: isLivePlaying ? "livephoto.play" : "livephoto")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .symbolEffect(.pulse, isActive: isLivePlaying)
                                }
                                Text(isLiveLoading ? "加载中" : (isLivePlaying ? "播放中" : "实况"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.56), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(.white.opacity(isLivePlaying ? 0.55 : 0.24), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 16)
                        .padding(.bottom, max(bottomSafeInset, 16) + 14)
                        .opacity(chromeOpacity)

                        Spacer()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onChange(of: isActive) { _, active in
            if active && isInteractive && image.isLivePhoto {
                triggerLivePlayback()
            } else {
                isLiveLoading = false
                isLivePlaying = false
            }
        }
        .onChange(of: isInteractive) { _, interactive in
            if interactive && isActive && image.isLivePhoto {
                triggerLivePlayback()
            } else if !interactive {
                isLiveLoading = false
                isLivePlaying = false
            }
        }
        .onDisappear {
            isLiveLoading = false
            isLivePlaying = false
        }
        .task(id: image.largeUrl) {
            failed = false
            if previewImage == nil {
                previewImage = cachedDisplayImage(for: image)
            }
            if let existing = fullImage ?? previewImage {
                onImageResolved(existing)
            }
            if let cachedLarge = WeiboImageLoader.shared.cachedImage(for: image.largeUrl) {
                fullImage = cachedLarge
                onImageResolved(cachedLarge)
                return
            }
            if let loaded = await WeiboImageLoader.shared.loadImage(from: image.largeUrl) {
                fullImage = loaded
                onImageResolved(loaded)
            } else if previewImage == nil {
                if let thumb = await WeiboImageLoader.shared.loadImage(from: image.thumbnailUrl) {
                    fullImage = thumb
                    onImageResolved(thumb)
                } else {
                    failed = true
                }
            }
        }
    }

    private func toggleDoubleTapZoom() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            if scale > 1.2 {
                scale = 1.0
                lastScale = 1.0
            } else {
                scale = 2.5
                lastScale = 2.5
            }
        }
    }

    private func triggerLivePlayback() {
        livePlayToken += 1
        isLivePlaying = true
    }

    private func toggleLivePlayback() {
        if isLivePlaying {
            isLiveLoading = false
            isLivePlaying = false
        } else {
            triggerLivePlayback()
        }
    }
}
