import SwiftUI
import UIKit
import AVFoundation

/// A continuous strip of equal-width thumbnails. Cells that haven't loaded yet
/// show a neutral placeholder so the layout never jumps. Content layer, opaque.
struct FilmstripView: View {
    let thumbnails: [UIImage?]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(thumbnails.indices, id: \.self) { index in
                cell(thumbnails[index])
            }
        }
        .accessibilityHidden(true)
    }

    private func cell(_ image: UIImage?) -> some View {
        Color(uiColor: .secondarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
    }
}

/// Loads the filmstrip thumbnails once, with a single `AVAssetImageGenerator`
/// reading the draft's shared asset. Nothing is regenerated while the user drags.
@MainActor
@Observable
final class FilmstripLoader {
    private(set) var thumbnails: [UIImage?]

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let count: Int

    init(count: Int = 12) {
        self.count = count
        self.thumbnails = Array(repeating: nil, count: count)
    }

    /// Starts the one-time load. A second call is ignored.
    func load(draft: VideoDraft) {
        guard task == nil else { return }
        let count = count
        let duration = draft.duration
        let asset = draft.asset

        task = Task.detached(priority: .utility) { [weak self] in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 240, height: 240)
            // Loose tolerance: a nearby keyframe is fine for a thumbnail and
            // much cheaper to decode.
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance

            for index in 0..<count {
                if Task.isCancelled { return }
                let seconds = duration * (Double(index) + 0.5) / Double(count)
                let time = CMTime(seconds: seconds, preferredTimescale: 600)

                var image: UIImage?
                if let result = try? await generator.image(at: time) {
                    image = UIImage(cgImage: result.image)
                } else {
                    image = try? await FrameExtractor.thumbnail(from: draft, at: seconds)
                }
                guard let image else { continue }
                await self?.set(image, at: index)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func set(_ image: UIImage, at index: Int) {
        guard thumbnails.indices.contains(index) else { return }
        thumbnails[index] = image
    }
}
