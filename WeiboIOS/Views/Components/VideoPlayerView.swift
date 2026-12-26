import SwiftUI
import AVKit
import AVFoundation
import CoreVideo
import QuartzCore
import Observation

// MARK: - Shared Inline Playback Manager

@Observable
@MainActor
final class InlineVideoPlaybackManager {
    static let shared = InlineVideoPlaybackManager()

    var activePlaybackId: String?
    var measuredDimensions: [String: CGSize] = [:]
    var measuredContentAspectRatios: [String: CGFloat] = [:]

    func activate(_ id: String) {
        activePlaybackId = id
    }

    func deactivate(_ id: String) {
        if activePlaybackId == id {
            activePlaybackId = nil
        }
    }

    func stopAll() {
        activePlaybackId = nil
    }

    private func dimensionKey(for media: FeedMedia) -> String {
        let primary = media.streamUrl.isEmpty ? media.id : media.streamUrl
        return primary.components(separatedBy: "?").first ?? primary
    }

    func cachedDimensions(for media: FeedMedia) -> CGSize? {
        measuredDimensions[dimensionKey(for: media)]
    }

    func recordDimensions(_ size: CGSize, for media: FeedMedia) {
        guard size.width > 1, size.height > 1 else { return }
        measuredDimensions[dimensionKey(for: media)] = size
    }

    func cachedContentAspectRatio(for media: FeedMedia) -> CGFloat? {
        measuredContentAspectRatios[dimensionKey(for: media)]
    }

    func recordContentAspectRatio(_ ratio: CGFloat, for media: FeedMedia) {
        guard ratio.isFinite, ratio > 0.2, ratio < 3.0 else { return }
        measuredContentAspectRatios[dimensionKey(for: media)] = ratio
    }

    static func makePlayerItem(urlString: String, cookie: String?) -> AVPlayerItem? {
        guard let url = URL(string: urlString) else { return nil }
        var headers: [String: String] = [
            "Referer": "https://weibo.com/",
            "User-Agent": WeiboClient.desktopUserAgent,
            "Accept": "*/*",
        ]
        if let cookie, !cookie.isEmpty {
            headers["Cookie"] = cookie
        }
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": headers
        ])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 5.0
        return item
    }

    static func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    static func expandedCandidateUrls(from media: FeedMedia) -> [String] {
        var urls: [String] = []
        func append(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !urls.contains(trimmed) else { return }
            urls.append(trimmed)
        }
        for candidate in media.playbackCandidateUrls {
            append(candidate)
            if candidate.hasPrefix("https://") {
                append("http://" + candidate.dropFirst(8))
            } else if candidate.hasPrefix("http://") {
                append("https://" + candidate.dropFirst(7))
            }
        }
        return urls
    }
}

// MARK: - Lightweight Pillarbox Black-Bar Detector

private enum VideoBlackBarResult {
    case inconclusive
    case noBars
    case croppedAspect(CGFloat)
}

private enum VideoBlackBarDetector {
    /// Inspects a decoded BGRA video frame for symmetric encoded black pillarboxes on the left and right edges
    /// (common when portrait content is re-encoded inside a landscape container on Weibo).
    static func detectHorizontalPillarbox(in pixelBuffer: CVPixelBuffer) -> VideoBlackBarResult {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width >= 64, height >= 64 else { return .noBars }

        let rawAspect = CGFloat(width) / CGFloat(height)
        guard rawAspect > 1.05 else { return .noBars }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return .inconclusive
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let rowCount = 12
        let colStep = max(1, width / 240)
        let contentThreshold: UInt8 = 24

        var leftEdges: [Int] = []
        var rightEdges: [Int] = []
        leftEdges.reserveCapacity(rowCount)
        rightEdges.reserveCapacity(rowCount)

        for i in 0..<rowCount {
            let yFraction = 0.15 + (0.70 * Double(i) / Double(max(rowCount - 1, 1)))
            let y = min(max(Int(Double(height) * yFraction), 0), height - 1)
            let rowStart = y * bytesPerRow

            var leftFound = width
            var x = 0
            while x < width {
                let offset = rowStart + x * 4
                let b = buffer[offset]
                let g = buffer[offset + 1]
                let r = buffer[offset + 2]
                if max(r, max(g, b)) > contentThreshold {
                    leftFound = x
                    break
                }
                x += colStep
            }

            var rightFound = -1
            x = width - 1
            while x >= 0 {
                let offset = rowStart + x * 4
                let b = buffer[offset]
                let g = buffer[offset + 1]
                let r = buffer[offset + 2]
                if max(r, max(g, b)) > contentThreshold {
                    rightFound = x
                    break
                }
                x -= colStep
            }

            if leftFound < rightFound {
                leftEdges.append(leftFound)
                rightEdges.append(rightFound)
            }
        }

        // Frame is mostly pitch-black (e.g. fade-in intro); wait for a brighter frame.
        guard leftEdges.count >= 6 else { return .inconclusive }

        leftEdges.sort()
        rightEdges.sort()
        let conservativeLeft = leftEdges[min(1, leftEdges.count - 1)]
        let conservativeRight = rightEdges[max(0, rightEdges.count - 2)]
        guard conservativeRight > conservativeLeft else { return .inconclusive }

        let leftFrac = CGFloat(conservativeLeft) / CGFloat(width)
        let rightFrac = CGFloat(width - 1 - conservativeRight) / CGFloat(width)
        let contentFrac = 1.0 - leftFrac - rightFrac

        guard leftFrac >= 0.075,
              rightFrac >= 0.075,
              abs(leftFrac - rightFrac) <= 0.07,
              contentFrac >= 0.24,
              contentFrac <= 0.84 else {
            return .noBars
        }

        // Verify that the detected border strips are genuinely dark while the center carries real visual content.
        var centerLumaSum = 0
        var centerSamples = 0
        var borderLumaSum = 0
        var borderSamples = 0
        let leftProbeX = max(0, conservativeLeft / 2)
        let rightProbeX = min(width - 1, conservativeRight + (width - 1 - conservativeRight) / 2)
        let centerSpan = max(1, conservativeRight - conservativeLeft)

        for i in 0..<8 {
            let yFraction = 0.20 + (0.60 * Double(i) / 7.0)
            let y = min(max(Int(Double(height) * yFraction), 0), height - 1)
            let rowStart = y * bytesPerRow

            for probeX in [leftProbeX, rightProbeX] {
                let off = rowStart + probeX * 4
                borderLumaSum += Int(max(buffer[off], max(buffer[off + 1], buffer[off + 2])))
                borderSamples += 1
            }
            for k in 1...4 {
                let cx = conservativeLeft + (centerSpan * k) / 5
                let off = rowStart + cx * 4
                centerLumaSum += Int(max(buffer[off], max(buffer[off + 1], buffer[off + 2])))
                centerSamples += 1
            }
        }

        guard centerSamples > 0, borderSamples > 0 else { return .inconclusive }
        let avgCenterLuma = centerLumaSum / centerSamples
        let avgBorderLuma = borderLumaSum / borderSamples
        if avgCenterLuma < 26 {
            return .inconclusive
        }
        guard avgBorderLuma <= 18 else { return .noBars }

        let effectiveAspect = rawAspect * contentFrac
        guard effectiveAspect > 0.30, effectiveAspect < 1.15 else { return .noBars }
        return .croppedAspect(effectiveAspect)
    }
}

// MARK: - Lightweight AVPlayerLayer Surface

private final class PlayerLayerUIView: UIView {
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

