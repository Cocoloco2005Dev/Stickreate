import UIKit
import SDWebImage
import SDWebImageWebPCoder

/// Encodes artwork into WhatsApp-compliant WebP.
///
/// Budgets (WhatsApp, iOS): static ≤ 100 KB, animated ≤ 500 KB (target 480 KB),
/// frames ≥ 8 ms, total animation ≤ 10 s, canvas exactly 512×512.
enum StickerEncoder {
    // MARK: - Static

    /// 512×512 static sticker. Must shrink quality until it fits 100 KB.
    static func staticSticker(from image: UIImage) -> Data? {
        guard let canvas = aspectFit(image, in: canvasSize) else { return nil }
        return encode(canvas, maxBytes: Limits.maxStaticBytes)
    }

    // MARK: - Animated policy

    /// Target budget for animated stickers. WhatsApp enforces a 500 KB hard cap;
    /// 480 KB leaves headroom while keeping frames.
    static let animatedByteBudget = 480 * 1024

    /// Fixed quality of the first (full-length) encode. The size model then
    /// predicts how many frames fit and the payload is re-encoded once.
    static let animatedProbeQuality: Float = 25

    /// Second quality step, only when the resized payload still overflows.
    static let animatedFallbackQuality: Float = 15

    /// Emergency quality for the very last attempt (no more frame drops).
    static let animatedEmergencyQuality: Float = 10

    /// libwebp compression method (0 = fastest … 6 = slowest). A low method is
    /// the biggest speed lever; inter-frame compression does the heavy lifting.
    private static let animatedMethod = 1

    /// Absolute frame floor. Preserving motion beats fitting a noisy clip.
    static let minAnimatedFrames = 8

    /// Predicted frame count that fits `budget`, given a payload of
    /// `encodedBytes` encoded at `currentCount` frames.
    ///
    /// Linear size model: bytes scale with frame count. Clamped to
    /// `minAnimatedFrames ... currentCount`; a non-positive budget (tests) or an
    /// already-fitting payload returns `currentCount` unchanged. Pure.
    static func fittedFrameCount(currentCount: Int, encodedBytes: Int, budget: Int) -> Int {
        guard currentCount > minAnimatedFrames,
              budget > 0,
              encodedBytes > budget else {
            return currentCount
        }
        let predicted = Int((Double(currentCount) * Double(budget) / Double(encodedBytes)).rounded(.down))
        return min(currentCount, max(minAnimatedFrames, predicted))
    }

    /// Evenly-spaced source indices for `count` output frames. `count` is always
    /// ≤ `sourceCount` here; ascending, unique. Pure.
    static func resampleIndices(sourceCount: Int, count: Int) -> [Int] {
        guard sourceCount > 0, count > 0 else { return [] }
        guard count < sourceCount else { return Array(0..<sourceCount) }
        let step = Double(sourceCount) / Double(count)
        return (0..<count).map { min(sourceCount - 1, Int(Double($0) * step)) }
    }

    /// Animated sticker from an in-memory frame set (GIFs, tests).
    ///
    /// Fewest-encodes size ladder: encode once at `animatedProbeQuality`, predict
    /// how many frames fit from the resulting byte count, re-encode once, then —
    /// only if it still overflows — step the quality down. Normally ≤ 3 encodes
    /// (4 in the pathological emergency path). Requires at least two frames.
    ///
    /// `onProgress` reports a monotonic `0...1` fraction and only a returned
    /// payload reports `1.0`; a failure never does.
    static func animatedSticker(
        from frames: [Frame],
        loopCount: Int = 0,
        targetDuration: TimeInterval? = nil,
        byteBudget: Int? = nil,
        onAttempt: ((Int, Int, Float, Int) -> Void)? = nil,
        onProgress: ((Double) -> Void)? = nil
    ) -> Data? {
        animatedSticker(
            from: ArrayFrameSource(frames: frames),
            loopCount: loopCount,
            targetDuration: targetDuration,
            byteBudget: byteBudget,
            onAttempt: onAttempt,
            onProgress: onProgress
        )
    }

