import UIKit
import VisionKit

/// Single-subject VisionKit fallback for images where Vision reported no
/// foreground instances.
///
/// VisionKit does not expose subject masks directly, so this attaches an
/// `ImageAnalysisInteraction` to a detached analysis, waits for it to publish
/// its subjects, and reads the alpha channel of the single-subject cut-out.
/// Best effort by nature: returns `nil` when nothing is found within the
/// timeout, and the segmenter then falls back to the full-image mask.
@MainActor
enum SubjectVisionKitFallback {

    /// Polls after analysis. 24 × 125 ms keeps the fallback under ~3 s instead
    /// of the old 12 s blocking poll.
    private static let maxPolls = 24
    private static let pollInterval = Duration.milliseconds(125)

    static func mask(from image: UIImage, width: Int, height: Int) async -> [UInt8]? {
        let interaction = ImageAnalysisInteraction()
        interaction.preferredInteractionTypes = .imageSubject

        let analyzer = ImageAnalyzer()
        guard let analysis = try? await analyzer.analyze(
            image,
            configuration: ImageAnalyzer.Configuration([])
        ) else { return nil }
        interaction.analysis = analysis

        for _ in 0..<maxPolls {
            if Task.isCancelled { return nil }

            let subjects = await interaction.subjects
            if let subject = subjects.min(by: { $0.bounds.minX < $1.bounds.minX }) {
                guard let cutout = try? await interaction.image(for: Set([subject])),
                      let cgImage = cutout.upNormalized()?.cgImage ?? cutout.cgImage else {
                    return nil
                }
                let alpha = MaskRenderer.alphaBytes(from: cgImage, width: width, height: height)
                return alpha.contains(where: { $0 > 0 }) ? alpha : nil
            }

            try? await Task.sleep(for: pollInterval)
        }
        return nil
    }
}
