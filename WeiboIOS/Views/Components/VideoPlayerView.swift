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

// MARK: - Inline Feed Video Player Card (Plays Directly Inside Card)

struct InlineVideoPlayerCard: View {
    let media: FeedMedia
    let playbackId: String
    var statusIdForRefresh: String? = nil
    var isQuoted: Bool = false
    let onOpenFullscreen: (FeedMedia) -> Void

    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(WeiboClientHolder.self) private var holder
    @Environment(ThemeSettings.self) private var theme

    private var manager: InlineVideoPlaybackManager { InlineVideoPlaybackManager.shared }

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
        onOpenFullscreen: @escaping (FeedMedia) -> Void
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
                                    stopPlayback()
                                    onOpenFullscreen(activeMedia)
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
            if newValue != playbackId && player != nil {
                cleanupPlayer()
            }
        }
        .onDisappear {
            if isActive || player != nil {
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
                        stopPlayback()
                        onOpenFullscreen(activeMedia)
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
                    newPlayer.playImmediately(atRate: playbackRate)
                    if let activeOutput = videoOutput, observedItem === newPlayer.currentItem {
                        scheduleBlackBarDetection(for: observedItem, output: activeOutput)
                    }
                case .failed:
                    advanceToNextCandidate()
                default:
                    break
                }
            }
        }

        timeControlObservation = newPlayer.observe(\.timeControlStatus, options: [.new]) { observedPlayer, _ in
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

        timeObserverToken = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.4, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                guard !isScrubbing else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    currentTime = sec
                }
                if duration <= 0, let dur = newPlayer.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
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
                newPlayer.seek(to: .zero)
                currentTime = 0
                stopPlayback()
            }
        }

        newPlayer.play()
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

    private func cleanupPlayer() {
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

// MARK: - Fullscreen Video Sheet Player

struct VideoPlayerSheetView: View {
    let media: FeedMedia
    @Environment(\.dismiss) private var dismiss
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(ThemeSettings.self) private var theme

    @State private var player: AVPlayer?
    @State private var playbackRate: Float = 1.0
    @State private var isBoosting = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var candidateUrls: [String] = []
    @State private var candidateIndex: Int = 0
    @State private var statusObservation: NSKeyValueObservation?

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.5, 2.0, 3.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                        if pressing {
                            isBoosting = true
                            player.rate = 2.0
                        } else if isBoosting {
                            isBoosting = false
                            player.rate = playbackRate
                        }
                    }, perform: {})
            }

            if isLoading && errorMessage == nil {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在加载视频…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            if let errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.9))
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.88))
                    Button("重新加载") {
                        startPlayback()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(theme.accentColor, in: Capsule())
                }
            }

            VStack {
                HStack {
                    Button {
                        cleanup()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }

                    Spacer()

                    if isBoosting {
                        Text("2.0x 快进播放中")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.7), in: Capsule())
                    }

                    Spacer()

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button {
                                playbackRate = rate
                                player?.rate = rate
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()
            }
        }
        .onAppear {
            InlineVideoPlaybackManager.shared.stopAll()
            startPlayback()
        }
        .onDisappear {
            cleanup()
        }
    }

    private func startPlayback() {
        InlineVideoPlaybackManager.configureAudioSession()
        errorMessage = nil
        isLoading = true
        candidateUrls = InlineVideoPlaybackManager.expandedCandidateUrls(from: media)
        candidateIndex = 0
        loadCurrentCandidate()
    }

    private func loadCurrentCandidate() {
        cleanup()
        guard candidateIndex < candidateUrls.count else {
            isLoading = false
            errorMessage = "视频无法播放，请稍后重试"
            return
        }
        let cookie = accountStore.activeAccount?.cookieHeader
        guard let item = InlineVideoPlaybackManager.makePlayerItem(urlString: candidateUrls[candidateIndex], cookie: cookie) else {
            candidateIndex += 1
            loadCurrentCandidate()
            return
        }
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            Task { @MainActor in
                switch observedItem.status {
                case .readyToPlay:
                    isLoading = false
                    p.playImmediately(atRate: playbackRate)
                case .failed:
                    candidateIndex += 1
                    loadCurrentCandidate()
                default:
                    break
                }
            }
        }
        p.play()
    }

    private func cleanup() {
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func formatRate(_ rate: Float) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }
}
