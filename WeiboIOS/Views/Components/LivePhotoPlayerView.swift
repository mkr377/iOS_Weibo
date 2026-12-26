import SwiftUI
import AVFoundation
import CoreMedia
import CryptoKit
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

// MARK: - Live Photo Local Disk Cache & Concurrent Prefetcher

actor WeiboLivePhotoCache {
    static let shared = WeiboLivePhotoCache()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private let cacheDirectory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("WeiboLivePhotoCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var inFlightTasks: [String: Task<URL?, Never>] = [:]
    private let maxDiskBytes: Int64 = 150 * 1024 * 1024

    private func stableKey(for candidates: [String]) -> String {
        let raw = candidates.first ?? ""
        guard var comps = URLComponents(string: raw) else { return raw }
        if let items = comps.queryItems, !items.isEmpty {
            let transient: Set<String> = ["expires", "ssig", "kid"]
            let filtered = items.filter { !transient.contains($0.name.lowercased()) }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        return comps.string ?? raw
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent("\(hex).mov")
    }

    func cachedFileURL(for image: FeedImage) -> URL? {
        let candidates = image.livePhotoPlaybackCandidateUrls
        guard !candidates.isEmpty else { return nil }
        let path = fileURL(for: stableKey(for: candidates))
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 1024 else {
            return nil
        }
        return path
    }

    func localVideoURL(for image: FeedImage, cookie: String?) async -> URL? {
        let candidates = image.livePhotoPlaybackCandidateUrls
        guard !candidates.isEmpty else { return nil }
        let key = stableKey(for: candidates)
        let targetURL = fileURL(for: key)

        if let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 1024 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: targetURL.path)
            return targetURL
        }

        if let existing = inFlightTasks[key] {
            return await existing.value
        }

        let downloadSession = self.session
        let task = Task<URL?, Never> {
            for rawUrl in candidates {
                guard !Task.isCancelled else { return nil }
                guard let url = URL(string: rawUrl) else { continue }
                var request = URLRequest(url: url)
                request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
                request.setValue(WeiboClient.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("*/*", forHTTPHeaderField: "Accept")
                if let cookie, !cookie.isEmpty {
                    request.setValue(cookie, forHTTPHeaderField: "Cookie")
                }
                do {
                    let (data, response) = try await downloadSession.data(for: request)
                    guard let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          data.count > 1024 else {
                        continue
                    }
                    try data.write(to: targetURL, options: .atomic)
                    return targetURL
                } catch {
                    continue
                }
            }
            return nil
        }

        inFlightTasks[key] = task
        let result = await task.value
        inFlightTasks[key] = nil
        if result != nil {
            pruneIfNeeded()
        }
        return result
    }

    func prefetch(images: [FeedImage], around index: Int, cookie: String?) {
        guard !images.isEmpty else { return }
        let offsets = [0, 1, -1]
        for offset in offsets {
            let idx = index + offset
            guard images.indices.contains(idx) else { continue }
            let target = images[idx]
            guard target.isLivePhoto else { continue }
            if cachedFileURL(for: target) != nil { continue }
            Task {
                _ = await self.localVideoURL(for: target, cookie: cookie)
            }
        }
    }

    func diskCacheSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearAll() {
        for (_, task) in inFlightTasks {
            task.cancel()
        }
        inFlightTasks.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    private func pruneIfNeeded() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let date = vals?.contentModificationDate ?? .distantPast
            entries.append((url, size, date))
            total += size
        }
        guard total > maxDiskBytes else { return }
        entries.sort { $0.date < $1.date }
        let targetLimit = maxDiskBytes * 2 / 3
        for entry in entries where total > targetLimit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

// MARK: - Transparent AVPlayerLayer Surface for Live Photos

private final class LivePhotoLayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct LivePhotoLayerView: UIViewRepresentable {
    let player: AVPlayer?
    let videoGravity: AVLayerVideoGravity
    let onReadyForDisplay: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay)
    }

    func makeUIView(context: Context) -> LivePhotoLayerUIView {
        let view = LivePhotoLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        context.coordinator.observe(layer: view.playerLayer, player: player)
        return view
    }

    func updateUIView(_ uiView: LivePhotoLayerUIView, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
            context.coordinator.observe(layer: uiView.playerLayer, player: player)
        } else if player != nil && uiView.playerLayer.isReadyForDisplay {
            context.coordinator.notifyReadyIfNeeded()
        }
    }

    final class Coordinator {
        var onReadyForDisplay: () -> Void
        private var readyObservation: NSKeyValueObservation?
        private var notified = false

        init(onReadyForDisplay: @escaping () -> Void) {
            self.onReadyForDisplay = onReadyForDisplay
        }

        func observe(layer: AVPlayerLayer, player: AVPlayer?) {
            readyObservation?.invalidate()
            readyObservation = nil
            notified = false
            guard player != nil else { return }
            if layer.isReadyForDisplay {
                notifyReadyIfNeeded()
                return
            }
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] observed, _ in
                guard observed.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    self?.notifyReadyIfNeeded()
                }
            }
        }

        func notifyReadyIfNeeded() {
            guard !notified else { return }
            notified = true
            let callback = onReadyForDisplay
            DispatchQueue.main.async {
                callback()
            }
        }

        deinit {
            readyObservation?.invalidate()
        }
    }
}