    /// Streaming animated encode: frames are pulled from `source` one at a time,
    /// so the whole clip is never resident. The source is visited again for each
    /// encode pass, which is what makes the size ladder memory-flat.
    static func animatedSticker(
        from source: AnimationFrameSource,
        loopCount: Int = 0,
        targetDuration: TimeInterval? = nil,
        byteBudget: Int? = nil,
        onAttempt: ((Int, Int, Float, Int) -> Void)? = nil,
        onProgress: ((Double) -> Void)? = nil
    ) -> Data? {
        guard source.count >= 2 else { return nil }

        let started = CFAbsoluteTimeGetCurrent()
        let budget = min(max(byteBudget ?? animatedByteBudget, 0), Limits.maxAnimatedBytes)
        let totalSeconds = min(max(targetDuration ?? source.totalDuration, 0), Limits.maxAnimationDuration)
        let floorMs = Int((Limits.minFrameDuration * 1000).rounded())
        let maxByFloor = max(2, Int((totalSeconds * 1000).rounded()) / max(1, floorMs))
        let probeCount = min(source.count, maxByFloor)
        guard probeCount >= 2 else { return nil }

        let loop = max(0, loopCount)
        let plannedAttempts = 3
        var throttle = ProgressThrottle(minimumInterval: 1.0 / 12.0)

        func report(_ attempt: Int, _ fraction: Double) {
            let overall = min(0.999, (Double(attempt - 1) + min(max(fraction, 0), 1)) / Double(plannedAttempts))
            guard throttle.shouldReport(overall) else { return }
            onProgress?(overall)
        }

        func runAttempt(_ index: Int, frameCount: Int, quality: Float) -> Data? {
            let indices = resampleIndices(sourceCount: source.count, count: frameCount)
            let durations = milliseconds(
                source: source,
                indices: indices,
                targetDuration: targetDuration,
                resampled: frameCount < source.count
            )
            guard !indices.isEmpty, indices.count == durations.count else { return nil }
            let options = WebPAnimationEncoder.Options(
                quality: quality,
                method: animatedMethod,
                keyframeInterval: 10,
                loopCount: loop,
                minimizeSize: false,
                threadLevel: 1
            )
            guard let writer = WebPAnimationEncoder.Writer(
                width: Limits.canvas,
                height: Limits.canvas,
                options: options
            ) else { return nil }

            var cursor = 0
            let attemptStarted = CFAbsoluteTimeGetCurrent()
            do {
                try source.visit(indices: indices) { _, frame in
                    if Task.isCancelled { throw CancellationError() }
                    guard cursor < durations.count,
                          let canvas = canvasFrame(frame),
                          writer.add(canvas, durationMs: durations[cursor]) else {
                        throw EncodeFailure.failed
                    }
                    cursor += 1
                    report(index, Double(cursor) / Double(indices.count))
                }
            } catch {
                return nil
            }
            guard cursor == indices.count, let data = writer.finish() else { return nil }
            let fit = data.count <= budget
            Log.timing(
                .encode,
                "webp q=\(Int(quality)) frames=\(indices.count) bytes=\(data.count) fit=\(fit)",
                ms: (CFAbsoluteTimeGetCurrent() - attemptStarted) * 1000
            )
            onAttempt?(index, indices.count, quality, data.count)
            return data
        }

        func succeeded(_ data: Data, attempts: Int) -> Data {
            Log.timing(
                .encode,
                "webp WON attempts=\(attempts) bytes=\(data.count)",
                ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
            )
            onProgress?(1.0)
            return data
        }

        var attempts = 1
        var currentCount = probeCount
        guard var data = runAttempt(attempts, frameCount: currentCount, quality: animatedProbeQuality) else {
            return nil
        }
        if data.count <= budget {
            return succeeded(data, attempts: attempts)
        }

        // Re-encode once at the predicted frame count.
        let fitted = fittedFrameCount(
            currentCount: currentCount,
            encodedBytes: data.count,
            budget: budget
        )
        if fitted < currentCount, let second = runAttempt(attempts + 1, frameCount: fitted, quality: animatedProbeQuality) {
            attempts += 1
            currentCount = fitted
            data = second
            if data.count <= budget {
                return succeeded(data, attempts: attempts)
            }
        }

        // Still over: step quality down on the current frame set.
        attempts += 1
        guard let lower = runAttempt(attempts, frameCount: currentCount, quality: animatedFallbackQuality) else {
            return nil
        }
        data = lower
        if data.count <= budget {
            return succeeded(data, attempts: attempts)
        }

        // Last resort: smallest frame set at the lowest quality.
        let emergencyCount = max(2, min(currentCount, minAnimatedFrames))
        attempts += 1
        if let emergency = runAttempt(attempts, frameCount: emergencyCount, quality: animatedEmergencyQuality),
           emergency.count <= budget {
            return succeeded(emergency, attempts: attempts)
        }

        Log.info(
            .encode,
            "webp size ladder exhausted: \(source.count) frames, \(data.count) bytes over \(budget)"
        )
        // No `onProgress?(1.0)` here: a failed encode must never look finished.
        return nil
    }

