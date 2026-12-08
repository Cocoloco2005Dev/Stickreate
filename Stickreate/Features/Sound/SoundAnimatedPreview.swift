import SwiftUI
import UIKit
import SDWebImage
import SDWebImageWebPCoder

/// Animated WebP preview for the sound editor. Content layer: opaque,
/// interaction disabled. Playback is driven by the parent so the animation and
/// the audio start and stop together.
struct SoundAnimatedPreview: UIViewRepresentable {
    let data: Data?
    let fallback: UIImage?
    let isAnimating: Bool
    /// Bumped by the parent on every audio loop; forces the animation back to
    /// its first frame so the two stay visually in sync.
    let loopToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SDAnimatedImageView {
        let view = SoundPlaybackImageView(frame: .zero)
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.autoPlayAnimatedImage = false
        view.resetFrameIndexWhenStopped = true
        context.coordinator.applyImage(data: data, fallback: fallback, to: view)
        context.coordinator.apply(isAnimating: isAnimating, token: loopToken, to: view)
        return view
    }

    func updateUIView(_ uiView: SDAnimatedImageView, context: Context) {
        context.coordinator.applyImage(data: data, fallback: fallback, to: uiView)
        context.coordinator.apply(isAnimating: isAnimating, token: loopToken, to: uiView)
    }

    final class Coordinator {
        private var loadedData: Data?
        private var hasLoadedImage = false
        private var lastToken = 0

        func applyImage(data: Data?, fallback: UIImage?, to view: SDAnimatedImageView) {
            guard !hasLoadedImage || data != loadedData else { return }
            hasLoadedImage = true
            loadedData = data
            if let data,
               let image = SDImageWebPCoder.shared.decodedImage(with: data, options: nil) {
                view.image = image
            } else {
                view.image = fallback
            }
        }

        func apply(isAnimating: Bool, token: Int, to view: SDAnimatedImageView) {
            let shouldRestart = token != lastToken
            lastToken = token
            (view as? SoundPlaybackImageView)?.wantsPlayback = isAnimating

            if shouldRestart {
                view.stopAnimating()
            }
            if isAnimating {
                view.playbackRate = 1
                view.startAnimating()
            } else {
                view.stopAnimating()
                view.playbackRate = 0
            }
        }
    }
}

/// Restarts its display link when it re-enters a window, so the first play
/// after a pause actually animates.
private final class SoundPlaybackImageView: SDAnimatedImageView {
    var wantsPlayback = true

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if wantsPlayback {
            startAnimating()
        } else {
            stopAnimating()
        }
    }
}