// MARK: - Reusable Live Photo Overlay Player (Disk-Cached Instant Playback)

struct LivePhotoOverlayPlayer: View {
    let image: FeedImage
    let isPlaying: Bool
    let playToken: Int
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var muted: Bool = false
    var onLoadingChanged: ((Bool) -> Void)? = nil
    var onEnded: () -> Void
    var onFailed: (() -> Void)? = nil

    @Environment(WeiboAccountStore.self) private var accountStore

    @State private var player: AVPlayer?
    @State private var isFrameVisible = false
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?

    private var taskKey: String {
        isPlaying ? "play|\(image.id)|\(playToken)" : "idle|\(image.id)"
    }

    var body: some View {
        // Keep AVPlayerLayer continuously mounted so assigning a player never races with layer attachment.
        LivePhotoLayerView(
            player: isPlaying ? player : nil,
            videoGravity: videoGravity,
            onReadyForDisplay: {
                revealFrameIfPlaying()
            }
        )
        .opacity(isPlaying && isFrameVisible ? 1 : 0)
        .allowsHitTesting(false)
        .task(id: taskKey) {
            await runPlaybackLifecycle()
        }
        .onDisappear {
            stopAndCleanup()
        }
    }

    @MainActor
    private func runPlaybackLifecycle() async {
        stopAndCleanup()
        guard isPlaying else {
            onLoadingChanged?(false)
            return
        }
        let candidates = image.livePhotoPlaybackCandidateUrls
        guard !candidates.isEmpty else {
            onLoadingChanged?(false)
            onEnded()
            return
        }

        if !muted {
            InlineVideoPlaybackManager.configureAudioSession()
        }

        let cookie = accountStore.activeAccount?.cookieHeader
        let alreadyCached = await WeiboLivePhotoCache.shared.cachedFileURL(for: image)
        let localFileURL: URL?
        if let cached = alreadyCached {
            localFileURL = cached
        } else {
            onLoadingChanged?(true)
            localFileURL = await WeiboLivePhotoCache.shared.localVideoURL(for: image, cookie: cookie)
            onLoadingChanged?(false)
        }

        guard !Task.isCancelled, isPlaying else {
            onLoadingChanged?(false)
            return
        }

        let item: AVPlayerItem
        if let localFileURL {
            let asset = AVURLAsset(url: localFileURL)
            item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 0.5
        } else if let remote = candidates.first,
                  let fallbackItem = InlineVideoPlaybackManager.makePlayerItem(urlString: remote, cookie: cookie) {
            fallbackItem.preferredForwardBufferDuration = 0.5
            item = fallbackItem
        } else {
            onFailed?()
            onEnded()
            return
        }

        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = muted
        newPlayer.automaticallyWaitsToMinimizeStalling = false
        newPlayer.actionAtItemEnd = .pause

        isFrameVisible = false
        player = newPlayer

        statusObservation = item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
            Task { @MainActor in
                guard self.player === newPlayer, self.isPlaying else { return }
                switch observedItem.status {
                case .readyToPlay:
                    newPlayer.playImmediately(atRate: 1.0)
                case .failed:
                    self.stopAndCleanup()
                    self.onFailed?()
                    self.onEnded()
                default:
                    break
                }
            }
        }

