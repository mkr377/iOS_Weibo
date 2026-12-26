import SwiftUI
import UIKit

private struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ImageGalleryView: View {
    let images: [FeedImage]
    let initialIndex: Int

    @Environment(\.dismiss) private var dismiss
    @Environment(WeiboAccountStore.self) private var accountStore

    @State private var currentIndex: Int
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var dragOffsetY: CGFloat = 0
    @State private var showActionMenu = false
    @State private var menuOpenedAt: Date = .distantPast
    @State private var isBusy = false
    @State private var statusToast: String?
    @State private var toastHideTask: Task<Void, Never>?
    @State private var shareItem: ShareFileItem?

    init(images: [FeedImage], initialIndex: Int) {
        self.images = images
        self.initialIndex = initialIndex
        _currentIndex = State(initialValue: min(max(initialIndex, 0), max(0, images.count - 1)))
    }

    private var currentImage: FeedImage? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(max(0.22, 1.0 - abs(dragOffsetY) / 380.0))
                .ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    ZoomableImagePage(
                        image: image,
                        isActive: index == currentIndex,
                        scale: index == currentIndex ? $scale : .constant(1.0),
                        lastScale: index == currentIndex ? $lastScale : .constant(1.0),
                        onSingleTap: {
                            if showActionMenu {
                                dismissActionMenu()
                            } else {
                                dismiss()
                            }
                        },
                        onLongPressBegan: {
                            openActionMenu()
                        },
                        onLivePhotoFailed: {
                            showTransientToast("实况视频加载失败，可点击实况按钮重试")
                        }
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragOffsetY)
            .gesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        guard !showActionMenu,
                              scale <= 1.01,
                              abs(value.translation.height) > abs(value.translation.width) else {
                            return
                        }
                        dragOffsetY = value.translation.height
                    }
                    .onEnded { value in
                        guard !showActionMenu else { return }
                        if abs(value.translation.height) > 110 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                dragOffsetY = 0
                            }
                        }
                    }
            )

            // Minimal top indicator (Android-matching: no close/save buttons at top)
            VStack {
                if images.count > 1 {
                    Text("\(currentIndex + 1) / \(images.count)")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                        .padding(.top, 14)
                        .opacity(max(0.0, 1.0 - abs(dragOffsetY) / 140.0))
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
                    .padding(.bottom, 34)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .allowsHitTesting(false)

            // Android-style long-press action menu (Save / Save All / Share)
            if showActionMenu {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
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
        .onAppear {
            InlineVideoPlaybackManager.shared.stopAll()
        }
        .task(id: currentIndex) {
            let cookie = accountStore.activeAccount?.cookieHeader
            await WeiboLivePhotoCache.shared.prefetch(images: images, around: currentIndex, cookie: cookie)
        }
        .onChange(of: currentIndex) { _, _ in
            scale = 1.0
            lastScale = 1.0
            if showActionMenu {
                showActionMenu = false
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
                .ignoresSafeArea()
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
    @Binding var scale: CGFloat
    @Binding var lastScale: CGFloat
    let onSingleTap: () -> Void
    let onLongPressBegan: () -> Void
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
        scale: Binding<CGFloat>,
        lastScale: Binding<CGFloat>,
        onSingleTap: @escaping () -> Void,
        onLongPressBegan: @escaping () -> Void,
        onLivePhotoFailed: @escaping () -> Void
    ) {
        self.image = image
        self.isActive = isActive
        self._scale = scale
        self._lastScale = lastScale
        self.onSingleTap = onSingleTap
        self.onLongPressBegan = onLongPressBegan
        self.onLivePhotoFailed = onLivePhotoFailed

        let cachedFull = WeiboImageLoader.shared.cachedImage(for: image.largeUrl)
        let cachedPreview: UIImage? = cachedFull
            ?? WeiboImageLoader.shared.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: true))
            ?? WeiboImageLoader.shared.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: false))
            ?? WeiboImageLoader.shared.cachedImage(for: image.displayUrl(for: .saver, isSingleImage: false))
            ?? WeiboImageLoader.shared.cachedImage(for: image.thumbnailUrl)

        _fullImage = State(initialValue: cachedFull)
        _previewImage = State(initialValue: cachedPreview)
        let autoPlay = isActive && image.isLivePhoto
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
                                    isPlaying: isActive && isLivePlaying,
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
                        onSingleTap: {
                            if scale <= 1.05 { onSingleTap() }
                        },
                        onDoubleTap: {
                            toggleDoubleTapZoom()
                        },
                        onLongPressBegan: {
                            onLongPressBegan()
                        }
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
                            isPlaying: isActive && isLivePlaying,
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
                        .padding(.bottom, 22)

                        Spacer()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: isActive) { _, active in
            if active && image.isLivePhoto {
                triggerLivePlayback()
            } else {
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
                previewImage = WeiboImageLoader.shared.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: true))
                    ?? WeiboImageLoader.shared.cachedImage(for: image.displayUrl(for: .standard, isSingleImage: false))
                    ?? WeiboImageLoader.shared.cachedImage(for: image.thumbnailUrl)
            }
            if let cachedLarge = WeiboImageLoader.shared.cachedImage(for: image.largeUrl) {
                fullImage = cachedLarge
                return
            }
            if let loaded = await WeiboImageLoader.shared.loadImage(from: image.largeUrl) {
                fullImage = loaded
            } else if previewImage == nil {
                if let thumb = await WeiboImageLoader.shared.loadImage(from: image.thumbnailUrl) {
                    fullImage = thumb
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