    override func layoutSubviews() {
        super.layoutSubviews()
        // Disable CoreAnimation's implicit 0.25s layer animation so the video surface stays
        // frame-locked to SwiftUI's 380ms Animatable aspect/crop transition at 60/120Hz.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

// MARK: - Android-Matching Continuous Animatable Video Frame Layout (380ms FastOutSlowIn)

private struct VideoAspectFrameLayout: Layout {
    let widthFraction: CGFloat
    let aspectRatio: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let containerWidth = max(proposal.width ?? 340, 120)
        let clampedFraction = min(max(widthFraction, 0.35), 1.0)
        let clampedRatio = min(max(aspectRatio, 0.42), 2.35)
        let width = containerWidth * clampedFraction
        let height = width / clampedRatio
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let subProposal = ProposedViewSize(width: bounds.width, height: bounds.height)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: subProposal)
        }
    }
}

private struct AnimatableVideoAspectContainer<Content: View>: View, Animatable {
    var widthFraction: CGFloat
    var aspectRatio: CGFloat
    let content: Content

    init(
        widthFraction: CGFloat,
        aspectRatio: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.widthFraction = widthFraction
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(widthFraction, aspectRatio) }
        set {
            widthFraction = newValue.first
            aspectRatio = newValue.second
        }
    }

    var body: some View {
        VideoAspectFrameLayout(widthFraction: widthFraction, aspectRatio: aspectRatio) {
            content
        }
    }
}

private struct InlinePlayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var onReadyForDisplay: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay)
    }

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        context.coordinator.observe(layer: view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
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
        var onReadyForDisplay: (() -> Void)?
        private var readyObservation: NSKeyValueObservation?
        private var notified = false

        init(onReadyForDisplay: (() -> Void)?) {
            self.onReadyForDisplay = onReadyForDisplay
        }

        func observe(layer: AVPlayerLayer) {
            readyObservation?.invalidate()
            notified = false
            if layer.isReadyForDisplay {
                notified = true
                let cb = onReadyForDisplay
                DispatchQueue.main.async { cb?() }
                return
            }
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
                guard observed.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self, !self.notified else { return }
                    self.notified = true
                    self.onReadyForDisplay?()
                }
            }
        }

        deinit {
            readyObservation?.invalidate()
        }
    }
}

// MARK: - Fullscreen Video Presentation & Seamless Player Handoff

struct VideoFullscreenReturnState {
    let player: AVPlayer?
    let isPlaying: Bool
    let isMuted: Bool
    let playbackRate: Float
    let currentTime: Double
    let duration: Double
    let measuredVideoSize: CGSize?
    let detectedContentAspect: CGFloat?
}

struct VideoPresentation: Identifiable {
    let id = UUID()
    let media: FeedMedia
    let playbackId: String
    let statusIdForRefresh: String?
    let existingPlayer: AVPlayer?
    let wasPlaying: Bool
    let isMuted: Bool
    let playbackRate: Float
    let initialCurrentTime: Double
    let initialDuration: Double
    let initialMeasuredSize: CGSize?
    let initialDetectedContentAspect: CGFloat?
    let sourceCollector: GalleryBoundsCollector?
    let initialSourceRect: CGRect?
    let sourceCornerRadius: CGFloat
    let onReturnToInline: ((VideoFullscreenReturnState) -> Void)?
}

// MARK: - Inline Feed Video Player Card (Plays Directly Inside Card)

struct InlineVideoPlayerCard: View {
    let media: FeedMedia
    let playbackId: String
    var statusIdForRefresh: String? = nil
    var isQuoted: Bool = false
    var onOpenFullscreen: ((FeedMedia) -> Void)? = nil

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    private var manager: InlineVideoPlaybackManager { InlineVideoPlaybackManager.shared }

    @State private var boundsCollector = GalleryBoundsCollector(cornerRadius: 10)
    @State private var isHandedOffToFullscreen = false
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var isBuffering = false
    @State private var showBufferingIndicator = false
    @State private var isVideoFrameReady = false
    @State private var isMuted = false
    @State private var playbackRate: Float = 1.0
    @State private var showControls = false
    @State private var errorMessage: String?
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var activeMedia: FeedMedia
    @State private var candidateUrls: [String] = []
    @State private var candidateIndex: Int = 0
    @State private var hasRefreshedFromServer = false
    @State private var measuredVideoSize: CGSize?
    @State private var detectedContentAspect: CGFloat?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeControlObservation: NSKeyValueObservation?
    @State private var presentationSizeObservation: NSKeyValueObservation?
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var videoOutput: AVPlayerItemVideoOutput?
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var bufferingDelayTask: Task<Void, Never>?
    @State private var blackBarProbeTask: Task<Void, Never>?

    private let rates: [Float] = [0.75, 1.0, 1.5, 2.0]

    init(
        media: FeedMedia,
        playbackId: String,
        statusIdForRefresh: String? = nil,
        isQuoted: Bool = false,
        onOpenFullscreen: ((FeedMedia) -> Void)? = nil
    ) {
        self.media = media
        self.playbackId = playbackId
        self.statusIdForRefresh = statusIdForRefresh
        self.isQuoted = isQuoted
        self.onOpenFullscreen = onOpenFullscreen
        _activeMedia = State(initialValue: media)
        _duration = State(initialValue: Double(media.durationSeconds ?? 0))
        _measuredVideoSize = State(initialValue: InlineVideoPlaybackManager.shared.cachedDimensions(for: media))
        _detectedContentAspect = State(initialValue: InlineVideoPlaybackManager.shared.cachedContentAspectRatio(for: media))
    }

    private var isActive: Bool {
        manager.activePlaybackId == playbackId
    }

    private static let aspectAnimation = Animation.timingCurve(0.4, 0.0, 0.2, 1.0, duration: 0.38)

    private var rawVideoAspectRatio: CGFloat {
        if let size = measuredVideoSize, size.width > 1, size.height > 1 {
            return size.width / size.height
        }
        return activeMedia.coverAspectRatio
    }

    private var effectiveAspectRatio: CGFloat {
        let raw = detectedContentAspect ?? rawVideoAspectRatio
        return min(max(raw, 0.42), 2.35)
    }

    /// Matches Android's `singleImageFeedLayout` / `feedVideoFeedLayout`:
    /// widthFraction = 1.0 when height <= maxHeight, otherwise maxHeightFraction * aspectRatio.
    private var targetWidthFraction: CGFloat {
        let maxHeightFraction: CGFloat = isQuoted ? 0.88 : 1.0
        let ratio = effectiveAspectRatio
        let heightAtFullWidth = 1.0 / ratio
        if heightAtFullWidth <= maxHeightFraction {
            return 1.0
        }
        return min(max(maxHeightFraction * ratio, 0.38), 1.0)
    }

    private var activeVideoGravity: AVLayerVideoGravity {
        if detectedContentAspect != nil {
            return .resizeAspectFill
        }
        return abs(effectiveAspectRatio - rawVideoAspectRatio) < 0.08 ? .resizeAspectFill : .resizeAspect
    }