        // Dual safety net: reveal as soon as playback advances past first frame even if layer KVO fired early.
        timeObserverToken = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.04, preferredTimescale: 600),
            queue: .main
        ) { time in
            guard time.seconds > 0.015 else { return }
            Task { @MainActor in
                guard self.player === newPlayer, self.isPlaying else { return }
                self.revealFrameIfPlaying()
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in
                guard self.player === newPlayer else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    self.isFrameVisible = false
                }
                self.stopAndCleanup()
                self.onEnded()
            }
        }

        // Yield one runloop tick so LivePhotoLayerView binds newPlayer before starting playback.
        await Task.yield()
        guard !Task.isCancelled, self.player === newPlayer, self.isPlaying else { return }
        newPlayer.playImmediately(atRate: 1.0)
    }

    @MainActor
    private func revealFrameIfPlaying() {
        guard isPlaying, player != nil, !isFrameVisible else { return }
        withAnimation(.easeIn(duration: 0.12)) {
            isFrameVisible = true
        }
    }

    @MainActor
    private func stopAndCleanup() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let token = timeObserverToken, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserverToken = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isFrameVisible = false
    }
}

// MARK: - Native UIKit Gesture Overlay (Immediate 300ms Long-Press + Direction-Locked Vertical Dismiss)

struct GalleryTouchOverlay: UIViewRepresentable {
    var longPressDuration: TimeInterval = 0.30
    var canVerticalDismiss: () -> Bool = { false }
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLongPressBegan: () -> Void
    var onVerticalDragChanged: ((CGSize) -> Void)? = nil
    var onVerticalDragEnded: ((CGSize, CGPoint) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            canVerticalDismiss: canVerticalDismiss,
            onSingleTap: onSingleTap,
            onDoubleTap: onDoubleTap,
            onLongPressBegan: onLongPressBegan,
            onVerticalDragChanged: onVerticalDragChanged,
            onVerticalDragEnded: onVerticalDragEnded
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let verticalPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleVerticalPan(_:))
        )
        verticalPan.maximumNumberOfTouches = 1
        verticalPan.cancelsTouchesInView = false
        verticalPan.delegate = context.coordinator

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = longPressDuration
        longPress.allowableMovement = 14
        longPress.cancelsTouchesInView = false
        longPress.delegate = context.coordinator

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = context.coordinator

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap(_:))
        )
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.require(toFail: doubleTap)
        singleTap.require(toFail: longPress)
        singleTap.delegate = context.coordinator

        view.addGestureRecognizer(verticalPan)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        context.coordinator.verticalPanRecognizer = verticalPan
        context.coordinator.longPressRecognizer = longPress
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.canVerticalDismiss = canVerticalDismiss
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onLongPressBegan = onLongPressBegan
        context.coordinator.onVerticalDragChanged = onVerticalDragChanged
        context.coordinator.onVerticalDragEnded = onVerticalDragEnded
        context.coordinator.longPressRecognizer?.minimumPressDuration = longPressDuration
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canVerticalDismiss: () -> Bool
        var onSingleTap: () -> Void
        var onDoubleTap: () -> Void
        var onLongPressBegan: () -> Void
        var onVerticalDragChanged: ((CGSize) -> Void)?
        var onVerticalDragEnded: ((CGSize, CGPoint) -> Void)?
        weak var verticalPanRecognizer: UIPanGestureRecognizer?
        weak var longPressRecognizer: UILongPressGestureRecognizer?

        init(
            canVerticalDismiss: @escaping () -> Bool,
            onSingleTap: @escaping () -> Void,
            onDoubleTap: @escaping () -> Void,
            onLongPressBegan: @escaping () -> Void,
            onVerticalDragChanged: ((CGSize) -> Void)?,
            onVerticalDragEnded: ((CGSize, CGPoint) -> Void)?
        ) {
            self.canVerticalDismiss = canVerticalDismiss
            self.onSingleTap = onSingleTap
            self.onDoubleTap = onDoubleTap
            self.onLongPressBegan = onLongPressBegan
            self.onVerticalDragChanged = onVerticalDragChanged
            self.onVerticalDragEnded = onVerticalDragEnded
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onDoubleTap()
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            // Fire immediately when press duration threshold is reached (while finger is still down),
            // matching Android's 300ms long-press behavior.
            guard gesture.state == .began else { return }
            onLongPressBegan()
        }

        @objc func handleVerticalPan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            let velocity = gesture.velocity(in: gesture.view)
            let size = CGSize(width: translation.x, height: translation.y)
            switch gesture.state {
            case .began, .changed:
                onVerticalDragChanged?(size)
            case .ended, .cancelled, .failed:
                onVerticalDragEnded?(size, velocity)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === verticalPanRecognizer {
                guard canVerticalDismiss(),
                      onVerticalDragChanged != nil,
                      let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                    return false
                }
                let velocity = pan.velocity(in: pan.view)
                let translation = pan.translation(in: pan.view)
                let dy = abs(velocity.y) > 5 ? abs(velocity.y) : abs(translation.y)
                let dx = abs(velocity.x) > 5 ? abs(velocity.x) : abs(translation.x)
                // Only claim unmistakably vertical drags so TabView horizontal paging stays instant.
                return dy > dx * 1.15 && (abs(velocity.y) > 10 || abs(translation.y) > 4)
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Once vertical dismiss claims the touch, lock out TabView horizontal scrolling so the image doesn't wobble sideways.
            if gestureRecognizer === verticalPanRecognizer || otherGestureRecognizer === verticalPanRecognizer {
                return false
            }
            // Allow TabView horizontal paging, double-tap, long-press, and pinch-to-zoom to cooperate smoothly.
            return true
        }
    }
}