    // MARK: - Tray & preview

    /// 96×96 PNG tray icon, ≤ 50 KB.
    static func trayIcon(from image: UIImage) -> Data? {
        let side = CGFloat(Limits.traySize)
        guard let canvas = aspectFit(image, in: CGSize(width: side, height: side)),
              let data = canvas.pngData() else { return nil }
        return data.count <= Limits.maxTrayBytes ? data : nil
    }

    /// Square PNG preview for the app UI.
    static func previewPNG(from image: UIImage, size: CGFloat) -> Data? {
        guard size > 0,
              let canvas = aspectFit(image, in: CGSize(width: size, height: size)) else { return nil }
        return canvas.pngData()
    }

    // MARK: - Encoding

    /// Tries `.encodeCompressionQuality` from 1.0 down to 0.3 in 0.05 steps,
    /// returning the first WebP that fits `maxBytes`.
    private static func encode(_ image: UIImage, maxBytes: Int) -> Data? {
        let started = CFAbsoluteTimeGetCurrent()
        for step in 0...14 {
            let quality = 1.0 - Double(step) * 0.05
            let data = autoreleasepool { () -> Data? in
                SDImageWebPCoder.shared.encodedData(
                    with: image,
                    format: .webP,
                    options: [.encodeCompressionQuality: quality]
                )
            }
            if let data, data.count <= maxBytes {
                Log.timing(
                    .encode,
                    "static webp q=\(quality) bytes=\(data.count)",
                    ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
                )
                return data
            }
        }
        Log.timing(
            .encode,
            "static webp failed (exhausted quality ladder)",
            ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
        )
        return nil
    }

    // MARK: - Alpha fit

    /// Padding (in pixels) added around the detected subject before cropping, so
    /// antialiased edges and drop shadows are never clipped.
    static let alphaMargin: CGFloat = 8

    /// Alpha at or below this counts as transparent. Raised from 8 to 16 so the
    /// soft near-transparent halo Vision leaves around a subject does not extend
    /// the fitted box (which would shrink the subject).
    private static let alphaThreshold: UInt8 = 16