    var body: some View {
        AnimatableVideoAspectContainer(
            widthFraction: targetWidthFraction,
            aspectRatio: effectiveAspectRatio
        ) {
            ZStack {
                Color.black

                if isActive, let player {
                    InlinePlayerSurfaceView(
                        player: player,
                        videoGravity: activeVideoGravity,
                        onReadyForDisplay: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isVideoFrameReady = true
                            }
                        }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        toggleControlsVisibility()
                    }

                    // Keep clean static cover above surface until first video frame renders, then cross-fade out
                    // (matching Android's AnimatedVisibility exit = fadeOut(120ms)).
                    if !isVideoFrameReady, let cover = activeMedia.coverUrl {
                        Color.clear
                            .overlay {
                                WeiboRemoteImage(urlString: cover, contentMode: .fill)
                            }
                            .clipped()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    if showBufferingIndicator && errorMessage == nil {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.0)
                            .padding(12)
                            .background(.black.opacity(0.42), in: Circle())
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    if let errorMessage {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(.white.opacity(0.9))
                            Text(errorMessage)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                            HStack(spacing: 12) {
                                Button("重试") {
                                    startPlayback(resetCandidates: true)
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(theme.accentColor, in: Capsule())

                                Button("全屏尝试") {
                                    openFullscreenOverlay(allowReusePlayer: false)
                                }
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.22), in: Capsule())
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.65))
                    } else if showControls {
                        inlineControlsOverlay
                            .transition(.opacity)
                    }
                } else {
                    posterOverlay
                        .transition(.opacity)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .trackGallerySource(
            collector: boundsCollector,
            index: 0,
            isHidden: coordinator.isVideoSourceHidden(groupId: boundsCollector.groupId)
        )
        .animation(Self.aspectAnimation, value: effectiveAspectRatio)
        .animation(Self.aspectAnimation, value: targetWidthFraction)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: media.id) { _, _ in
            activeMedia = media
            measuredVideoSize = manager.cachedDimensions(for: media)
            detectedContentAspect = manager.cachedContentAspectRatio(for: media)
            duration = Double(media.durationSeconds ?? 0)
        }
        .onChange(of: manager.activePlaybackId) { _, newValue in
            if newValue != playbackId && !isHandedOffToFullscreen && player != nil {
                cleanupPlayer()
            }
        }
        .onDisappear {
            if !isHandedOffToFullscreen && (isActive || player != nil) {
                stopPlayback()
            }
        }
    }

    // MARK: - Poster State

    private var posterOverlay: some View {
        ZStack {
            if let cover = activeMedia.coverUrl {
                Color.clear
                    .overlay {
                        WeiboRemoteImage(urlString: cover, contentMode: .fill)
                    }
                    .clipped()
            }

            LinearGradient(
                colors: [.black.opacity(0.28), .clear, .black.opacity(0.32)],
                startPoint: .top,
                endPoint: .bottom
            )

            // Center play button
            ZStack {
                Circle()
                    .fill(.black.opacity(0.52))
                    .frame(width: 50, height: 50)
                    .overlay(
                        Circle()
                            .strokeBorder(.white.opacity(0.32), lineWidth: 1)
                    )
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: 2)
            }

            // Top-right duration / live pill
            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: 4) {
                        if activeMedia.type == .live && activeMedia.liveStatus == 1 {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                        }
                        Text(activeMedia.playHintLabel)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.48), in: Capsule())
                    .padding(10)
                }
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            startPlayback(resetCandidates: true)
        }
    }

    // MARK: - Inline Controls Overlay

    private var inlineControlsOverlay: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.35), .clear, .black.opacity(0.6)],
                startPoint: .top,
                endPoint: .bottom
            )
            .contentShape(Rectangle())
            .onTapGesture {
                toggleControlsVisibility()
            }

            // Center Play/Pause
            Button {
                togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(.black.opacity(0.5), in: Circle())
            }
            .buttonStyle(.plain)

            // Top-right quick controls (mute + speed)
            VStack {
                HStack(spacing: 8) {
                    Spacer()

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button {
                                playbackRate = rate
                                if isPlaying {
                                    player?.rate = rate
                                }
                            } label: {
                                HStack {
                                    Text(formatRate(rate))
                                    if rate == playbackRate {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(formatRate(playbackRate))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.5), in: Capsule())
                    }

                    Button {
                        isMuted.toggle()
                        player?.isMuted = isMuted
                        scheduleControlsHide()
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 8)
                .padding(.trailing, 8)

                Spacer()

                // Bottom scrubber + fullscreen
                HStack(spacing: 6) {
                    Text(formatClock(currentTime))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Slider(
                        value: Binding(
                            get: { duration > 0 ? min(currentTime, duration) : 0 },
                            set: { newVal in
                                currentTime = newVal
                            }
                        ),
                        in: 0...max(duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                let target = CMTime(seconds: currentTime, preferredTimescale: 600)
                                player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                                scheduleControlsHide()
                            } else {
                                hideControlsTask?.cancel()
                            }
                        }
                    )
                    .tint(.white)
                    .controlSize(.mini)

                    Text(formatClock(duration))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Button {
                        openFullscreenOverlay(allowReusePlayer: true)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Playback Lifecycle

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showControls.toggle()
        }
        if showControls && isPlaying {
            scheduleControlsHide()
        } else {
            hideControlsTask?.cancel()
            hideControlsTask = nil
        }
    }

    private func updateBufferingState(_ buffering: Bool) {
        isBuffering = buffering
        bufferingDelayTask?.cancel()
        bufferingDelayTask = nil
        if buffering {
            bufferingDelayTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if isBuffering {
                        showBufferingIndicator = true
                    }
                }
            }
        } else {
            showBufferingIndicator = false
        }
    }

    private func updateMeasuredVideoSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        if let existing = measuredVideoSize,
           abs(existing.width - size.width) < 1,
           abs(existing.height - size.height) < 1 {
            return
        }
        withAnimation(Self.aspectAnimation) {
            measuredVideoSize = size
        }
        manager.recordDimensions(size, for: activeMedia)
    }

    private func loadTrackDimensions(from asset: AVAsset) {
        Task {
            guard let tracks = try? await asset.loadTracks(withMediaType: .video),
                  let track = tracks.first,
                  let naturalSize = try? await track.load(.naturalSize),
                  let preferredTransform = try? await track.load(.preferredTransform) else {
                return
            }
            let transformed = naturalSize.applying(preferredTransform)
            let displaySize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            await MainActor.run {
                updateMeasuredVideoSize(displaySize)
            }
        }
    }

    private func scheduleBlackBarDetection(for item: AVPlayerItem, output: AVPlayerItemVideoOutput) {
        guard detectedContentAspect == nil else {
            item.remove(output)
            videoOutput = nil
            return
        }
        blackBarProbeTask?.cancel()
        blackBarProbeTask = Task {
            let probeDelaysMs: [Int] = [120, 450, 950]
            for delayMs in probeDelaysMs {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                let outcome = await MainActor.run { () -> VideoBlackBarResult? in
                    guard self.player?.currentItem === item else { return nil }
                    // Only probe encoded horizontal pillarboxes when the displayed video itself is landscape.
                    // Native portrait videos (including 90/270-degree rotated tracks) already resize cleanly
                    // via measuredVideoSize without pixel scanning.
                    guard self.rawVideoAspectRatio > 1.05 else { return .noBars }
                    let currentItemTime = item.currentTime()
                    guard currentItemTime.isValid, !currentItemTime.isIndefinite else {
                        return .inconclusive
                    }
                    guard output.hasNewPixelBuffer(forItemTime: currentItemTime),
                          let buffer = output.copyPixelBuffer(forItemTime: currentItemTime, itemTimeForDisplay: nil) else {
                        return .inconclusive
                    }
                    let bufW = CGFloat(CVPixelBufferGetWidth(buffer))
                    let bufH = CGFloat(CVPixelBufferGetHeight(buffer))
                    guard bufW > 1, bufH > 1, abs((bufW / bufH) - self.rawVideoAspectRatio) < 0.18 else {
                        return .noBars
                    }
                    return VideoBlackBarDetector.detectHorizontalPillarbox(in: buffer)
                }
                guard let outcome else { return }
                switch outcome {
                case .inconclusive:
                    continue
                case .noBars:
                    await MainActor.run {
                        item.remove(output)
                        if self.videoOutput === output { self.videoOutput = nil }
                    }
                    return
                case .croppedAspect(let croppedRatio):
                    await MainActor.run {
                        withAnimation(Self.aspectAnimation) {
                            self.detectedContentAspect = croppedRatio
                        }
                        self.manager.recordContentAspectRatio(croppedRatio, for: self.activeMedia)
                        item.remove(output)
                        if self.videoOutput === output { self.videoOutput = nil }
                    }
                    return
                }
            }
            await MainActor.run {
                item.remove(output)
                if self.videoOutput === output { self.videoOutput = nil }
            }
        }
    }

    private func startPlayback(resetCandidates: Bool) {
        InlineVideoPlaybackManager.configureAudioSession()
        withAnimation(.easeOut(duration: 0.18)) {
            manager.activate(playbackId)
            errorMessage = nil
            // Match Android: start cleanly with all inline overlay buttons hidden; tap once to reveal.
            showControls = false
        }
        hideControlsTask?.cancel()
        hideControlsTask = nil

        if resetCandidates {
            candidateUrls = InlineVideoPlaybackManager.expandedCandidateUrls(from: activeMedia)
            candidateIndex = 0
        }
        playCurrentCandidate()
    }

    private func playCurrentCandidate() {
        cleanupPlayer()

        guard candidateIndex < candidateUrls.count else {
            attemptRefreshExpiredMedia()
            return
        }

        let rawUrl = candidateUrls[candidateIndex]
        let cookie = accountStore.activeAccount?.cookieHeader
        guard let item = InlineVideoPlaybackManager.makePlayerItem(urlString: rawUrl, cookie: cookie) else {
            advanceToNextCandidate()
            return
        }

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        if detectedContentAspect == nil {
            item.add(output)
            videoOutput = output
        }

        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = isMuted
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer
        isVideoFrameReady = false
        updateBufferingState(true)
        isPlaying = true
        loadTrackDimensions(from: item.asset)
        attachPlayerObservers(to: newPlayer, item: item, enableBlackBarProbe: true)
        newPlayer.play()
    }

    private func attachPlayerObservers(
        to activePlayer: AVPlayer,
        item: AVPlayerItem,
        enableBlackBarProbe: Bool
    ) {
        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { observedItem, _ in
            let size = observedItem.presentationSize
            guard size.width > 1, size.height > 1 else { return }
            Task { @MainActor in
                updateMeasuredVideoSize(size)
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            Task { @MainActor in
                switch observedItem.status {
                case .readyToPlay:
                    let dur = observedItem.duration.seconds
                    if dur.isFinite && dur > 0 {
                        duration = dur
                    }
                    if observedItem.presentationSize.width > 1, observedItem.presentationSize.height > 1 {
                        updateMeasuredVideoSize(observedItem.presentationSize)
                    }
                    updateBufferingState(false)
                    activePlayer.playImmediately(atRate: playbackRate)
                    if enableBlackBarProbe, let activeOutput = videoOutput, observedItem === activePlayer.currentItem {
                        scheduleBlackBarDetection(for: observedItem, output: activeOutput)
                    }
                case .failed:
                    advanceToNextCandidate()
                default:
                    break
                }
            }
        }

        timeControlObservation = activePlayer.observe(\.timeControlStatus, options: [.new]) { observedPlayer, _ in
            Task { @MainActor in
                switch observedPlayer.timeControlStatus {
                case .playing:
                    updateBufferingState(false)
                    isPlaying = true
                case .waitingToPlayAtSpecifiedRate:
                    updateBufferingState(true)
                case .paused:
                    isPlaying = false
                @unknown default:
                    break
                }
            }
        }

        timeObserverToken = activePlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.4, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                guard !isScrubbing else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    currentTime = sec
                }
                if duration <= 0, let dur = activePlayer.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                    duration = dur
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in
                activePlayer.seek(to: .zero)
                currentTime = 0
                stopPlayback()
            }
        }
    }

    private func openFullscreenOverlay(allowReusePlayer: Bool) {
        if let onOpenFullscreen {
            stopPlayback()
            onOpenFullscreen(activeMedia)
            return
        }

        let sourceRect = boundsCollector.currentGlobalFrame(for: 0)
        var handedPlayer: AVPlayer? = nil
        var handedWasPlaying = false

        if allowReusePlayer, let existing = player {
            let liveTime = existing.currentTime().seconds
            if liveTime.isFinite && liveTime >= 0 {
                currentTime = liveTime
            }
            handedWasPlaying = isPlaying || existing.timeControlStatus == .playing
            detachObservationsOnly()
            handedPlayer = existing
            player = nil
            isHandedOffToFullscreen = true
            showControls = false
            manager.activate(playbackId)
        } else {
            stopPlayback()
            isHandedOffToFullscreen = true
            manager.activate(playbackId)
        }

        let presentation = VideoPresentation(
            media: activeMedia,
            playbackId: playbackId,
            statusIdForRefresh: statusIdForRefresh,
            existingPlayer: handedPlayer,
            wasPlaying: handedWasPlaying,
            isMuted: isMuted,
            playbackRate: playbackRate,
            initialCurrentTime: currentTime,
            initialDuration: duration,
            initialMeasuredSize: measuredVideoSize,
            initialDetectedContentAspect: detectedContentAspect,
            sourceCollector: boundsCollector,
            initialSourceRect: sourceRect,
            sourceCornerRadius: 10,
            onReturnToInline: { state in
                reclaimPlayerFromFullscreen(state)
            }
        )
        coordinator.openVideo(presentation)
    }

    private func reclaimPlayerFromFullscreen(_ state: VideoFullscreenReturnState) {
        isHandedOffToFullscreen = false
        if let size = state.measuredVideoSize, size.width > 1, size.height > 1 {
            measuredVideoSize = size
            manager.recordDimensions(size, for: activeMedia)
        }
        if let cropped = state.detectedContentAspect {
            detectedContentAspect = cropped
            manager.recordContentAspectRatio(cropped, for: activeMedia)
        }
        isMuted = state.isMuted
        playbackRate = state.playbackRate
        currentTime = state.currentTime
        if state.duration > 0 {
            duration = state.duration
        }

        if let returnedPlayer = state.player, let item = returnedPlayer.currentItem {
            manager.activate(playbackId)
            detachObservationsOnly()
            returnedPlayer.isMuted = state.isMuted
            player = returnedPlayer
            errorMessage = nil
            isBuffering = false
            showBufferingIndicator = false
            isVideoFrameReady = true
            showControls = false
            isPlaying = state.isPlaying
            attachPlayerObservers(to: returnedPlayer, item: item, enableBlackBarProbe: false)
            if state.isPlaying {
                returnedPlayer.playImmediately(atRate: state.playbackRate)
            }
        } else {
            cleanupPlayer()
            manager.deactivate(playbackId)
        }
    }

    private func advanceToNextCandidate() {
        candidateIndex += 1
        if candidateIndex < candidateUrls.count {
            playCurrentCandidate()
        } else {
            attemptRefreshExpiredMedia()
        }
    }

    private func attemptRefreshExpiredMedia() {
        if !hasRefreshedFromServer, let statusId = statusIdForRefresh, !statusId.isEmpty {
            hasRefreshedFromServer = true
            updateBufferingState(true)
            Task {
                if let detail = try? await holder.client.loadStatusDetail(statusId: statusId) {
                    let refreshed = detail.media ?? detail.retweetedStatus?.media
                    if let refreshed {
                        let newUrls = InlineVideoPlaybackManager.expandedCandidateUrls(from: refreshed)
                        if !newUrls.isEmpty {
                            activeMedia = refreshed
                            candidateUrls = newUrls
                            candidateIndex = 0
                            playCurrentCandidate()
                            return
                        }
                    }
                }
                updateBufferingState(false)
                isPlaying = false
                errorMessage = "视频加载失败，可点击重试"
            }
            return
        }
        updateBufferingState(false)
        isPlaying = false
        errorMessage = "视频加载失败，可点击重试"
    }

    private func togglePlayPause() {
        guard let player else {
            startPlayback(resetCandidates: true)
            return
        }
        if isPlaying {
            player.pause()
            isPlaying = false
            hideControlsTask?.cancel()
        } else {
            InlineVideoPlaybackManager.configureAudioSession()
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
            hideControlsTask?.cancel()
            withAnimation(.easeInOut(duration: 0.18)) {
                showControls = false
            }
        }
    }

    private func stopPlayback() {
        cleanupPlayer()
        manager.deactivate(playbackId)
    }

    private func detachObservationsOnly() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        bufferingDelayTask?.cancel()
        bufferingDelayTask = nil
        blackBarProbeTask?.cancel()
        blackBarProbeTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        if let output = videoOutput, let currentItem = player?.currentItem {
            currentItem.remove(output)
        }
        videoOutput = nil
        if let token = timeObserverToken, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserverToken = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
    }

    private func cleanupPlayer() {
        detachObservationsOnly()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        isBuffering = false
        showBufferingIndicator = false
        isVideoFrameReady = false
        showControls = false
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if isPlaying && !isScrubbing {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls = false
                    }
                }
            }
        }
    }

    private func formatRate(_ rate: Float) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }

    private func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Native UIKit Gesture Overlay for Fullscreen Video (Tap / Double-Tap / 2x Long-Press / Vertical Dismiss)

