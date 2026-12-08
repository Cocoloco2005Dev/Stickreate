import UIKit
import Accelerate
import libwebp

/// Thin Swift wrapper over libwebp's native animated encoder
/// (`WebPAnimEncoder` from `webp/mux.h`).
///
/// Unlike `SDImageWebPCoder.encodedData(with:frames:...)` — which encodes every
/// frame as an independent static WebP and muxes them, with no inter-frame
/// compression — `WebPAnimEncoder` reuses the previous canvas, so identical
/// regions are stored as small frame deltas. That is both faster and smaller.
///
/// Frames are added incrementally by `Writer`, which lets the caller stream
/// frames from an `AVAssetReader` instead of holding the whole clip in memory.
///
/// Notes:
/// - `kmin`/`kmax` live on `WebPAnimEncoderOptions`, NOT on `WebPConfig`.
/// - `minimize_size = true` implicitly disables key-frame insertion, so
///   `keyframeInterval` is a no-op unless `minimizeSize` is false.
/// - `Frame.rgba` is imported directly (straight RGBA, no vImage pass); images
///   without a payload are converted through vImage exactly once.
enum WebPAnimationEncoder {

    struct Options {
        /// libwebp lossy quality, 0...100 (100 = best/largest).
        var quality: Float = 25
        /// Quality/speed trade-off, 0...6 (6 = slowest/best). The animated
        /// encoder already exploits inter-frame redundancy, so a low method is
        /// the biggest speed lever.
        var method: Int = 1
        /// Minimum distance between key frames (`WebPAnimEncoderOptions.kmin`).
        var keyframeInterval: Int = 10
        /// 0 = loop forever.
        var loopCount: Int = 0
        /// Try both dispose methods / lossless candidates to shave bytes (slower).
        var minimizeSize: Bool = false
        /// 0 = single-threaded; 1 lets libwebp use worker threads.
        var threadLevel: Int = 1

        init(
            quality: Float = 25,
            method: Int = 1,
            keyframeInterval: Int = 10,
            loopCount: Int = 0,
            minimizeSize: Bool = false,
            threadLevel: Int = 1
        ) {
            self.quality = quality
            self.method = method
            self.keyframeInterval = keyframeInterval
            self.loopCount = loopCount
            self.minimizeSize = minimizeSize
            self.threadLevel = threadLevel
        }
    }

    /// Incremental encoder. Add one frame per call, then `finish()`.
    /// Not thread-safe: drive it from one thread at a time.
    final class Writer {
        private let encoder: OpaquePointer
        private let width: Int32
        private let height: Int32
        private var config = WebPConfig()
        private var format: vImage_CGImageFormat?
        private var timestamp: Int32 = 0
        private var finished = false

        init?(width: Int, height: Int, options: Options) {
            guard width >= 1, height >= 1,
                  width <= 16383, height <= 16383 else { return nil }
            #if DEBUG
            WebPAnimationEncoder.runOrientationCheckOnce()
            #endif

            var encOptions = WebPAnimEncoderOptions()
            guard WebPAnimEncoderOptionsInit(&encOptions) != 0 else { return nil }
            encOptions.anim_params.loop_count = Int32(options.loopCount)
            // 0x00000000 = transparent canvas background; the default is opaque white.
            encOptions.anim_params.bgcolor = 0
            encOptions.minimize_size = options.minimizeSize ? 1 : 0
            encOptions.allow_mixed = 0
            encOptions.verbose = 0
            let kmin = Int32(max(0, options.keyframeInterval))
            encOptions.kmin = kmin
            // libwebp sanitizes these (kmin_lower_bound = kmax/2 + 1, window ≤ 30).
            encOptions.kmax = kmin > 0 ? kmin * 2 : 0

            guard let encoder = WebPAnimEncoderNew(Int32(width), Int32(height), &encOptions) else {
                return nil
            }

            var config = WebPConfig()
            guard WebPConfigInit(&config) != 0 else {
                WebPAnimEncoderDelete(encoder)
                return nil
            }
            config.lossless = 0
            config.quality = min(max(options.quality, 0), 100)
            config.method = Int32(min(max(options.method, 0), 6))
            // Tie alpha quality to the quality ladder: stickers are mostly alpha.
            config.alpha_quality = Int32(config.quality)
            config.thread_level = Int32(max(0, options.threadLevel))
            guard WebPValidateConfig(&config) != 0 else {
                WebPAnimEncoderDelete(encoder)
                return nil
            }

            self.encoder = encoder
            self.width = Int32(width)
            self.height = Int32(height)
            self.config = config
            self.format = Self.makeFormat()
        }

        deinit {
            WebPAnimEncoderDelete(encoder)
        }