    /// Bounding box of the non-transparent pixels, in top-left image coordinates
    /// (matching the pixel buffer, so it feeds `cgImage.cropping(to:)` directly).
    /// Returns `nil` when the image is fully opaque (nothing to fit) or fully
    /// transparent (no subject).
    static func alphaBounds(of image: UIImage) -> CGRect? {
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        // Draw into a known RGBA8 premultiplied buffer: its first row is the
        // image's TOP row (same orientation as the closed `assertRGBAIsTopLeft`
        // check in WebPAnimationEncoder), so the scan below is top-left.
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
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var minX = width, minY = height, maxX = -1, maxY = -1
        var sawOpaque = false
        var sawTransparent = false
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height {
                let row = y * bytesPerRow
                for x in 0..<width {
                    if buffer[row + x * 4 + 3] >= alphaThreshold {
                        sawOpaque = true
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    } else {
                        sawTransparent = true
                    }
                }
            }
        }
        guard sawOpaque, sawTransparent else { return nil }
        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )
    }

    /// Expands `rect` by `margin` (pixels) and clamps it to the image's bounds,
    /// so the padded crop can never ask for pixels outside the source.
    static func paddedCropRect(_ rect: CGRect, margin: CGFloat, in image: UIImage) -> CGRect {
        let oriented = image.upNormalized() ?? image
        let width = CGFloat(oriented.cgImage?.width ?? Int((image.size.width * image.scale).rounded()))
        let height = CGFloat(oriented.cgImage?.height ?? Int((image.size.height * image.scale).rounded()))
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let expanded = rect.insetBy(dx: -max(0, margin), dy: -max(0, margin))
        let clamped = expanded.intersection(imageBounds)
        return clamped.isNull ? imageBounds : clamped
    }

    /// Crops `image` to its (padded) alpha bounds when it has meaningful
    /// transparency, so a small cut-out subject fills the canvas; returns the
    /// image unchanged when it is opaque or fully transparent.
    static func alphaFitted(_ image: UIImage) -> UIImage {
        guard let bounds = alphaBounds(of: image) else { return image }
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return image }
        let crop = paddedCropRect(bounds, margin: alphaMargin, in: image).integral
        guard crop.width >= 1, crop.height >= 1,
              let cropped = cgImage.cropping(to: crop) else { return image }
        return UIImage(cgImage: cropped)
    }

    /// Union of `alphaBounds` across `images`, or `nil` when none has meaningful
    /// transparency. Used to crop a whole animation to ONE shared box so the
    /// subject fills the canvas without per-frame scale jitter.
    ///
    /// Early-out: when the FIRST frame has no transparency (the common non-cut
    /// path) this returns `nil` immediately, without scanning the remaining
    /// frames — an opaque video costs one scan, not one per frame.
    ///
    /// ponytail: area heuristics, not connected-component analysis — swap in blob
    /// filtering if specks ever survive the mask threshold.
    static func alphaUnion(of images: [UIImage]) -> CGRect? {
        guard let first = images.first, let firstBounds = alphaBounds(of: first) else {
            return nil
        }
        var bounds = [firstBounds]
        bounds.append(contentsOf: images.dropFirst().compactMap { alphaBounds(of: $0) })
        func unionAll(_ rects: [CGRect]) -> CGRect {
            rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        }
        // Too few frames to tell a bad mask from a real size change: keep all.
        guard bounds.count >= 4 else { return unionAll(bounds) }
        let oriented = first.upNormalized() ?? first
        let frameArea = CGFloat((oriented.cgImage?.width ?? 0) * (oriented.cgImage?.height ?? 0))
        let areas = bounds.map { $0.width * $0.height }.sorted()
        let median = areas[areas.count / 2]
        let kept = bounds.filter { box in
            let area = box.width * box.height
            if frameArea > 0, area > frameArea / 2 { return false } // bad-mask guard
            if median > 0, area < median / 8 { return false } // stray-speck guard
            return true
        }
        return unionAll(kept.isEmpty ? bounds : kept)
    }

    // MARK: - Frame preparation

    /// Draws every frame on the 512×512 canvas, clamps durations to the 8 ms
    /// floor and scales the whole animation down to the 10 s ceiling.
    ///
    /// A frame that is already a pixel-exact 512×512 upright canvas is reused
    /// as-is (same `UIImage`), so it never allocates a second pixel set.
    /// Kept as the test seam for the pass-through contract; the streaming
    /// encoder prepares frames one at a time via `canvasFrame`.
    private static func prepare(_ frames: [Frame]) -> [Frame] {
        var prepared: [Frame] = []
        prepared.reserveCapacity(frames.count)
        for frame in frames {
            let duration = max(frame.duration, Limits.minFrameDuration)
            if isCanvasReady(frame.image) {
                prepared.append(Frame(image: frame.image, duration: duration))
            } else if let canvas = autoreleasepool(invoking: { aspectFit(frame.image, in: canvasSize) }) {
                prepared.append(Frame(image: canvas, duration: duration))
            }
        }

        let total = prepared.reduce(0) { $0 + $1.duration }
        guard total > Limits.maxAnimationDuration else { return prepared }

        // Proportionally scale durations to fit 10 s.
        let scale = Limits.maxAnimationDuration / total
        prepared = prepared.map { Frame(image: $0.image, duration: $0.duration * scale) }

        // If scaling pushed a frame below the 8 ms floor, drop the shortest ones.
        if prepared.contains(where: { $0.duration < Limits.minFrameDuration }) {
            prepared = prepared.filter { $0.duration >= Limits.minFrameDuration }
        }
        return prepared
    }

    /// Prepares one frame on demand: pass-through when already canvas-ready,
    /// otherwise an aspect-fit redraw. Used by the streaming encoder so no
    /// second frame set is ever materialised.
    private static func canvasFrame(_ frame: Frame) -> Frame? {
        if isCanvasReady(frame.image) { return frame }
        guard let canvas = autoreleasepool(invoking: { aspectFit(frame.image, in: canvasSize) }) else {
            return nil
        }
        return Frame(image: canvas, duration: frame.duration)
    }

    /// Aspect-fits any image onto the 512 canvas. Exposed for the cut-out path,
    /// which crops to a shared subject box and needs the same redraw.
    static func canvasFit(_ image: UIImage) -> UIImage? {
        aspectFit(image, in: canvasSize)
    }

    /// True when `image` is already a pixel-exact 512×512 upright canvas, so the
    /// frame can be reused without a redraw. Requires a bitmap backing, since the
    /// redraw path is also what materialises a `cgImage` for exotic inputs.
    private static func isCanvasReady(_ image: UIImage) -> Bool {
        guard image.imageOrientation == .up, image.cgImage != nil else { return false }
        let width = Int((image.size.width * image.scale).rounded())
        let height = Int((image.size.height * image.scale).rounded())
        return width == Limits.canvas && height == Limits.canvas
    }

    /// Test seam: runs the canvas-preparation step so tests can assert an
    /// already-512×512 upright frame is passed through without a redraw.
    static func preparedFramesForTesting(_ frames: [Frame]) -> [Frame] {
        prepare(frames)
    }

    /// Whole-millisecond durations for one encode pass.
    ///
    /// With a `targetDuration` the total is distributed equally (trimmed clips).
    /// Without one, a resampled pass uses the source's capped total equally,
    /// while a full-length pass keeps each frame's own delay (GIFs), scaled down
    /// when the clip exceeds 10 s. Every value respects the 8 ms floor.
    private static func milliseconds(
        source: AnimationFrameSource,
        indices: [Int],
        targetDuration: TimeInterval?,
        resampled: Bool
    ) -> [Int] {
        let floorMs = Int((Limits.minFrameDuration * 1000).rounded())
        let count = indices.count
        guard count > 0 else { return [] }

        if let targetDuration {
            let requested = Int((min(max(targetDuration, 0), Limits.maxAnimationDuration) * 1000).rounded())
            return distribute(max(requested, count * floorMs), across: count)
        }

        if resampled {
            let span = min(source.totalDuration, Limits.maxAnimationDuration)
            let total = Int((max(0, span) * 1000).rounded())
            return distribute(max(total, count * floorMs), across: count)
        }

        let raw = indices.map { max(0, source.duration(at: $0)) }
        let total = raw.reduce(0, +)
        let scale = total > Limits.maxAnimationDuration ? Limits.maxAnimationDuration / total : 1
        return raw.map { max(floorMs, Int(($0 * scale * 1000).rounded())) }
    }

    /// Splits `totalMs` into `count` whole milliseconds that sum exactly.
    private static func distribute(_ totalMs: Int, across count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let base = totalMs / count
        let remainder = totalMs % count
        return (0..<count).map { base + ($0 < remainder ? 1 : 0) }
    }

    // MARK: - Drawing

    private static let canvasSize = CGSize(
        width: CGFloat(Limits.canvas),
        height: CGFloat(Limits.canvas)
    )

    /// Redraws `image` aspect-fit (contain), centred, on a transparent square
    /// canvas of exactly `size` pixels. No border, stroke or background.
    private static func aspectFit(_ image: UIImage, in size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let source = image.upNormalized() ?? image
        let sourceSize = source.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

        let scale = min(size.width / sourceSize.width, size.height / sourceSize.height)
        let drawSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let origin = CGPoint(
            x: (size.width - drawSize.width) / 2,
            y: (size.height - drawSize.height) / 2
        )

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1 // pixel-exact canvas
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            source.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    private enum EncodeFailure: Error {
        case failed
    }
}