private struct FullscreenVideoTouchOverlay: UIViewRepresentable {
    var canVerticalDismiss: () -> Bool
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLongPressBoostChanged: (Bool) -> Void
    let onVerticalDragChanged: (CGSize) -> Void
    let onVerticalDragEnded: (CGSize, CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            canVerticalDismiss: canVerticalDismiss,
            onSingleTap: onSingleTap,
            onDoubleTap: onDoubleTap,
            onLongPressBoostChanged: onLongPressBoostChanged,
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
        longPress.minimumPressDuration = 0.35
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
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.canVerticalDismiss = canVerticalDismiss
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onLongPressBoostChanged = onLongPressBoostChanged
        context.coordinator.onVerticalDragChanged = onVerticalDragChanged
        context.coordinator.onVerticalDragEnded = onVerticalDragEnded
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canVerticalDismiss: () -> Bool
        var onSingleTap: () -> Void
        var onDoubleTap: () -> Void
        var onLongPressBoostChanged: (Bool) -> Void
        var onVerticalDragChanged: (CGSize) -> Void
        var onVerticalDragEnded: (CGSize, CGPoint) -> Void
        weak var verticalPanRecognizer: UIPanGestureRecognizer?

        init(
            canVerticalDismiss: @escaping () -> Bool,
            onSingleTap: @escaping () -> Void,
            onDoubleTap: @escaping () -> Void,
            onLongPressBoostChanged: @escaping (Bool) -> Void,
            onVerticalDragChanged: @escaping (CGSize) -> Void,
            onVerticalDragEnded: @escaping (CGSize, CGPoint) -> Void
        ) {
            self.canVerticalDismiss = canVerticalDismiss
            self.onSingleTap = onSingleTap
            self.onDoubleTap = onDoubleTap
            self.onLongPressBoostChanged = onLongPressBoostChanged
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
            switch gesture.state {
            case .began:
                onLongPressBoostChanged(true)
            case .ended, .cancelled, .failed:
                onLongPressBoostChanged(false)
            default:
                break
            }
        }

        @objc func handleVerticalPan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            let velocity = gesture.velocity(in: gesture.view)
            let size = CGSize(width: translation.x, height: translation.y)
            switch gesture.state {
            case .began, .changed:
                onVerticalDragChanged(size)
            case .ended, .cancelled, .failed:
                onVerticalDragEnded(size, velocity)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === verticalPanRecognizer {
                guard canVerticalDismiss(),
                      let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                    return false
                }
                let velocity = pan.velocity(in: pan.view)
                let translation = pan.translation(in: pan.view)
                let dy = abs(velocity.y) > 5 ? abs(velocity.y) : abs(translation.y)
                let dx = abs(velocity.x) > 5 ? abs(velocity.x) : abs(translation.x)
                return dy > dx * 1.15 && (abs(velocity.y) > 10 || abs(translation.y) > 4)
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === verticalPanRecognizer || otherGestureRecognizer === verticalPanRecognizer {
                return false
            }
            return true
        }
    }
}

