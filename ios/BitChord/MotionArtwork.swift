import AVFoundation
import SwiftUI
import UIKit

struct MotionArtwork: View {
    let url: URL
    let playing: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?

    private var shouldPlay: Bool { playing && scenePhase == .active }

    var body: some View {
        Group {
            if let player { MotionLayer(player: player) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            releasePlayer()
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration), duration.seconds.isFinite,
                  (0.5...30).contains(duration.seconds),
                  let video = try? await asset.loadTracks(withMediaType: .video), !video.isEmpty,
                  !Task.isCancelled else { return }
            let next = AVQueuePlayer()
            next.isMuted = true
            next.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: next, templateItem: AVPlayerItem(asset: asset))
            player = next
            if shouldPlay { next.play() }
        }
        .onChange(of: shouldPlay, initial: true) { _, active in
            if active { player?.play() } else { player?.pause() }
        }
        .onDisappear { releasePlayer() }
    }

    private func releasePlayer() {
        player?.pause()
        looper?.disableLooping()
        player?.removeAllItems()
        looper = nil
        player = nil
    }
}

private struct MotionLayer: UIViewRepresentable {
    let player: AVQueuePlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.playerLayer.player = player
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.playerLayer.player = nil }
}