/// A re-iterable source of upright animation frames.
///
/// The animated encoder visits this once per encode pass, so a video-backed
/// source can decode on demand instead of materialising the whole clip.
protocol AnimationFrameSource {
    var count: Int { get }
    var totalDuration: TimeInterval { get }
    func duration(at index: Int) -> TimeInterval
    /// Visits the requested source indices in ascending order. May throw
    /// `CancellationError` (or a decode failure) to abort the pass.
    func visit(indices: [Int], _ body: (Int, Frame) throws -> Void) throws
}

/// In-memory source, used for GIFs and tests.
struct ArrayFrameSource: AnimationFrameSource {
    let frames: [Frame]

    var count: Int { frames.count }

    var totalDuration: TimeInterval {
        frames.reduce(0) { $0 + max(0, $1.duration) }
    }

    func duration(at index: Int) -> TimeInterval {
        frames.indices.contains(index) ? frames[index].duration : 0
    }

    func visit(indices: [Int], _ body: (Int, Frame) throws -> Void) throws {
        for index in indices where frames.indices.contains(index) {
            if Task.isCancelled { throw CancellationError() }
            try body(index, frames[index])
        }
    }
}

extension UIImage {
    /// Returns a copy with `.up` orientation so downstream pixel work is upright.
    func upNormalized() -> UIImage? {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Returns a copy whose longest side is at most `maxDimension` pixels.
    /// Returns `self` when already small enough.
    func scaled(toMaxDimension maxDimension: CGFloat) -> UIImage {
        let pixelWidth = size.width * scale
        let pixelHeight = size.height * scale
        let longest = max(pixelWidth, pixelHeight)
        guard maxDimension > 0, longest > maxDimension else { return self }

        let ratio = maxDimension / longest
        let target = CGSize(
            width: max(1, (pixelWidth * ratio).rounded()),
            height: max(1, (pixelHeight * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Composes the independent creation stages (extraction → cut → compress →
/// saving) into ONE monotonically non-decreasing `0...1` fraction, so a progress
/// bar can never jump backwards and can never reach 100% before the payload
/// exists. Pure value type — no state beyond the last emitted value.
struct ProgressAccumulator {
    /// Ordered creation stages and the share of the overall bar each occupies.
    /// The weights sum to 1, so `update(_:in:)` always yields a value in `0...1`.
    enum Stage: CaseIterable {
        case extraction
        case cut
        case compression
        case saving

        var weight: Double {
            switch self {
            case .extraction: 0.30
            case .cut: 0.35
            case .compression: 0.30
            case .saving: 0.05
            }
        }

        /// Start of this stage's slice of the overall `0...1` range.
        var lowerBound: Double {
            Stage.allCases
                .prefix { $0 != self }
                .reduce(0) { $0 + $1.weight }
        }
    }

    private(set) var value: Double = 0

    /// Clamps `value` into `0...1` and never lets the accumulator decrease, so
    /// callers can forward raw per-stage fractions without ordering them.
    @discardableResult
    mutating func update(_ value: Double) -> Double {
        self.value = max(self.value, min(max(value, 0), 1))
        return self.value
    }

    /// Maps a stage-local `0...1` fraction into the composed overall fraction.
    @discardableResult
    mutating func update(_ fraction: Double, in stage: Stage) -> Double {
        update(stage.lowerBound + stage.weight * min(max(fraction, 0), 1))
    }
}

/// Coalesces progress callbacks so a per-frame producer never floods the UI
/// (each UI update can hop to the main actor). Monotonic and time-throttled; the
/// first value always goes through so even a fast job ticks.
struct ProgressThrottle {
    private let minimumInterval: TimeInterval
    private var lastEmit: CFAbsoluteTime = 0
    private var lastValue: Double = -1
    private var started = false

    init(minimumInterval: TimeInterval = 1.0 / 12.0) {
        self.minimumInterval = minimumInterval
    }

    mutating func shouldReport(_ value: Double, force: Bool = false) -> Bool {
        guard value >= lastValue else { return false }
        let now = CFAbsoluteTimeGetCurrent()
        guard force || !started || now - lastEmit >= minimumInterval else { return false }
        started = true
        lastEmit = now
        lastValue = value
        return true
    }
}