// MARK: - Synchronized Source-Card <-> Fullscreen Video Morph Container

private struct AnimatableVideoMorphFrame<Content: View>: View, Animatable {
    let startRect: CGRect       // card rect in overlay coords (progress = 0)
    let endRect: CGRect         // fullscreen or drag-release rect in overlay coords (progress = 1)
    let startCornerRadius: CGFloat
    let endCornerRadius: CGFloat
    let maxBackdropAlpha: CGFloat
    let fadeOutOnZero: Bool
    var progress: CGFloat       // 0 = card, 1 = expanded
    let content: Content

    init(
        startRect: CGRect,
        endRect: CGRect,
        startCornerRadius: CGFloat,
        endCornerRadius: CGFloat,
        maxBackdropAlpha: CGFloat,
        fadeOutOnZero: Bool,
        progress: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.startRect = startRect
        self.endRect = endRect
        self.startCornerRadius = startCornerRadius
        self.endCornerRadius = endCornerRadius
        self.maxBackdropAlpha = maxBackdropAlpha
        self.fadeOutOnZero = fadeOutOnZero
        self.progress = progress
        self.content = content()
    }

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
        let rawRadius = startCornerRadius + (endCornerRadius - startCornerRadius) * clamped
        let cornerRadius = min(max(rawRadius, 0), min(width, height) / 2.0)
        let contentOpacity: CGFloat = fadeOutOnZero ? clamped : 1.0