        /// Adds one frame. `durationMs` must be positive. Returns false on any
        /// libwebp failure or a frame whose size doesn't match the writer.
        func add(_ frame: Frame, durationMs: Int) -> Bool {
            guard !finished, durationMs > 0 else { return false }

            var added = false
            autoreleasepool {
                var picture = WebPPicture()
                guard WebPPictureInit(&picture) != 0 else { return }
                defer { WebPPictureFree(&picture) }
                picture.width = width
                picture.height = height

                if let rgba = frame.rgba,
                   rgba.width == Int(width),
                   rgba.height == Int(height),
                   rgba.bytesPerRow == Int(width) * 4 {
                    added = rgba.bytes.withUnsafeBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return false }
                        return WebPPictureImportRGBA(
                            &picture,
                            base.assumingMemoryBound(to: UInt8.self),
                            Int32(rgba.bytesPerRow)
                        ) != 0
                    }
                } else {
                    added = importImage(frame.image, into: &picture)
                }
                guard added else { return }
                guard WebPAnimEncoderAdd(encoder, &picture, timestamp, &config) != 0 else {
                    added = false
                    return
                }
            }
            guard added else { return false }
            timestamp += Int32(durationMs)
            return true
        }

        /// Signals the final timestamp and assembles the payload. Safe to call
        /// once; returns nil on failure.
        func finish() -> Data? {
            guard !finished else { return nil }
            finished = true
            guard WebPAnimEncoderAdd(encoder, nil, timestamp, nil) != 0 else { return nil }

            var webpData = WebPData()
            // Safe to clear on the error path too; this also frees any partial buffer.
            defer { WebPDataClear(&webpData) }
            guard WebPAnimEncoderAssemble(encoder, &webpData) != 0 else { return nil }
            guard let bytes = webpData.bytes, webpData.size > 0 else { return nil }
            return Data(bytes: bytes, count: webpData.size)
        }

        // MARK: - Image conversion

        /// sRGB, 8-bit, premultiplied RGBA. `vImageBuffer_InitWithCGImage`
        /// converts the image into this format before it is unpremultiplied.
        private static func makeFormat() -> vImage_CGImageFormat? {
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                        | CGBitmapInfo.byteOrder32Big.rawValue
                ),
                renderingIntent: .defaultIntent
            )
        }

        /// vImage fills a buffer whose `data` is defined as the TOP-LEFT pixel,
        /// so the result is top-left row-major — exactly what
        /// `WebPPictureImportRGBA` expects. The unpremultiply is required because
        /// libwebp wants straight alpha.
        private func importImage(_ image: UIImage, into picture: inout WebPPicture) -> Bool {
            guard var format = format,
                  let cgImage = image.cgImage ?? image.upNormalized()?.cgImage else {
                return false
            }
            var buffer = vImage_Buffer()
            defer { buffer.free() }
            guard vImageBuffer_InitWithCGImage(
                &buffer, &format, nil, cgImage, vImage_Flags(kvImageNoFlags)
            ) == kvImageNoError else {
                return false
            }
            guard vImageUnpremultiplyData_RGBA8888(
                &buffer, &buffer, vImage_Flags(kvImageNoFlags)
            ) == kvImageNoError else {
                return false
            }
            guard let pixels = buffer.data?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            return WebPPictureImportRGBA(&picture, pixels, Int32(buffer.rowBytes)) != 0
        }
    }

    #if DEBUG
    /// Runs the row-order self-check once per process.
    private static let didCheckRGBAOrientation: Bool = {
        assertRGBAIsTopLeft()
        return true
    }()

    /// The DEBUG self-check is triggered by the first `Writer` in the process.
    static func runOrientationCheckOnce() {
        _ = didCheckRGBAOrientation
    }

    /// Sanity check that the RGBA fill path produces a TOP-LEFT row-major buffer:
    /// a UIKit-rendered red-top / blue-bottom pattern must have red in the first
    /// row of the buffer (row 0), which is what `WebPPictureImportRGBA` expects.
    private static func assertRGBAIsTopLeft() {
        let side = 4
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1
        rendererFormat.opaque = true
        let pattern = UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side),
            format: rendererFormat
        ).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
            context.cgContext.setFillColor(UIColor.blue.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: side / 2, width: side, height: side / 2))
        }
        guard let cgImage = pattern.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let maybeFormat: vImage_CGImageFormat? = vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            colorSpace: colorSpace,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            renderingIntent: .defaultIntent
        )
        guard var format = maybeFormat else { return }

        var buffer = vImage_Buffer()
        defer { buffer.free() }
        guard vImageBuffer_InitWithCGImage(
            &buffer, &format, nil, cgImage, vImage_Flags(kvImageNoFlags)
        ) == kvImageNoError,
        let data = buffer.data?.assumingMemoryBound(to: UInt8.self) else { return }

        // Premultiplied RGBA with alpha 255, so the components are the raw colors.
        assert(
            data[0] > 180 && data[1] < 80 && data[2] < 80,
            "WebPAnimationEncoder RGBA buffer row 0 must be the image TOP row (expected red)"
        )
    }
    #endif
}
