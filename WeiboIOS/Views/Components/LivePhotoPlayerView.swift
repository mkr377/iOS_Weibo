import SwiftUI
import AVFoundation
import CoreMedia
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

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
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct LivePhotoLayerView: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let onReadyForDisplay: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay)
    }

    func makeUIView(context: Context) -> LivePhotoLayerUIView {
        let view = LivePhotoLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        context.coordinator.observe(layer: view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: LivePhotoLayerUIView, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
            context.coordinator.observe(layer: uiView.playerLayer)
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
    }

    final class Coordinator {
        var onReadyForDisplay: () -> Void
        private var readyObservation: NSKeyValueObservation?
        private var notified = false

        init(onReadyForDisplay: @escaping () -> Void) {
            self.onReadyForDisplay = onReadyForDisplay
        }

        func observe(layer: AVPlayerLayer) {
            readyObservation?.invalidate()
            notified = false
            if layer.isReadyForDisplay {
                notified = true
                let cb = onReadyForDisplay
                DispatchQueue.main.async { cb() }
                return
            }
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
                guard observed.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self, !self.notified else { return }
                    self.notified = true
                    self.onReadyForDisplay()
                }
            }
        }

        deinit {
            readyObservation?.invalidate()
        }
    }
}

// MARK: - Reusable Live Photo Overlay Player

struct LivePhotoOverlayPlayer: View {
    let image: FeedImage
    let isPlaying: Bool
    let playToken: Int
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var muted: Bool = false
    var onEnded: () -> Void
    var onFailed: (() -> Void)? = nil

    @Environment(WeiboAccountStore.self) private var accountStore

    @State private var player: AVPlayer?
    @State private var isFrameVisible = false
    @State private var candidateUrls: [String] = []
    @State private var candidateIndex: Int = 0
    @State private var statusObservation: NSKeyValueObservation?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        Group {
            if let player, isPlaying {
                LivePhotoLayerView(
                    player: player,
                    videoGravity: videoGravity,
                    onReadyForDisplay: {
                        withAnimation(.easeIn(duration: 0.14)) {
                            isFrameVisible = true
                        }
                    }
                )
                .opacity(isFrameVisible ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if isPlaying {
                startPlayback()
            }
        }
        .onChange(of: isPlaying) { _, active in
            if active {
                startPlayback()
            } else {
                stopAndCleanup()
            }
        }
        .onChange(of: playToken) { _, _ in
            if isPlaying {
                startPlayback()
            }
        }
        .onDisappear {
            stopAndCleanup()
        }
    }

    private func startPlayback() {
        let urls = image.livePhotoPlaybackCandidateUrls
        guard !urls.isEmpty else {
            onEnded()
            return
        }
        if !muted {
            InlineVideoPlaybackManager.configureAudioSession()
        }
        candidateUrls = urls
        candidateIndex = 0
        loadCurrentCandidate()
    }

    private func loadCurrentCandidate() {
        stopAndCleanup()
        guard candidateIndex < candidateUrls.count else {
            onFailed?()
            onEnded()
            return
        }
        let cookie = accountStore.activeAccount?.cookieHeader
        guard let item = InlineVideoPlaybackManager.makePlayerItem(
            urlString: candidateUrls[candidateIndex],
            cookie: cookie
        ) else {
            candidateIndex += 1
            loadCurrentCandidate()
            return
        }
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = muted
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        newPlayer.actionAtItemEnd = .pause
        player = newPlayer
        isFrameVisible = false

        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            Task { @MainActor in
                switch observedItem.status {
                case .readyToPlay:
                    guard isPlaying else { return }
                    newPlayer.playImmediately(atRate: 1.0)
                case .failed:
                    guard isPlaying else { return }
                    candidateIndex += 1
                    loadCurrentCandidate()
                default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in
                withAnimation(.easeOut(duration: 0.16)) {
                    isFrameVisible = false
                }
                stopAndCleanup()
                onEnded()
            }
        }

        newPlayer.play()
    }

    private func stopAndCleanup() {
        statusObservation?.invalidate()
        statusObservation = nil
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
    private static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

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
        guard let videoData = await downloadLivePhotoVideoData(candidates: image.livePhotoPlaybackCandidateUrls, cookie: cookie) else {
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
        let rawVideoURL = tempDir.appendingPathComponent("raw.mov")
        let taggedVideoURL = tempDir.appendingPathComponent("live.mov")

        guard writeTaggedStillImage(data: imageData, to: photoURL, assetIdentifier: assetIdentifier) else {
            return false
        }
        do {
            try videoData.write(to: rawVideoURL, options: .atomic)
        } catch {
            return false
        }

        guard await writeTaggedLiveVideo(from: rawVideoURL, to: taggedVideoURL, assetIdentifier: assetIdentifier) else {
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

    private static func downloadLivePhotoVideoData(candidates: [String], cookie: String?) async -> Data? {
        for rawUrl in candidates {
            guard let url = URL(string: rawUrl) else { continue }
            var request = URLRequest(url: url)
            request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
            request.setValue(WeiboClient.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            if let cookie, !cookie.isEmpty {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            if let (data, response) = try? await downloadSession.data(for: request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               data.count > 1024 {
                return data
            }
        }
        return nil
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