// MARK: - Media Saving & Sharing Helper (Static / GIF / Native Live Photo)

enum WeiboMediaSaveOutcome {
    case savedPhoto
    case savedLivePhoto
    case savedGif
}

enum WeiboMediaSaveError: LocalizedError {
    case permissionDenied
    case downloadFailed
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "请在系统设置中允许访问相册"
        case .downloadFailed: return "图片下载失败，请稍后重试"
        case .unsupportedFormat: return "图片格式不支持"
        }
    }
}

enum WeiboMediaSaver {
    static func ensurePhotoAddPermission() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    static func saveImage(_ image: FeedImage, cookie: String?) async throws -> WeiboMediaSaveOutcome {
        guard await ensurePhotoAddPermission() else {
            throw WeiboMediaSaveError.permissionDenied
        }
        let imageData = try await downloadBestImageData(for: image)
        if image.isLivePhoto {
            if await saveAsNativeLivePhoto(imageData: imageData, image: image, cookie: cookie) {
                return .savedLivePhoto
            }
        }
        return try await saveStaticOrGifData(imageData, isGifHint: image.isGif)
    }

    static func prepareShareItem(for image: FeedImage) async throws -> URL {
        let data = try await downloadBestImageData(for: image)
        let isGif = image.isGif || looksLikeGif(data)
        let finalData: Data
        let ext: String
        if isGif {
            finalData = data
            ext = "gif"
        } else if looksLikeWebP(data), let uiImage = UIImage(data: data), let jpeg = uiImage.jpegData(compressionQuality: 0.95) {
            finalData = jpeg
            ext = "jpg"
        } else if looksLikePng(data) {
            finalData = data
            ext = "png"
        } else {
            finalData = data
            ext = "jpg"
        }
        let safeId = image.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        let fileName = "weibo_\(safeId.isEmpty ? UUID().uuidString : safeId).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try finalData.write(to: url, options: .atomic)
        return url
    }

    private static func downloadBestImageData(for image: FeedImage) async throws -> Data {
        var candidates: [String] = []
        if !image.largeUrl.isEmpty { candidates.append(image.largeUrl) }
        if !image.thumbnailUrl.isEmpty && image.thumbnailUrl != image.largeUrl {
            candidates.append(image.thumbnailUrl)
        }
        for url in candidates {
            if let data = try? await WeiboImageLoader.shared.fetchRawData(from: url), !data.isEmpty {
                return data
            }
        }
        throw WeiboMediaSaveError.downloadFailed
    }

    private static func saveStaticOrGifData(_ data: Data, isGifHint: Bool) async throws -> WeiboMediaSaveOutcome {
        let isGif = isGifHint || looksLikeGif(data)
        if isGif {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = UTType.gif.identifier
                request.addResource(with: .photo, data: data, options: options)
            }
            return .savedGif
        }

