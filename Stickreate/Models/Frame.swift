import UIKit

/// Straight-alpha 8-bit RGBA pixels for one sRGB frame.
///
/// The video reader produces this payload directly, so the animated encoder can
/// hand it to `WebPPictureImportRGBA` without a second colour conversion. Alpha
/// must be straight (non-premultiplied), which is what libwebp expects; video
/// frames are opaque, so for them straight and premultiplied are identical.
struct FrameRGBA {
    let width: Int
    let height: Int
    let bytes: Data

    var bytesPerRow: Int { width * 4 }
}

/// One animation frame and how long it stays on screen.
///
/// `rgba` is an optional zero-copy pixel payload: `image` is built from the same
/// `Data`, so carrying both costs one buffer, not two.
struct Frame: @unchecked Sendable {
    let image: UIImage
    let duration: TimeInterval
    let rgba: FrameRGBA?

    init(image: UIImage, duration: TimeInterval) {
        self.image = image
        self.duration = duration
        self.rgba = nil
    }

    /// Builds an upright image and keeps the straight-RGBA payload for the
    /// encoder. Returns nil when the byte count doesn't match the dimensions.
    init?(rgba: FrameRGBA, duration: TimeInterval) {
        guard rgba.width > 0, rgba.height > 0,
              rgba.bytes.count == rgba.bytesPerRow * rgba.height,
              let provider = CGDataProvider(data: rgba.bytes as CFData),
              let cgImage = CGImage(
                width: rgba.width,
                height: rgba.height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: rgba.bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.last.rawValue
                        | CGBitmapInfo.byteOrder32Big.rawValue
                ),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }
        self.image = UIImage(cgImage: cgImage)
        self.duration = duration
        self.rgba = rgba
    }
}
