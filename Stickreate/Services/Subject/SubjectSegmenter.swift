import Foundation
import UIKit
import Vision
import CoreImage
import CoreVideo

/// Analysis failure. Distinguish this from "no subject found": callers can
/// retry on an error, while `.noSubjects` is a valid full-image model.
public struct SubjectAnalysisError: LocalizedError {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Runs subject segmentation once and returns the editable mask model.
///
/// The ladder is explicit: Apple Vision foreground instances, then a single
/// VisionKit subject, then a full-image mask for the manual tools. Vision only
/// runs on a canonical upright image bounded to `maxDimension` pixels, so the
/// mask grid never hits source resolution. A real analysis failure throws; an
/// empty result returns a full-image model with `outcome == .noSubjects`.
public enum SubjectSegmenter {

    /// Longest grid side handed to Vision and stored in the model.
    public static let defaultMaxDimension = 1024

    private static let context = CIContext()

    // MARK: - Public API

    /// Analyzes `image` and returns a model that keeps every detected subject.
    /// - Parameters:
    ///   - image: the photo or video frame to segment.
    ///   - maxDimension: longest side of the segmentation grid (default 1024).
    public static func analyze(
        _ image: UIImage,
        maxDimension: Int = SubjectSegmenter.defaultMaxDimension
    ) async throws -> SubjectMaskModel {
        let canonical = canonicalImage(image, maxDimension: maxDimension)
        guard let cgImage = canonical.cgImage else {
            throw SubjectAnalysisError(message: "Couldn't read this image.")
        }
        return try await analyze(canonical: canonical, cgImage: cgImage)
    }

    /// CGImage entry point. The image is treated as already upright.
    public static func analyze(
        cgImage: CGImage,
        maxDimension: Int = SubjectSegmenter.defaultMaxDimension
    ) async throws -> SubjectMaskModel {
        let image = UIImage(cgImage: cgImage)
        let canonical = canonicalImage(image, maxDimension: maxDimension)
        guard let bounded = canonical.cgImage else {
            throw SubjectAnalysisError(message: "Couldn't read this image.")
        }
        return try await analyze(canonical: canonical, cgImage: bounded)
    }

    // MARK: - Ladder

    private static func analyze(canonical: UIImage, cgImage: CGImage) async throws -> SubjectMaskModel {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw SubjectAnalysisError(message: "Couldn't read this image.")
        }

        // 1) Vision foreground instances, off the main actor.
        var visionError: Error?
        let instances: [Int: [UInt8]]
        do {
            instances = try await instanceMasks(from: cgImage)
        } catch {
            instances = [:]
            visionError = error
        }

        if !instances.isEmpty {
            return SubjectMaskModel(
                sourceImage: cgImage,
                width: width,
                height: height,
                instanceMasks: instances,
                selected: Set(instances.keys),
                source: .visionInstances,
                outcome: .subjects
            )
        }

        // 2) VisionKit single-subject fallback.
        if let mask = await SubjectVisionKitFallback.mask(from: canonical, width: width, height: height),
           mask.contains(where: { $0 > 0 }) {
            return SubjectMaskModel(
                sourceImage: cgImage,
                width: width,
                height: height,
                instanceMasks: [1: mask],
                selected: [1],
                source: .visionKitSubject,
                outcome: .subjects
            )
        }

        // 3) Nothing found. Surface a real error, otherwise hand the user the
        //    full image so the manual tools still work.
        if let visionError {
            throw SubjectAnalysisError(message: visionError.localizedDescription)
        }
        return .fullImage(sourceImage: cgImage, width: width, height: height)
    }

    // MARK: - Canonical image

    /// Upright image whose longest side is at most `maxDimension` pixels.
    private static func canonicalImage(_ image: UIImage, maxDimension: Int) -> UIImage {
        let upright = image.upNormalized() ?? image
        let bounded = upright.scaled(toMaxDimension: CGFloat(max(1, maxDimension)))
        guard bounded.cgImage == nil else { return bounded }

        // Rare: an image without a CGImage backing. Redraw it once so the
        // caller always gets pixels.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let pixelSize = CGSize(
            width: max(1, bounded.size.width * bounded.scale),
            height: max(1, bounded.size.height * bounded.scale)
        )
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { _ in
            bounded.draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }

    // MARK: - Vision

    private static func instanceMasks(from cgImage: CGImage) async throws -> [Int: [UInt8]] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Int: [UInt8]], Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try visionInstanceMasks(from: cgImage))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func visionInstanceMasks(from cgImage: CGImage) throws -> [Int: [UInt8]] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observation = request.results?.first else { return [:] }
        let ids = observation.allInstances
        guard !ids.isEmpty else { return [:] }

        let width = cgImage.width
        let height = cgImage.height
        var masks: [Int: [UInt8]] = [:]
        for id in ids {
            guard let buffer = try? observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: id),
                from: handler
            ), let maskImage = maskCGImage(from: buffer) else { continue }

            let bytes = MaskRenderer.grayBytes(from: maskImage, width: width, height: height)
            if bytes.contains(where: { $0 > 0 }) {
                masks[id] = bytes
            }
        }
        return masks
    }

    /// Vision's single-channel mask buffer as a grayscale `CGImage`.
    private static func maskCGImage(from buffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        if CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
           let base = CVPixelBufferGetBaseAddress(buffer) {
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            // Copy out of the buffer so the image never points at locked memory.
            let data = Data(bytes: base, count: bytesPerRow * height)
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }

        let image = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(
            image,
            from: image.extent,
            format: .L8,
            colorSpace: CGColorSpaceCreateDeviceGray()
        )
    }
}