        let payload: Data
        if looksLikeWebP(data) {
            guard let uiImage = UIImage(data: data),
                  let jpeg = uiImage.jpegData(compressionQuality: 0.96) else {
                throw WeiboMediaSaveError.unsupportedFormat
            }
            payload = jpeg
        } else {
            guard UIImage(data: data) != nil else {
                throw WeiboMediaSaveError.unsupportedFormat
            }
            payload = data
        }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: payload, options: nil)
        }
        return .savedPhoto
    }

    private static func saveAsNativeLivePhoto(imageData: Data, image: FeedImage, cookie: String?) async -> Bool {
        guard let cachedVideoURL = await WeiboLivePhotoCache.shared.localVideoURL(for: image, cookie: cookie) else {
            return false
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("weibo_live_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let assetIdentifier = UUID().uuidString
        let photoURL = tempDir.appendingPathComponent("still.jpg")
        let taggedVideoURL = tempDir.appendingPathComponent("live.mov")

        guard writeTaggedStillImage(data: imageData, to: photoURL, assetIdentifier: assetIdentifier) else {
            return false
        }

        guard await writeTaggedLiveVideo(from: cachedVideoURL, to: taggedVideoURL, assetIdentifier: assetIdentifier) else {
            return false
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let photoOptions = PHAssetResourceCreationOptions()
                photoOptions.shouldMoveFile = false
                request.addResource(with: .photo, fileURL: photoURL, options: photoOptions)

                let videoOptions = PHAssetResourceCreationOptions()
                videoOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: taggedVideoURL, options: videoOptions)
            }
            return true
        } catch {
            return false
        }
    }

    private static func writeTaggedStillImage(data: Data, to destinationURL: URL, assetIdentifier: String) -> Bool {
        let jpegSourceData: Data
        if looksLikeWebP(data) {
            guard let uiImage = UIImage(data: data),
                  let converted = uiImage.jpegData(compressionQuality: 0.96) else {
                return false
            }
            jpegSourceData = converted
        } else {
            jpegSourceData = data
        }

        guard let source = CGImageSourceCreateWithData(jpegSourceData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              ) else {
            return false
        }

        var metadata = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let makerAppleKey = kCGImagePropertyMakerAppleDictionary as String
        var makerApple = (metadata[makerAppleKey] as? [String: Any]) ?? [:]
        makerApple["17"] = assetIdentifier
        metadata[makerAppleKey] = makerApple

        CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private static func writeTaggedLiveVideo(from sourceURL: URL, to destinationURL: URL, assetIdentifier: String) async -> Bool {
        let asset = AVURLAsset(url: sourceURL)
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            return false
        }

        let identifierItem = AVMutableMetadataItem()
        identifierItem.key = "com.apple.quicktime.content.identifier" as NSString
        identifierItem.keySpace = .quickTimeMetadata
        identifierItem.value = assetIdentifier as NSString
        identifierItem.dataType = kCMMetadataBaseDataType_UTF8 as String

        let existing = (try? await asset.load(.metadata)) ?? []
        let filtered = existing.filter { item in
            if let keyStr = item.key as? String, keyStr == "com.apple.quicktime.content.identifier" {
                return false
            }
            return true
        }
        exportSession.metadata = filtered + [identifierItem]
        exportSession.outputURL = destinationURL
        exportSession.outputFileType = .mov

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously {
                continuation.resume()
            }
        }
        return exportSession.status == .completed
    }

    private static func looksLikeGif(_ data: Data) -> Bool {
        guard data.count >= 6 else { return false }
        let header = String(decoding: data.prefix(6), as: UTF8.self)
        return header == "GIF87a" || header == "GIF89a"
    }

    private static func looksLikeWebP(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let riff = String(decoding: data.prefix(4), as: UTF8.self)
        let webp = String(decoding: data.subdata(in: 8..<12), as: UTF8.self)
        return riff == "RIFF" && webp == "WEBP"
    }

    private static func looksLikePng(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return Array(data.prefix(8)) == sig
    }
}

// MARK: - Native UIKit Share Sheet Wrapper

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