        ZStack(alignment: .topLeading) {
            Color.black
                .opacity(maxBackdropAlpha * clamped)

            content
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .opacity(contentOpacity)
                .position(x: centerX, y: centerY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum VideoTransitionPhase: Equatable {
    case opening
    case interactive
    case closing
}

// MARK: - Root Transparent Fullscreen Video Overlay (Source-Rect Zoom + Live-Background Drag Dismiss)

struct FullscreenVideoOverlayView: View {
    let presentation: VideoPresentation

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    private var manager: InlineVideoPlaybackManager { InlineVideoPlaybackManager.shared }

    @State private var activeMedia: FeedMedia
    @State private var player: AVPlayer?
    @State private var isPlaying: Bool
    @State private var isMuted: Bool
    @State private var playbackRate: Float
    @State private var isBoosting = false
    @State private var isBuffering = false
    @State private var showBufferingIndicator = false
    @State private var isVideoFrameReady: Bool
    @State private var showControls = false
    @State private var errorMessage: String?
    @State private var currentTime: Double
    @State private var duration: Double
    @State private var isScrubbing = false
    @State private var candidateUrls: [String] = []
    @State private var candidateIndex: Int = 0
    @State private var hasRefreshedFromServer = false
    @State private var measuredVideoSize: CGSize?
    @State private var detectedContentAspect: CGFloat?

    // Morph & drag dismiss state
    @State private var phase: VideoTransitionPhase = .opening
    @State private var morphProgress: CGFloat = 0.0
    @State private var dragOffset: CGSize = .zero
    @State private var morphStartGlobalRect: CGRect?
    @State private var morphEndLocalRect: CGRect?
    @State private var morphEndCornerRadius: CGFloat = 0
    @State private var morphMaxBackdropAlpha: CGFloat = 1.0
    @State private var morphFadeOutOnZero = false
    @State private var safeAreaInsets: UIEdgeInsets = .zero
    @State private var hasReturnedPlayer = false

    // Observers & async tasks
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeControlObservation: NSKeyValueObservation?
    @State private var presentationSizeObservation: NSKeyValueObservation?
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var transitionTask: Task<Void, Never>?
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var bufferingDelayTask: Task<Void, Never>?

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.5, 2.0, 3.0]

    init(presentation: VideoPresentation) {
        self.presentation = presentation
        _activeMedia = State(initialValue: presentation.media)
        _player = State(initialValue: presentation.existingPlayer)
        _isPlaying = State(initialValue: presentation.existingPlayer != nil ? presentation.wasPlaying : true)
        _isMuted = State(initialValue: presentation.isMuted)
        _playbackRate = State(initialValue: presentation.playbackRate)
        _isVideoFrameReady = State(initialValue: presentation.existingPlayer != nil)
        _currentTime = State(initialValue: presentation.initialCurrentTime)
        _duration = State(initialValue: max(presentation.initialDuration, Double(presentation.media.durationSeconds ?? 0)))
        _measuredVideoSize = State(initialValue: presentation.initialMeasuredSize ?? InlineVideoPlaybackManager.shared.cachedDimensions(for: presentation.media))
        _detectedContentAspect = State(initialValue: presentation.initialDetectedContentAspect ?? InlineVideoPlaybackManager.shared.cachedContentAspectRatio(for: presentation.media))
        _morphStartGlobalRect = State(initialValue: presentation.initialSourceRect)
    }

    private var rawVideoAspectRatio: CGFloat {
        if let size = measuredVideoSize, size.width > 1, size.height > 1 {
            return size.width / size.height
        }
        return activeMedia.coverAspectRatio
    }

    private var effectiveAspectRatio: CGFloat {
        let raw = detectedContentAspect ?? rawVideoAspectRatio
        return min(max(raw, 0.42), 2.35)
    }

    private var activeVideoGravity: AVLayerVideoGravity {
        if detectedContentAspect != nil {
            return .resizeAspectFill
        }
        return abs(effectiveAspectRatio - rawVideoAspectRatio) < 0.08 ? .resizeAspectFill : .resizeAspect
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

    private func interactiveDragCornerRadius(dragHeight: CGFloat, containerHeight: CGFloat) -> CGFloat {
        let p = dragDismissProgress(dragHeight: dragHeight, containerHeight: containerHeight)
        return min(12.0, 12.0 * p * 1.5)
    }

    private func displayedRect(
        containerSize: CGSize,
        dragTranslation: CGSize
    ) -> CGRect {
        let fitRect = computeGalleryFitRect(containerSize: containerSize, imageAspect: effectiveAspectRatio)
        let dragScale = dragDismissScale(dragHeight: dragTranslation.height, containerHeight: containerSize.height)
        let w = fitRect.width * dragScale
        let h = fitRect.height * dragScale
        return CGRect(
            x: containerSize.width / 2 + dragTranslation.width * 0.85 - w / 2,
            y: containerSize.height / 2 + dragTranslation.height - h / 2,
            width: w,
            height: h
        )
    }

    var body: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let overlayOrigin = geo.frame(in: .global).origin
            let fitRect = computeGalleryFitRect(containerSize: containerSize, imageAspect: effectiveAspectRatio)
            let interactiveRect = displayedRect(containerSize: containerSize, dragTranslation: dragOffset)
            let interactiveAlpha = interactiveBackdropAlpha(dragHeight: dragOffset.height, containerHeight: containerSize.height)
            let dragCorner = interactiveDragCornerRadius(dragHeight: dragOffset.height, containerHeight: containerSize.height)

            let endRect: CGRect = {
                switch phase {
                case .opening:
                    return fitRect
                case .interactive:
                    return interactiveRect
                case .closing:
                    return morphEndLocalRect ?? interactiveRect
                }
            }()

            let startRect: CGRect = {
                if let globalRect = morphStartGlobalRect {
                    return CGRect(
                        x: globalRect.origin.x - overlayOrigin.x,
                        y: globalRect.origin.y - overlayOrigin.y,
                        width: globalRect.width,
                        height: globalRect.height
                    )
                }
                let w = endRect.width * 0.78
                let h = endRect.height * 0.78
                let driftY: CGFloat = dragOffset.height == 0 ? 0 : (dragOffset.height > 0 ? 44 : -44)
                return CGRect(
                    x: endRect.midX - w / 2,
                    y: endRect.midY + driftY - h / 2,
                    width: w,
                    height: h
                )
            }()

            let effectiveProgress: CGFloat = (phase == .interactive) ? 1.0 : morphProgress
            let effectiveMaxBackdropAlpha: CGFloat = (phase == .interactive) ? interactiveAlpha : morphMaxBackdropAlpha
            let effectiveEndCornerRadius: CGFloat = (phase == .interactive) ? dragCorner : morphEndCornerRadius
            let isDraggingDown = phase == .interactive && dragOffset != .zero

            ZStack {
                // Single persistent video morph container — AVPlayerLayer stays alive across open, play, drag, and close!
                AnimatableVideoMorphFrame(
                    startRect: startRect,
                    endRect: endRect,
                    startCornerRadius: morphStartGlobalRect != nil ? presentation.sourceCornerRadius : 12,
                    endCornerRadius: effectiveEndCornerRadius,
                    maxBackdropAlpha: effectiveMaxBackdropAlpha,
                    fadeOutOnZero: morphFadeOutOnZero || morphStartGlobalRect == nil,
                    progress: effectiveProgress
                ) {
                    ZStack {
                        Color.black

                        if let player {
                            InlinePlayerSurfaceView(
                                player: player,
                                videoGravity: activeVideoGravity,
                                onReadyForDisplay: {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        isVideoFrameReady = true
                                    }
                                }
                            )
                        }

                        if !isVideoFrameReady, let cover = activeMedia.coverUrl {
                            Color.clear
                                .overlay {
                                    WeiboRemoteImage(urlString: cover, contentMode: .fill)
                                }
                                .clipped()
                                .allowsHitTesting(false)
                        }

                        if showBufferingIndicator && errorMessage == nil && phase == .interactive {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.1)
                                .padding(14)
                                .background(.black.opacity(0.45), in: Circle())
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }
                }
                .contentShape(Rectangle())

                // Fullscreen UIKit gesture layer (single tap, double tap, 2x long-press, vertical dismiss)
                if phase == .interactive && errorMessage == nil {
                    FullscreenVideoTouchOverlay(
                        canVerticalDismiss: {
                            phase == .interactive && !isScrubbing && !isBoosting
                        },
                        onSingleTap: {
                            toggleControlsVisibility()
                        },
                        onDoubleTap: {
                            togglePlayPause()
                        },
                        onLongPressBoostChanged: { active in
                            handleLongPressBoost(active)
                        },
                        onVerticalDragChanged: { translation in
                            guard phase == .interactive, !isScrubbing, !isBoosting else { return }
                            if showControls {
                                showControls = false
                                hideControlsTask?.cancel()
                            }
                            dragOffset = translation
                        },
                        onVerticalDragEnded: { translation, velocity in
                            guard phase == .interactive else {
                                dragOffset = .zero
                                return
                            }
                            let threshold = max(96.0, containerSize.height * 0.12)
                            if abs(translation.height) > threshold || abs(velocity.y) > 780.0 {
                                beginDismiss(
                                    containerSize: containerSize,
                                    dragTranslation: translation
                                )
                            } else {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                    dragOffset = .zero
                                }
                            }
                        }
                    )
                }

                // 2.0x boost indicator pill
                if isBoosting && phase == .interactive {
                    VStack {
                        Text("2.0x 快进播放中")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.72), in: Capsule())
                            .padding(.top, max(safeAreaInsets.top, 16) + 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                // Error recovery view
                if let errorMessage, phase == .interactive {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.9))
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.88))
                        HStack(spacing: 12) {
                            Button("重新加载") {
                                startFreshPlayback()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(theme.accentColor, in: Capsule())

                            Button("关闭") {
                                beginDismiss(containerSize: containerSize, dragTranslation: .zero)
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(.white.opacity(0.22), in: Capsule())
                        }
                    }
                    .padding(24)
                }

