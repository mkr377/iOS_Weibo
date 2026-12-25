import SwiftUI
import AVKit
import AVFoundation
import Observation

// MARK: - Shared Inline Playback Manager

@Observable
@MainActor
final class InlineVideoPlaybackManager {
    static let shared = InlineVideoPlaybackManager()

    var activePlaybackId: String?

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

// MARK: - Lightweight AVPlayerLayer Surface

private final class PlayerLayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct InlinePlayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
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
    @State private var isMuted = false
    @State private var playbackRate: Float = 1.0
    @State private var showControls = true
    @State private var errorMessage: String?
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var activeMedia: FeedMedia
    @State private var candidateUrls: [String] = []
    @State private var candidateIndex: Int = 0
    @State private var hasRefreshedFromServer = false
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeControlObservation: NSKeyValueObservation?
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var hideControlsTask: Task<Void, Never>?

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
    }

    private var isActive: Bool {
        manager.activePlaybackId == playbackId
    }

    @ViewBuilder
    private var sizedSurfacePlaceholder: some View {
        let ratio = activeMedia.coverAspectRatio
        if ratio < 0.92 {
            // Portrait video: keep compact width left-aligned instead of stretching full width
            let height: CGFloat = isQuoted ? 226 : 262
            let width = min(max(height * ratio, 132), isQuoted ? 182 : 212)
            Color.black
                .frame(width: width, height: height)
        } else if ratio < 1.45 {
            // Square / 4:3 video: cap height and scale width proportionally
            let height: CGFloat = isQuoted ? 186 : 216
            let width = min(max(height * ratio, 174), isQuoted ? 248 : 284)
            Color.black
                .frame(width: width, height: height)
        } else {
            // Standard landscape video (16:9 etc.): fit strictly inside container width with natural aspect ratio
            let displayRatio = min(max(ratio, 1.45), 2.0)
            Color.black
                .aspectRatio(displayRatio, contentMode: .fit)
        }
    }

    var body: some View {
        sizedSurfacePlaceholder
            .overlay {
                ZStack {
                    if isActive, let player {
                        InlinePlayerSurfaceView(player: player, videoGravity: .resizeAspect)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    showControls.toggle()
                                }
                                if showControls && isPlaying {
                                    scheduleControlsHide()
                                }
                            }

                        if isBuffering && errorMessage == nil {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.1)
                                .padding(14)
                                .background(.black.opacity(0.45), in: Circle())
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
                        }
                    } else {
                        posterOverlay
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .allowsHitTesting(false)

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

    private func startPlayback(resetCandidates: Bool) {
        InlineVideoPlaybackManager.configureAudioSession()
        manager.activate(playbackId)
        errorMessage = nil
        showControls = true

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

        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = isMuted
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer
        isBuffering = true
        isPlaying = true

        statusObservation = item.observe(\.status, options: [.new]) { observedItem, _ in
            Task { @MainActor in
                switch observedItem.status {
                case .readyToPlay:
                    let dur = observedItem.duration.seconds
                    if dur.isFinite && dur > 0 {
                        duration = dur
                    }
                    isBuffering = false
                    newPlayer.playImmediately(atRate: playbackRate)
                    scheduleControlsHide()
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
                    isBuffering = false
                    isPlaying = true
                case .waitingToPlayAtSpecifiedRate:
                    isBuffering = true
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
                isPlaying = false
                showControls = true
                hideControlsTask?.cancel()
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
            isBuffering = true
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
                isBuffering = false
                isPlaying = false
                errorMessage = "视频加载失败，可点击重试"
            }
            return
        }
        isBuffering = false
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
            scheduleControlsHide()
        }
    }

    private func stopPlayback() {
        cleanupPlayer()
        manager.deactivate(playbackId)
    }

    private func cleanupPlayer() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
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
