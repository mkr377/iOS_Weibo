import SwiftUI
import AVKit

struct VideoPlayerSheetView: View {
    let media: FeedMedia
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeSettings.self) private var theme

    @State private var player: AVPlayer?
    @State private var playbackRate: Float = 1.0
    @State private var isBoosting = false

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
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在准备播放…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            VStack {
                HStack {
                    Button {
                        player?.pause()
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
            configureAudioSession()
            guard let rawUrl = media.resolvedPlaybackUrl, let url = URL(string: rawUrl) else { return }
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": [
                    "Referer": "https://weibo.com/",
                    "User-Agent": WeiboClient.desktopUserAgent
                ]
            ])
            let item = AVPlayerItem(asset: asset)
            let p = AVPlayer(playerItem: item)
            player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func formatRate(_ rate: Float) -> String {
        if rate.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(theme.backgroundAudio ? .playback : .ambient, mode: .moviePlayback)
        try? session.setActive(true)
    }
}