                // Interactive fullscreen playback controls (toggled by single tap, hidden during drag/morph)
                if showControls && phase == .interactive && !isDraggingDown && !isBoosting && errorMessage == nil {
                    fullscreenControlsOverlay(containerSize: containerSize)
                        .transition(.opacity)
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .onChange(of: containerSize) { _, _ in
                safeAreaInsets = currentWindowSafeAreaInsets()
            }
        }
        .ignoresSafeArea()
        .onAppear {
            safeAreaInsets = currentWindowSafeAreaInsets()
            setupInitialPlaybackAndOpen()
        }
        .onDisappear {
            transitionTask?.cancel()
            transitionTask = nil
            if !hasReturnedPlayer {
                cleanupPlayer(releasePlayer: true)
                if coordinator.videoPresentation?.id != presentation.id {
                    coordinator.setHiddenVideoSource(groupId: nil)
                }
            }
        }
    }

    // MARK: - Fullscreen Controls Overlay

    private func fullscreenControlsOverlay(containerSize: CGSize) -> some View {
        ZStack {
            // Subtle top & bottom gradient scrims for legible controls
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(0.55), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(safeAreaInsets.top, 20) + 84)

                Spacer()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.65)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(safeAreaInsets.bottom, 20) + 96)
            }
            .allowsHitTesting(false)

            // Center Play/Pause button
            Button {
                togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(.black.opacity(0.52), in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)

            // Top bar + Bottom scrubber bar
            VStack {
                HStack(spacing: 10) {
                    Button {
                        beginDismiss(containerSize: containerSize, dragTranslation: .zero)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button {
                                playbackRate = rate
                                if isPlaying {
                                    player?.rate = rate
                                }
                                scheduleControlsHide()
                            } label: {
                                HStack {
                                    Text(formatRate(rate))
                                    if rate == playbackRate {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(formatRate(playbackRate))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.48), in: Capsule())
                    }

                    Button {
                        isMuted.toggle()
                        player?.isMuted = isMuted
                        scheduleControlsHide()
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, max(safeAreaInsets.left, safeAreaInsets.right) + 16)
                .padding(.top, max(safeAreaInsets.top, 14) + 10)

                Spacer()

                HStack(spacing: 10) {
                    Text(formatClock(currentTime))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Slider(
                        value: Binding(
                            get: { duration > 0 ? min(currentTime, duration) : 0 },
                            set: { newVal in
                                currentTime = newVal
                            }
                        ),
                        in: 0...max(duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                let target = CMTime(seconds: currentTime, preferredTimescale: 600)
                                player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                                scheduleControlsHide()
                            } else {
                                hideControlsTask?.cancel()
                            }
                        }
                    )
                    .tint(.white)

                    Text(formatClock(duration))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Button {
                        beginDismiss(containerSize: containerSize, dragTranslation: .zero)
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, max(safeAreaInsets.left, safeAreaInsets.right) + 16)
                .padding(.bottom, max(safeAreaInsets.bottom, 16) + 14)
            }
        }
    }

    // MARK: - Open & Close Shared-Element Transitions

    @MainActor
    private func setupInitialPlaybackAndOpen() {
        InlineVideoPlaybackManager.configureAudioSession()

        if let existing = player, let item = existing.currentItem {
            existing.isMuted = isMuted
            attachObservers(to: existing, item: item)
            if presentation.wasPlaying {
                existing.playImmediately(atRate: playbackRate)
                isPlaying = true
            } else {
                isPlaying = false
            }
        } else {
            startFreshPlayback()
        }

        if let groupId = presentation.sourceCollector?.groupId,
           morphStartGlobalRect != nil {
            coordinator.setHiddenVideoSource(groupId: groupId)
        }

        let hasSourceMorph = morphStartGlobalRect != nil
        morphMaxBackdropAlpha = 1.0
        morphEndCornerRadius = 0
        morphFadeOutOnZero = !hasSourceMorph
        morphEndLocalRect = nil
        morphProgress = 0.0
        phase = .opening

        transitionTask?.cancel()
        transitionTask = Task { @MainActor in
            // Commit one display frame at progress == 0 on sourceRect before launching the zoom spring.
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
                coordinator.setHiddenVideoSource(groupId: groupId)
            }
        }
    }

    @MainActor
    private func beginDismiss(
        containerSize: CGSize,
        dragTranslation: CGSize
    ) {
        guard phase != .closing else { return }
        transitionTask?.cancel()
        hideControlsTask?.cancel()
        showControls = false
        if isBoosting {
            isBoosting = false
            if isPlaying {
                player?.rate = playbackRate
            }
        }

        let releaseRect = displayedRect(containerSize: containerSize, dragTranslation: dragTranslation)
        let startBackdropAlpha = interactiveBackdropAlpha(dragHeight: dragTranslation.height, containerHeight: containerSize.height)
        let startDragCorner = interactiveDragCornerRadius(dragHeight: dragTranslation.height, containerHeight: containerSize.height)

        let liveTargetGlobalRect: CGRect? = presentation.sourceCollector?.currentGlobalFrame(for: 0)
            ?? presentation.initialSourceRect

        morphEndLocalRect = releaseRect
        morphStartGlobalRect = liveTargetGlobalRect
        morphEndCornerRadius = startDragCorner
        morphMaxBackdropAlpha = startBackdropAlpha
        morphFadeOutOnZero = (liveTargetGlobalRect == nil)
        morphProgress = 1.0

        if let groupId = presentation.sourceCollector?.groupId, liveTargetGlobalRect != nil {
            coordinator.setHiddenVideoSource(groupId: groupId)
        } else {
            coordinator.setHiddenVideoSource(groupId: nil)
        }

        phase = .closing

        transitionTask = Task { @MainActor in
            // Commit one seamless handoff frame at progress == 1 before shrinking back to source card.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }

            if liveTargetGlobalRect != nil {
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

            if let onReturnToInline = presentation.onReturnToInline, liveTargetGlobalRect != nil {
                let liveTime = player?.currentTime().seconds
                let resolvedTime = (liveTime?.isFinite == true && (liveTime ?? -1) >= 0) ? (liveTime ?? currentTime) : currentTime
                let handedPlayer = player
                let currentlyPlaying = isPlaying || handedPlayer?.timeControlStatus == .playing

                detachObserversOnly()
                hasReturnedPlayer = true
                onReturnToInline(
                    VideoFullscreenReturnState(
                        player: handedPlayer,
                        isPlaying: currentlyPlaying,
                        isMuted: isMuted,
                        playbackRate: playbackRate,
                        currentTime: resolvedTime,
                        duration: duration,
                        measuredVideoSize: measuredVideoSize,
                        detectedContentAspect: detectedContentAspect
                    )
                )
                coordinator.setHiddenVideoSource(groupId: nil)
                // Let the underlying inline card attach and draw the live video layer before removing overlay.
                try? await Task.sleep(for: .milliseconds(48))
                guard !Task.isCancelled else { return }
                player = nil
                coordinator.finishVideoDismiss(id: presentation.id)
            } else {
                cleanupPlayer(releasePlayer: true)
                manager.deactivate(presentation.playbackId)
                coordinator.setHiddenVideoSource(groupId: nil)
                coordinator.finishVideoDismiss(id: presentation.id)
            }
        }
    }

    // MARK: - Playback Control & Observers

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showControls.toggle()
        }
        if showControls && isPlaying {
            scheduleControlsHide()
        } else {
            hideControlsTask?.cancel()
            hideControlsTask = nil
        }
    }

    private func togglePlayPause() {
        guard let player else {
            startFreshPlayback()
            return
        }
        if isPlaying {
            player.pause()
            isPlaying = false
            hideControlsTask?.cancel()
            withAnimation(.easeInOut(duration: 0.16)) {
                showControls = true
            }
        } else {
            InlineVideoPlaybackManager.configureAudioSession()
            if duration > 0 && currentTime >= max(duration - 0.15, 0) {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
            scheduleControlsHide()
        }
    }

    private func handleLongPressBoost(_ active: Bool) {
        guard let player, phase == .interactive, errorMessage == nil else { return }
        if active {
            guard !isBoosting else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                isBoosting = true
                showControls = false
            }
            hideControlsTask?.cancel()
            if !isPlaying {
                InlineVideoPlaybackManager.configureAudioSession()
                isPlaying = true
            }
            player.playImmediately(atRate: 2.0)
        } else if isBoosting {
            withAnimation(.easeOut(duration: 0.14)) {
                isBoosting = false
            }
            if isPlaying {
                player.rate = playbackRate
            }
        }
    }

    private func startFreshPlayback() {
        InlineVideoPlaybackManager.configureAudioSession()
        errorMessage = nil
        candidateUrls = InlineVideoPlaybackManager.expandedCandidateUrls(from: activeMedia)
        candidateIndex = 0
        loadCurrentCandidate()
    }

    private func loadCurrentCandidate() {
        cleanupPlayer(releasePlayer: true)
        guard candidateIndex < candidateUrls.count else {
            attemptRefreshExpiredMedia()
            return
        }
        let cookie = accountStore.activeAccount?.cookieHeader
        guard let item = InlineVideoPlaybackManager.makePlayerItem(urlString: candidateUrls[candidateIndex], cookie: cookie) else {
            candidateIndex += 1
            loadCurrentCandidate()
            return
        }
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = isMuted
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer
        isVideoFrameReady = false
        updateBufferingState(true)
        isPlaying = true
        attachObservers(to: newPlayer, item: item)
        newPlayer.play()
    }

    private func attemptRefreshExpiredMedia() {
        if !hasRefreshedFromServer, let statusId = presentation.statusIdForRefresh, !statusId.isEmpty {
            hasRefreshedFromServer = true
            updateBufferingState(true)
            Task {
                if let detail = try? await holder.client.loadStatusDetail(statusId: statusId) {
                    let refreshed = detail.media ?? detail.retweetedStatus?.media
                    if let refreshed {
                        let newUrls = InlineVideoPlaybackManager.expandedCandidateUrls(from: refreshed)
                        if !newUrls.isEmpty {
                            activeMedia = refreshed
                            candidateUrls = newUrls
                            candidateIndex = 0
                            loadCurrentCandidate()
                            return
                        }
                    }
                }
                updateBufferingState(false)
                isPlaying = false
                errorMessage = "视频无法播放，请稍后重试"
            }
            return
        }
        updateBufferingState(false)
        isPlaying = false
        errorMessage = "视频无法播放，请稍后重试"
    }

    private func attachObservers(to activePlayer: AVPlayer, item: AVPlayerItem) {
        detachObserversOnly()

        if let dur = activePlayer.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
            duration = dur
        }
        if item.presentationSize.width > 1, item.presentationSize.height > 1 {
            measuredVideoSize = item.presentationSize
            manager.recordDimensions(item.presentationSize, for: activeMedia)
        }

        presentationSizeObservation = item.observe(\.presentationSize, options: [.new]) { observedItem, _ in
            let size = observedItem.presentationSize
            guard size.width > 1, size.height > 1 else { return }
            Task { @MainActor in
                measuredVideoSize = size
                manager.recordDimensions(size, for: activeMedia)
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            Task { @MainActor in
                switch observedItem.status {
                case .readyToPlay:
                    let dur = observedItem.duration.seconds
                    if dur.isFinite && dur > 0 {
                        duration = dur
                    }
                    if observedItem.presentationSize.width > 1, observedItem.presentationSize.height > 1 {
                        measuredVideoSize = observedItem.presentationSize
                        manager.recordDimensions(observedItem.presentationSize, for: activeMedia)
                    }
                    updateBufferingState(false)
                    if isPlaying {
                        activePlayer.playImmediately(atRate: isBoosting ? 2.0 : playbackRate)
                    }
                case .failed:
                    if !candidateUrls.isEmpty {
                        candidateIndex += 1
                        loadCurrentCandidate()
                    } else {
                        startFreshPlayback()
                    }
                default:
                    break
                }
            }
        }

        timeControlObservation = activePlayer.observe(\.timeControlStatus, options: [.new]) { observedPlayer, _ in
            Task { @MainActor in
                switch observedPlayer.timeControlStatus {
                case .playing:
                    updateBufferingState(false)
                    isPlaying = true
                case .waitingToPlayAtSpecifiedRate:
                    updateBufferingState(true)
                case .paused:
                    isPlaying = false
                @unknown default:
                    break
                }
            }
        }

        timeObserverToken = activePlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.35, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                guard !isScrubbing else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    currentTime = sec
                }
                if duration <= 0, let dur = activePlayer.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                    duration = dur
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in
                activePlayer.pause()
                isPlaying = false
                if isBoosting {
                    isBoosting = false
                }
                withAnimation(.easeInOut(duration: 0.18)) {
                    showControls = true
                }
            }
        }
    }

    private func updateBufferingState(_ buffering: Bool) {
        isBuffering = buffering
        bufferingDelayTask?.cancel()
        bufferingDelayTask = nil
        if buffering {
            bufferingDelayTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if isBuffering {
                        showBufferingIndicator = true
                    }
                }
            }
        } else {
            showBufferingIndicator = false
        }
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if isPlaying && !isScrubbing {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls = false
                    }
                }
            }
        }
    }

    private func detachObserversOnly() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        bufferingDelayTask?.cancel()
        bufferingDelayTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        if let token = timeObserverToken, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserverToken = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
    }

    private func cleanupPlayer(releasePlayer: Bool) {
        detachObserversOnly()
        if releasePlayer {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
        }
        player = nil
        isBuffering = false
        showBufferingIndicator = false
    }

    private func formatRate(_ rate: Float) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }

    private func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
