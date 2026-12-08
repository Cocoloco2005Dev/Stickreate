import AVFoundation
import CoreGraphics
import SDWebImage
import SDWebImageWebPCoder
import UIKit

/// Decodes the sticker artwork for the MP4 exporter and draws one frame at a
/// time. Animated WebP/GIF frames come from SDWebImage's provider, which decodes
/// lazily; the exporter never keeps the whole frame array.
final class SoundMP4Media {
    let pixelWidth: Int
    let pixelHeight: Int
    let isAnimated: Bool

    private let still: CGImage?
    private let provider: SDAnimatedImageProvider?
    private let schedule: SoundFrameSchedule

    init(data: Data) throws {
        let image: UIImage?
        if WebPFormat.isWebP(data) {
            image = SDImageWebPCoder.shared.decodedImage(with: data, options: nil)
        } else {
            image = SDAnimatedImage(data: data) ?? UIImage(data: data)
        }
        guard let image else { throw SoundExportError.cannotExport }

        if let animated = image as? SDAnimatedImageProvider,
           animated.animatedImageFrameCount > 1 {
            provider = animated
            isAnimated = true
            let durations = (0..<animated.animatedImageFrameCount).map { index in
                animated.animatedImageDuration(at: index)
            }
            schedule = SoundFrameSchedule.sanitized(durations)
            let first = animated.animatedImageFrame(at: 0) ?? image
            still = nil
            pixelWidth = Self.pixelWidth(of: first)
            pixelHeight = Self.pixelHeight(of: first)
        } else {
            provider = nil
            isAnimated = false
            schedule = .still
            still = image.cgImage ?? Self.cgImage(from: image)
            pixelWidth = Self.pixelWidth(of: image)
            pixelHeight = Self.pixelHeight(of: image)
        }
    }

    private static func cgImage(from image: UIImage) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(
            width: max(1, image.size.width),
            height: max(1, image.size.height)
        )
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    private static func pixelWidth(of image: UIImage) -> Int {
        if let cgImage = image.cgImage { return cgImage.width }
        return max(1, Int((image.size.width * image.scale).rounded()))
    }

    private static func pixelHeight(of image: UIImage) -> Int {
        if let cgImage = image.cgImage { return cgImage.height }
        return max(1, Int((image.size.height * image.scale).rounded()))
    }

    /// Composites one frame over the matte into a BGRA pixel buffer.
    func render(
        into pixelBuffer: CVPixelBuffer,
        side: Int,
        time: TimeInterval,
        matte: SoundMatte
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return }

        context.setFillColor(matte.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))

        let image: CGImage?
        if let provider {
            // SDAnimatedImageProvider takes a UInt frame index.
            let frame = UInt(schedule.frameIndex(at: time))
            image = provider.animatedImageFrame(at: frame)?.cgImage
        } else {
            image = still
        }
        guard let image else { return }

        let rect = SoundMP4Dimensions.aspectFitRect(
            source: CGSize(width: CGFloat(image.width), height: CGFloat(image.height)),
            side: width
        )
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }
}
