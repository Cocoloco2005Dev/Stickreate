import Foundation
import CoreGraphics

/// Pure Core Graphics helpers that turn a mask grid into images.
///
/// Segmentation runs at a bounded resolution (≤1024 px) but stickers composite
/// at 512 px, so the mask is bilinearly upscaled and its value remapped through
/// a `smoothstep` between `edgeLow` and `edgeHigh`. That produces a soft edge
/// without the 0.5 threshold plus erosion the old pipeline used.
///
/// No Vision or UIKit here, so the math is unit-testable.
enum MaskRenderer {

    /// Lower and upper edge of the soft alpha transition, as a fraction of the
    /// full mask value.
    static let edgeLow = 0.35
    static let edgeHigh = 0.65

    /// Classic smoothstep, clamped to `0...1`.
    static func smoothstep(_ value: Double) -> Double {
        smoothstep(value, edge0: edgeLow, edge1: edgeHigh)
    }

    static func smoothstep(_ value: Double, edge0: Double, edge1: Double) -> Double {
        guard edge1 > edge0 else { return value >= edge1 ? 1 : 0 }
        let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Bilinear upscale of a grid to `outputWidth` × `outputHeight`, with every
    /// sampled value remapped through `smoothstep`.
    static func upscale(
        _ bytes: [UInt8],
        width: Int,
        height: Int,
        outputWidth: Int,
        outputHeight: Int
    ) -> [UInt8] {
        guard width > 0, height > 0, outputWidth > 0, outputHeight > 0,
              bytes.count >= width * height else { return [] }

        var out = [UInt8](repeating: 0, count: outputWidth * outputHeight)
        let scaleX = Double(width) / Double(outputWidth)
        let scaleY = Double(height) / Double(outputHeight)

        for y in 0..<outputHeight {
            let sourceY = (Double(y) + 0.5) * scaleY - 0.5
            let baseY = Int(sourceY.rounded(.down))
            let ty = sourceY - Double(baseY)
            let row0 = min(max(baseY, 0), height - 1)
            let row1 = min(max(baseY + 1, 0), height - 1)

            for x in 0..<outputWidth {
                let sourceX = (Double(x) + 0.5) * scaleX - 0.5
                let baseX = Int(sourceX.rounded(.down))
                let tx = sourceX - Double(baseX)
                let column0 = min(max(baseX, 0), width - 1)
                let column1 = min(max(baseX + 1, 0), width - 1)

                let v00 = Double(bytes[row0 * width + column0])
                let v10 = Double(bytes[row0 * width + column1])
                let v01 = Double(bytes[row1 * width + column0])
                let v11 = Double(bytes[row1 * width + column1])

                let top = v00 + (v10 - v00) * tx
                let bottom = v01 + (v11 - v01) * tx
                let value = (top + (bottom - top) * ty) / 255.0
                let eased = smoothstep(value)
                out[y * outputWidth + x] = UInt8((eased * 255.0).rounded())
            }
        }
        return out
    }

    /// Single-channel mask image at `output`.
    static func maskImage(
        bytes: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        output: CGSize
    ) -> CGImage? {
        let width = max(1, Int(output.width.rounded()))
        let height = max(1, Int(output.height.rounded()))
        let scaled = upscale(
            bytes,
            width: gridWidth,
            height: gridHeight,
            outputWidth: width,
            outputHeight: height
        )
        guard scaled.count == width * height else { return nil }
        return grayImage(bytes: scaled, width: width, height: height)
    }

    /// Source composited through the mask at `output`, with the mask as alpha.
    /// The source is aspect-fit and centred on a transparent canvas, so
    /// non-square photos keep their proportions on a 512 × 512 sticker.
    ///
    /// Both RGB and alpha are multiplied by the mask, which is exactly a
    /// premultiplied blend over a transparent background.
    static func composite(
        source: CGImage,
        maskBytes: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        output: CGSize
    ) -> CGImage? {
        let width = max(1, Int(output.width.rounded()))
        let height = max(1, Int(output.height.rounded()))
        guard gridWidth > 0, gridHeight > 0,
              source.width > 0, source.height > 0 else { return nil }

        // Aspect-fit rect, integral so the drawn source and the mask align.
        let sourceAspect = CGFloat(source.width) / CGFloat(source.height)
        let outputAspect = CGFloat(width) / CGFloat(height)
        let fittedWidth: Int
        let fittedHeight: Int
        if sourceAspect > outputAspect {
            fittedWidth = width
            fittedHeight = max(1, Int((CGFloat(width) / sourceAspect).rounded()))
        } else {
            fittedHeight = height
            fittedWidth = max(1, Int((CGFloat(height) * sourceAspect).rounded()))
        }
        let originX = (width - fittedWidth) / 2
        let originY = (height - fittedHeight) / 2
        let drawRect = CGRect(
            x: CGFloat(originX),
            y: CGFloat(originY),
            width: CGFloat(fittedWidth),
            height: CGFloat(fittedHeight)
        )

        let fittedMask = upscale(
            maskBytes,
            width: gridWidth,
            height: gridHeight,
            outputWidth: fittedWidth,
            outputHeight: fittedHeight
        )
        guard fittedMask.count == fittedWidth * fittedHeight else { return nil }

        var mask = [UInt8](repeating: 0, count: width * height)
        for row in 0..<fittedHeight {
            let destination = (originY + row) * width + originX
            let sourceRow = row * fittedWidth
            mask.replaceSubrange(
                destination..<(destination + fittedWidth),
                with: fittedMask[sourceRow..<(sourceRow + fittedWidth)]
            )
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: drawRect)
            return true
        }
        guard drawn else { return nil }

        for index in 0..<(width * height) {
            let factor = UInt32(mask[index])
            let base = index * 4
            for channel in 0..<4 {
                let value = UInt32(pixels[base + channel])
                pixels[base + channel] = UInt8((value * factor + 127) / 255)
            }
        }
        return colorImage(bytes: pixels, width: width, height: height)
    }

    /// Draws a grayscale image into a top-left row-major grid of `width` ×
    /// `height` bytes. Used for Vision's single-channel instance masks.
    static func grayBytes(from image: CGImage, width: Int, height: Int) -> [UInt8] {
        let pixelWidth = max(1, width)
        let pixelHeight = max(1, height)
        var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: pixelWidth,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            return true
        }
        return drawn ? bytes : []
    }

    /// Draws an image's alpha channel into a top-left row-major grid of
    /// `width` × `height` bytes. Used for VisionKit cut-outs, where the alpha
    /// channel is the subject mask.
    static func alphaBytes(from image: CGImage, width: Int, height: Int) -> [UInt8] {
        let pixelWidth = max(1, width)
        let pixelHeight = max(1, height)
        let bytesPerRow = pixelWidth * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * pixelHeight)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            return true
        }
        guard drawn else { return [] }

        var alpha = [UInt8](repeating: 0, count: pixelWidth * pixelHeight)
        for index in 0..<alpha.count {
            alpha[index] = pixels[index * 4 + 3]
        }
        return alpha
    }

    static func grayImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height,
              let provider = CGDataProvider(data: Data(bytes.prefix(width * height)) as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func colorImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4,
              let provider = CGDataProvider(data: Data(bytes.prefix(width * height * 4)) as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
