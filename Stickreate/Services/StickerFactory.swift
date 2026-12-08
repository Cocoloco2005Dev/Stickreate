import UIKit
import Foundation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SDWebImage
import SDWebImageWebPCoder

/// Orchestrates: picked item → frames/image → background removal → encode → StickerItem.
enum StickerFactory {
    enum Failure: LocalizedError {
        case unsupported
        case empty
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .unsupported:
                "This file type isn't supported."
            case .empty:
                "Nothing was selected."
            case .failed(let message):
                message
            }
        }
    }

    /// Shared Core Image context (CIContext is thread-safe) for applying a mask.
    private static let ciContext = CIContext()

    // MARK: - Encoding

    /// Encodes an already-prepared image into a static sticker (no background removal).
    static func encodeStatic(
        _ image: UIImage,
        source: StickerSource? = nil,
        expandToFill: Bool = SettingsDefaults.expandCutoutToFill,
        onStage: ((StickerCreationStage) -> Void)? = nil
    ) throws -> StickerItem {
        // Static creation runs only the compression + saving stages, so it emits
        // composed overall fractions from the compression slice of the ONE bar
        // (there is no extraction/cut to spend those earlier weights on).
        let creationStarted = CFAbsoluteTimeGetCurrent()
        var progress = ProgressAccumulator()
        onStage?(.compressing(progress.update(0, in: .compression)))
        // Auto-fit a cut-out subject to fill the canvas; opaque photos and fully
        // transparent images pass through unchanged. Skipped when the user keeps
        // the subject's original framing.
        let fitted = expandToFill ? StickerEncoder.alphaFitted(image) : image
        guard let stickerData = StickerEncoder.staticSticker(from: fitted),
              let previewData = StickerEncoder.previewPNG(from: fitted, size: 512) else {
            throw Failure.failed("Couldn't encode this sticker.")
        }
        onStage?(.compressing(progress.update(1, in: .compression)))
        onStage?(.saving)
        let item = StickerItem(
            kind: .static,
            emojis: [],
            stickerData: stickerData,
            previewData: previewData,
            source: source
        )
        onStage?(.done)
        Log.timing(
            .encode,
            "static creation total bytes=\(stickerData.count) preview=\(previewData.count)",
            ms: (CFAbsoluteTimeGetCurrent() - creationStarted) * 1000
        )
        return item
    }

    /// Loads a picked movie into a temporary file and reports its duration.
    /// The temporary copy stays valid until the sticker is created.
    static func loadVideoDraft(from item: PhotosPickerItem) async throws -> VideoDraft {
        let url = try await movieURL(from: item)
        return try await FrameExtractor.videoDraft(from: url)
    }

    /// Loads a stored video source so it can be trimmed again.
    static func loadVideoDraft(from source: StickerSource) async throws -> VideoDraft {
        guard case .video = source else { throw Failure.unsupported }
        return try await FrameExtractor.videoDraft(from: StickerSourceStore.url(for: source))
    }

    /// Builds an animated sticker from a trimmed video range.
    ///
    /// Frames are decoded ONCE per encode pass by a single sequential
    /// `AVAssetReader` and fed straight into libwebp, so the clip is never
    /// materialised as an array. The size ladder usually runs two passes
    /// (probe + predicted frame count), at most three.
    ///
    /// `cropRect` is a normalized top-left rect applied to the video content.
    /// Background removal is opt-in (off by default) and tracks motion with a
    /// strided Vision pass run four requests at a time.
    static func makeAnimatedSticker(
        from draft: VideoDraft,
        range: ClosedRange<TimeInterval>,
        fps: Double = 0,
        removeBackground: Bool = false,
        cropRect: CGRect? = nil,
        source: StickerSource? = nil,
        onProgress: ((Double) -> Void)? = nil,
        onStage: ((StickerCreationStage) -> Void)? = nil
    ) async throws -> StickerItem {
        let relay = ProgressRelay(onStage: onStage, onProgress: onProgress)
        relay.update(0, in: .extraction, force: true)
        let plan = try await FrameExtractor.videoPlan(for: draft, range: range, fps: fps)
        relay.update(1, in: .extraction, force: true)

        let base = VideoFrameSource(plan: plan, cropRect: cropRect)
        return try await makeAnimated(
            from: base,
            removeBackground: removeBackground,
            source: source,
            targetDuration: plan.duration,
            expandToFill: SettingsDefaults.expandCutoutToFill,
            relay: relay
        )
    }

    /// Rebuilds an animated sticker from a stored GIF source, untrimmed.
    static func makeAnimatedSticker(
        fromGIFSource source: StickerSource,
        onStage: ((StickerCreationStage) -> Void)? = nil
    ) async throws -> StickerItem {
        try await makeAnimatedSticker(
            fromGIF: source,
            range: nil,
            cropRect: nil,
            removeBackground: false,
            onStage: onStage
        )
    }

    /// Builds an animated sticker from a stored GIF with user-chosen trim, crop
    /// and background — the editable counterpart of `fromGIFSource:`.
    ///
    /// GIF frames are decoded on the fly and then re-encoded from memory; the
    /// trim keeps only the frames whose on-screen interval overlaps `range`.
    static func makeAnimatedSticker(
        fromGIF source: StickerSource,
        range: ClosedRange<TimeInterval>?,
        cropRect: CGRect?,
        removeBackground: Bool,
        onProgress: ((Double) -> Void)? = nil,
        onStage: ((StickerCreationStage) -> Void)? = nil
    ) async throws -> StickerItem {
        guard case .gif = source else { throw Failure.unsupported }
        guard let data = try? Data(contentsOf: StickerSourceStore.url(for: source)) else {
            throw Failure.empty
        }
        let relay = ProgressRelay(onStage: onStage, onProgress: onProgress)
        relay.update(0, in: .extraction, force: true)
        let all = try await FrameExtractor.framesAsync(fromGIF: data, maxFrames: 80)
        return try await makeGIFSticker(
            source: source,
            all: all,
            range: range,
            cropRect: cropRect,
            removeBackground: removeBackground,
            expandToFill: SettingsDefaults.expandCutoutToFill,
            relay: relay
        )
    }

    /// Builds an animated sticker from GIF frames the caller already decoded, so
    /// the editor never decodes (and holds) the GIF twice.
    static func makeAnimatedSticker(
        fromGIF source: StickerSource,
        frames all: [Frame],
        range: ClosedRange<TimeInterval>?,
        cropRect: CGRect?,
        removeBackground: Bool,
        onProgress: ((Double) -> Void)? = nil,
        onStage: ((StickerCreationStage) -> Void)? = nil
    ) async throws -> StickerItem {
        guard case .gif = source else { throw Failure.unsupported }
        guard !all.isEmpty else { throw Failure.empty }
        let relay = ProgressRelay(onStage: onStage, onProgress: onProgress)
        return try await makeGIFSticker(
            source: source,
            all: all,
            range: range,
            cropRect: cropRect,
            removeBackground: removeBackground,
            expandToFill: SettingsDefaults.expandCutoutToFill,
            relay: relay
        )
    }

    private static func makeGIFSticker(
        source: StickerSource,
        all: [Frame],
        range: ClosedRange<TimeInterval>?,
        cropRect: CGRect?,
        removeBackground: Bool,
        expandToFill: Bool,
        relay: ProgressRelay
    ) async throws -> StickerItem {
        guard !all.isEmpty else { throw Failure.empty }
        relay.update(1, in: .extraction, force: true)

        let trimmed: [Frame]
        let targetDuration: TimeInterval?
        if let range {
            let selection = frameRange(for: range, durations: all.map(\.duration))
            let selected = Array(all[selection])
            if selected.isEmpty {
                // Degenerate range: encode the whole GIF at its own duration
                // rather than compressing it into a bogus (shorter) span.
                trimmed = all
                targetDuration = nil
            } else {
                trimmed = selected
                let lower = max(0, range.lowerBound)
                targetDuration = max(0, range.upperBound - lower)
            }
        } else {
            trimmed = all
            targetDuration = nil
        }

        let cropped = cropRect.map { rect in
            trimmed.map { Frame(image: crop($0.image, to: rect), duration: $0.duration) }
        } ?? trimmed

        // The non-cut transparent-GIF case still auto-fits to the subject; the
        // cut-out path derives its shared box from the masks instead.
        let prepared = (expandToFill && !removeBackground) ? alphaFittedFrames(cropped) : cropped

        return try await makeAnimated(
            from: ArrayFrameSource(frames: prepared),
            removeBackground: removeBackground,
            source: source,
            targetDuration: targetDuration,
            expandToFill: expandToFill,
            relay: relay
        )
    }

    /// Half-open index range of the frames whose cumulative on-screen interval
    /// `[start, start + delay)` overlaps `range`. Frames are contiguous, so the
    /// result is contiguous too. Pure — durations only, no decoding — so the GIF
    /// trim rule is unit-testable in isolation.
    static func frameRange(
        for range: ClosedRange<TimeInterval>,
        durations: [TimeInterval]
    ) -> Range<Int> {
        guard !durations.isEmpty else { return 0..<0 }
        let lower = max(0, range.lowerBound)
        let upper = max(lower, range.upperBound)

        // First frame whose end passes the lower edge.
        var start = durations.count
        var time = 0.0
        for (index, duration) in durations.enumerated() {
            if time + max(0, duration) > lower {
                start = index
                break
            }
            time += max(0, duration)
        }

        // First frame whose start reaches the upper edge (exclusive).
        var end = durations.count
        var startOfFrame = 0.0
        for (index, duration) in durations.enumerated() {
            if startOfFrame >= upper {
                end = index
                break
            }
            startOfFrame += max(0, duration)
        }

        start = min(max(0, start), durations.count)
        end = max(start, min(end, durations.count))
        return start < end ? start..<end : 0..<0
    }

    private static func makeAnimated(
        from base: AnimationFrameSource,
        removeBackground: Bool,
        source: StickerSource?,
        targetDuration: TimeInterval?,
        expandToFill: Bool,
        relay: ProgressRelay
    ) async throws -> StickerItem {
        guard base.count >= 2 else { throw Failure.empty }
        let creationStarted = CFAbsoluteTimeGetCurrent()

        var animated: AnimationFrameSource = base
        if removeBackground {
            let cutStarted = CFAbsoluteTimeGetCurrent()
            // A cutout failure keeps the original frames for all.
            if let cutout = await cutoutMasks(for: base, relay: relay) {
                animated = MaskedFrameSource(
                    base: base,
                    cutout: cutout,
                    stride: maskStride,
                    expandToFill: expandToFill
                )
            }
            Log.timing(
                .vision,
                "cut frames=\(base.count)",
                ms: (CFAbsoluteTimeGetCurrent() - cutStarted) * 1000
            )
        }

        // A cancelled creation must abort BEFORE the expensive encode.
        try Task.checkCancellation()
        relay.update(0, in: .compression, force: true)

        // The encode runs off the main actor; frames stream from the source, so
        // the main thread stays responsive and no frame set is resident.
        let frameSource = animated
        let encodeTask = Task.detached(priority: .userInitiated) { () -> Data? in
            StickerEncoder.animatedSticker(
                from: frameSource,
                targetDuration: targetDuration,
                onProgress: { relay.update($0, in: .compression) }
            )
        }
        let stickerData = await withTaskCancellationHandler {
            await encodeTask.value
        } onCancel: {
            encodeTask.cancel()
        }
        if Task.isCancelled {
            relay.close()
            throw CancellationError()
        }
        guard let stickerData else {
            relay.close()
            throw Failure.failed("Couldn't encode this animated sticker.")
        }

        // Preview from the first fully processed (cut + cropped) frame.
        var previewImage: UIImage?
        try animated.visit(indices: [0]) { _, frame in previewImage = frame.image }
        guard let previewImage,
              let previewData = StickerEncoder.previewPNG(
                from: previewImage,
                size: CGFloat(Limits.canvas)
              ) else {
            relay.close()
            throw Failure.failed("Couldn't encode this animated sticker.")
        }

        // Late compression ticks must not land after `.saving`/`.done`.
        relay.close()
        relay.sendTerminal(.saving)
        let item = StickerItem(
            kind: .animated,
            emojis: [],
            stickerData: stickerData,
            previewData: previewData,
            source: source
        )
        relay.sendTerminal(.done)
        Log.timing(
            .encode,
            "animated creation total frames=\(base.count) bytes=\(stickerData.count)",
            ms: (CFAbsoluteTimeGetCurrent() - creationStarted) * 1000
        )
        return item
    }

    // MARK: - Frame sources

    /// Video frames from a single sequential reader pass, optionally cropped to
    /// a normalized rect of the video content before encoding.
    private struct VideoFrameSource: AnimationFrameSource {
        let plan: FrameExtractor.VideoFramePlan
        let cropRect: CGRect?

        var count: Int { plan.count }
        var totalDuration: TimeInterval { plan.duration }

        func duration(at index: Int) -> TimeInterval { plan.step }

        func visit(indices: [Int], _ body: (Int, Frame) throws -> Void) throws {
            try FrameExtractor.visit(plan: plan, indices: indices) { index, frame in
                guard let cropRect else {
                    try body(index, frame)
                    return
                }
                let cropped = StickerFactory.crop(
                    frame.image,
                    contentRect: plan.placement.contentRect,
                    to: cropRect
                )
                try body(index, Frame(image: cropped, duration: frame.duration))
            }
        }
    }

    /// Applies a per-anchor Vision mask (reused for its bucket) plus the shared
    /// fill-crop, streaming frame by frame.
    private struct MaskedFrameSource: AnimationFrameSource {
        let base: AnimationFrameSource
        let cutout: CutoutMasks
        let stride: Int
        let expandToFill: Bool

        var count: Int { base.count }
        var totalDuration: TimeInterval { base.totalDuration }

        func duration(at index: Int) -> TimeInterval { base.duration(at: index) }

        func visit(indices: [Int], _ body: (Int, Frame) throws -> Void) throws {
            let assignment = StickerFactory.maskAssignments(
                frameCount: base.count,
                stride: stride,
                successfulAnchors: cutout.anchors
            )
            try base.visit(indices: indices) { index, frame in
                if Task.isCancelled { throw CancellationError() }
                var image = frame.image
                if index < assignment.count,
                   let anchor = assignment[index],
                   let mask = cutout.masks[anchor],
                   let composited = StickerFactory.composite(image, through: mask) {
                    image = composited
                }
                if expandToFill, let box = cutout.cropBox {
                    image = StickerFactory.crop(image, to: box)
                    if let fitted = StickerEncoder.canvasFit(image) { image = fitted }
                }
                try body(index, Frame(image: image, duration: frame.duration))
            }
        }
    }

    private struct CutoutMasks: @unchecked Sendable {
        let masks: [Int: CGImage]
        let anchors: [Int]
        /// Normalized 0...1 crop box, or nil when no shared box is safe.
        let cropBox: CGRect?
    }

    // MARK: - Intelligent Cut (video + GIF)

    /// Vision runs on every frame so the cut contour tracks motion exactly.
    /// The small 256 px mask input keeps it affordable, and four requests run
    /// concurrently.
    private static let maskStride = 1

    /// Longest side of the image handed to Vision. The resulting mask is scaled
    /// back up by `composite`, which always runs at full frame resolution.
    private static let maskInputMaxDimension: CGFloat = 256

    /// Watchdog backstop for the cut-out pass. Cancellable, and capped so a true
    /// hang can never freeze the UI.
    private static let cutOutBaseTimeout: TimeInterval = 10
    private static let cutOutPerFrameTimeout: TimeInterval = 0.2

    private static func cutOutTimeout(forFrameCount count: Int) -> TimeInterval {
        cutOutBaseTimeout + cutOutPerFrameTimeout * Double(max(0, count))
    }

    /// Computes the union-mask-only cut pass in bounded concurrent batches.
    /// Returns nil on failure, timeout, no subject or cancellation — the caller
    /// then keeps the original frames.
    private static func cutoutMasks(
        for base: AnimationFrameSource,
        relay: ProgressRelay
    ) async -> CutoutMasks? {
        guard base.count > 0 else { return nil }
        let anchors = Array(stride(from: 0, to: base.count, by: maskStride))
        guard !anchors.isEmpty else { return nil }
        let collector = MaskCollector()

        let work = Task.detached(priority: .userInitiated) { () -> CutoutMasks? in
            do {
                try base.visit(indices: anchors) { index, frame in
                    if Task.isCancelled { throw CancellationError() }
                    collector.add(index: index, frame: frame)
                    relay.update(
                        Double(collector.processed) / Double(anchors.count),
                        in: .cut
                    )
                }
            } catch {
                return nil
            }
            let result = collector.result()
            if result != nil { relay.update(1, in: .cut, force: true) }
            return result
        }

        let timeout = cutOutTimeout(forFrameCount: base.count)
        let result = await withTaskCancellationHandler {
            await race(work: work, timeout: timeout)
        } onCancel: {
            work.cancel()
        }
        if result != nil { relay.update(1, in: .cut, force: true) }
        return result
    }

    /// Races the work task against a timeout. The first result wins; the loser
    /// is cancelled. `nil` (timeout or no subject) makes the caller fall back to
    /// the untouched frames. The continuation is resumed exactly once, so the
    /// watchdog can never double-resume.
    private static func race(
        work: Task<CutoutMasks?, Never>,
        timeout: TimeInterval
    ) async -> CutoutMasks? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CutoutMasks?, Never>) in
            let gate = CutoutRace(continuation)
            let watchdog = Task {
                let nanoseconds = UInt64(max(0.1, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                if Task.isCancelled { return }
                work.cancel()
                gate.resume(nil)
            }
            Task {
                gate.resume(await work.value)
                work.cancel()
                watchdog.cancel()
            }
        }
    }

    /// Resumes a continuation at most once, so the work task and the watchdog can
    /// race without a double-resume crash.
    private final class CutoutRace: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CutoutMasks?, Never>?

        init(_ continuation: CheckedContinuation<CutoutMasks?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: CutoutMasks?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    /// Collects masks in batches of four frames and runs the Vision requests
    /// concurrently (`DispatchQueue.concurrentPerform`), keeping at most four
    /// frames in flight.
    private final class MaskCollector: @unchecked Sendable {
        private let batchSize = 4
        private var pending: [(index: Int, image: UIImage)] = []
        private var masks: [Int: CGImage] = [:]
        private var boxes: [CGRect] = []
        private var maskSize: CGSize = .zero
        private(set) var processed = 0

        func add(index: Int, frame: Frame) {
            pending.append((index, frame.image.scaled(toMaxDimension: maskInputMaxDimension)))
            if pending.count >= batchSize { flush() }
        }

        func flush() {
            guard !pending.isEmpty else { return }
            let batch = pending
            pending.removeAll(keepingCapacity: true)

            let results = UnsafeMutablePointer<CGImage?>.allocate(capacity: batch.count)
            results.initialize(repeating: nil, count: batch.count)
            defer {
                results.deinitialize(count: batch.count)
                results.deallocate()
            }
            DispatchQueue.concurrentPerform(iterations: batch.count) { offset in
                if Task.isCancelled { return }
                results[offset] = BackgroundRemover.unionMaskSync(from: batch[offset].image)
            }

            for offset in 0..<batch.count {
                processed += 1
                guard let mask = results[offset],
                      let cleaned = StickerFactory.cleanedMask(mask),
                      let box = StickerFactory.maskBounds(cleaned) else {
                    continue
                }
                masks[batch[offset].index] = cleaned
                boxes.append(box)
                maskSize = CGSize(width: cleaned.width, height: cleaned.height)
            }
        }

        /// Masks plus one shared normalized crop box (when plausible).
        func result() -> CutoutMasks? {
            flush()
            guard !masks.isEmpty, maskSize.width > 0, maskSize.height > 0 else {
                return nil
            }
            return CutoutMasks(
                masks: masks,
                anchors: masks.keys.sorted(),
                cropBox: sharedCropBox()
            )
        }

        /// Union of the mask boxes, normalized and padded. Dropped when it covers
        /// most of the frame (a broken mask must not zoom the whole picture).
        private func sharedCropBox() -> CGRect? {
            guard let first = boxes.first, maskSize.width > 0, maskSize.height > 0 else {
                return nil
            }
            let union = boxes.dropFirst().reduce(first) { $0.union($1) }
            let normalized = CGRect(
                x: union.minX / maskSize.width,
                y: union.minY / maskSize.height,
                width: union.width / maskSize.width,
                height: union.height / maskSize.height
            )
            let padded = normalized
                .insetBy(dx: -0.02, dy: -0.02)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !padded.isNull, padded.width > 0.02, padded.height > 0.02,
                  padded.width * padded.height <= 0.5 else {
                return nil
            }
            return padded
        }
    }

    /// Max number of consecutive failed frames a stale mask may still be reused
    /// for. After this many failures the frame is left uncut, so a subject that
    /// vanished (a hand leaving the shot) stops being painted instead of showing
    /// a lingering ghost silhouette.
    static let maxMaskReuseAge = 3

    /// Assigns each frame the index of the computed mask it should use.
    ///
    /// Anchors are scheduled at `0, stride, 2*stride, …`. A frame in an anchor's
    /// bucket `[anchor, anchor + stride)` uses the most recent anchor at or
    /// before it that succeeded, so a failed anchor's frames reuse the previous
    /// mask (temporal smoothing). Reuse is bounded: once `maxMaskReuseAge`
    /// consecutive frames have failed, those frames are left uncut (`nil`) rather
    /// than showing a stale silhouette. A short leading gap (fewer than
    /// `maxMaskReuseAge` frames before the first success) back-fills that first
    /// mask, but a longer gap is left uncut — no stale mask smeared across it.
    /// Returns all-`nil` only when no anchor succeeded. Pure: no Vision, no
    /// images — unit-testable.
    static func maskAssignments(
        frameCount: Int,
        stride: Int,
        successfulAnchors: [Int]
    ) -> [Int?] {
        guard frameCount > 0, stride > 0 else {
            return Array(repeating: nil, count: max(0, frameCount))
        }
        let succeeded = Set(successfulAnchors)
        var result = [Int?](repeating: nil, count: frameCount)
        // Walk anchor buckets left→right. A successful anchor resets the run of
        // failed frames; a failed bucket reuses the last mask only while the run
        // is shorter than `maxMaskReuseAge`.
        var current: Int?
        var failedFrames = 0
        var anchor = 0
        while anchor < frameCount {
            let end = min(anchor + stride, frameCount)
            if succeeded.contains(anchor) {
                current = anchor
                failedFrames = 0
                for index in anchor..<end { result[index] = anchor }
            } else if let mask = current {
                for index in anchor..<end {
                    if failedFrames < maxMaskReuseAge { result[index] = mask }
                    failedFrames += 1
                }
            }
            anchor += stride
        }
        // Bounded leading back-fill: cover at most `maxMaskReuseAge - 1` frames
        // before the first success so a short gap doesn't flash, but a long
        // leading gap is left uncut.
        if let first = successfulAnchors.min() {
            var index = first - 1
            var distance = 1
            while index >= 0, distance < maxMaskReuseAge, result[index] == nil {
                result[index] = first
                index -= 1
                distance += 1
            }
        }
        return result
    }

    /// Mask value at or below which a pixel is treated as background. Vision's
    /// masks fade out over a soft band around the subject; those faint values
    /// would otherwise composite to near-transparent halo pixels that inflate the
    /// alpha-fit box.
    static let maskThreshold: UInt8 = 16

    /// Zeroes every pixel of a single-channel Vision mask below `threshold`, so
    /// the soft halo (and any faint speck) around the subject is removed before
    /// it is composited. Returns a new 8-bit grayscale `CGImage`, or `nil` if the
    /// mask can't be rendered. Pure pixel pass — unit-testable without Vision.
    static func cleanedMask(_ mask: CGImage, threshold: UInt8 = StickerFactory.maskThreshold) -> CGImage? {
        let width = mask.width
        let height = mask.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        for index in pixels.indices where pixels[index] < threshold {
            pixels[index] = 0
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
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

    /// Bounding box of the non-background pixels in a single-channel mask.
    /// Used to derive the shared fill-crop without compositing every frame.
    static func maskBounds(_ mask: CGImage, threshold: UInt8 = StickerFactory.maskThreshold) -> CGRect? {
        let width = mask.width
        let height = mask.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where pixels[row + x] >= threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )
    }

    /// Composites `image` through a single-channel grayscale `mask` (white =
    /// keep) onto a transparent background. The mask is scaled to the image
    /// extent if their pixel sizes differ.
    static func composite(_ image: UIImage, through mask: CGImage) -> UIImage? {
        guard let base = CIImage(image: image) else { return nil }
        var maskImage = CIImage(cgImage: mask)
        if maskImage.extent.width > 0, maskImage.extent.height > 0,
           maskImage.extent.size != base.extent.size {
            maskImage = maskImage.transformed(by: CGAffineTransform(
                scaleX: base.extent.width / maskImage.extent.width,
                y: base.extent.height / maskImage.extent.height
            ))
        }
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: base.extent)
        let filter = CIFilter.blendWithMask()
        filter.inputImage = base
        filter.backgroundImage = clear
        filter.maskImage = maskImage
        guard let output = filter.outputImage,
              let cgImage = ciContext.createCGImage(output, from: base.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Cropping

    /// Crops a normalized (top-left) rect out of `image`, preserving duration.
    static func crop(_ image: UIImage, to rect: CGRect) -> UIImage {
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return image }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let clamped = CGRect(
            x: rect.minX * width,
            y: rect.minY * height,
            width: rect.width * width,
            height: rect.height * height
        ).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !clamped.isEmpty, let cropped = cgImage.cropping(to: clamped.integral) else {
            return image
        }
        return UIImage(cgImage: cropped)
    }

    /// Crops a normalized (top-left) rect within the video content area of a
    /// 512 canvas, ignoring the transparent letterbox around it.
    static func crop(_ image: UIImage, contentRect: CGRect, to rect: CGRect) -> UIImage {
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return image }
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let crop = CGRect(
            x: contentRect.minX + rect.minX * contentRect.width,
            y: contentRect.minY + rect.minY * contentRect.height,
            width: rect.width * contentRect.width,
            height: rect.height * contentRect.height
        ).intersection(bounds).integral
        guard crop.width >= 1, crop.height >= 1,
              let cropped = cgImage.cropping(to: crop) else {
            return image
        }
        return UIImage(cgImage: cropped)
    }

    /// Crops every frame to the union of their (padded) alpha bounds so a cut-out
    /// subject fills the canvas uniformly — one shared box, so the animation never
    /// jitters. No-ops unless the first frame reports transparency AND every frame
    /// shares one pixel size (mixed-size GIF frames are left untouched). The crop
    /// is applied in place so each source image is released as it is replaced.
    private static func alphaFittedFrames(_ frames: [Frame]) -> [Frame] {
        // Early-out on the common opaque path: one scan instead of one per frame.
        guard let first = frames.first?.image,
              StickerEncoder.alphaBounds(of: first) != nil else {
            return frames
        }
        let size = pixelSize(of: first)
        guard size.width > 0,
              frames.allSatisfy({ pixelSize(of: $0.image) == size }),
              let union = StickerEncoder.alphaUnion(of: frames.map(\.image)) else {
            return frames
        }
        let padded = StickerEncoder.paddedCropRect(union, margin: StickerEncoder.alphaMargin, in: first)
        var result = frames
        for index in result.indices {
            result[index] = Frame(
                image: crop(result[index].image, toPixel: padded),
                duration: result[index].duration
            )
        }
        return result
    }

    /// Pixel dimensions of an upright image, independent of its point `scale`.
    private static func pixelSize(of image: UIImage) -> CGSize {
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return .zero }
        return CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
    }

    /// Crops `image` to a top-left pixel rect, clamped to the image bounds.
    private static func crop(_ image: UIImage, toPixel rect: CGRect) -> UIImage {
        let oriented = image.upNormalized() ?? image
        guard let cgImage = oriented.cgImage else { return image }
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(cgImage.width),
            height: CGFloat(cgImage.height)
        )
        let clamped = rect.intersection(bounds).integral
        guard clamped.width >= 1, clamped.height >= 1,
              let cropped = cgImage.cropping(to: clamped) else {
            return image
        }
        return UIImage(cgImage: cropped)
    }

    // MARK: - Fast previews

    private static let previewCache: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// Decodes a sticker payload (animated WebP) or preview PNG off the main
    /// actor, downscaled and cached by payload hash. Animated WebP keeps its
    /// frames (the caller's `SDAnimatedImageView` animates the result); static
    /// PNG/WebP returns one image. Safe to call from any view body.
    static func previewImage(from data: Data, maxPixelSize: CGFloat = 512) async -> UIImage? {
        guard !data.isEmpty, maxPixelSize > 0 else { return nil }
        let key = NSNumber(value: data.hashValue)
        if let cached = previewCache.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            autoreleasepool { decodePreview(data, maxPixelSize: maxPixelSize) }
        }.value
        guard let image else { return nil }
        previewCache.setObject(
            image,
            forKey: key,
            cost: Int(maxPixelSize * maxPixelSize * 4)
        )
        return image
    }

    private static func decodePreview(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        if isWebP(data) {
            return SDImageWebPCoder.shared.decodedImage(
                with: data,
                options: [
                    .decodeThumbnailPixelSize: NSValue(
                        cgSize: CGSize(width: maxPixelSize, height: maxPixelSize)
                    ),
                    .decodePreserveAspectRatio: true
                ]
            )
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static func isWebP(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let header = [UInt8](data.prefix(12))
        return header[0] == 0x52 && header[1] == 0x49
            && header[2] == 0x46 && header[3] == 0x46
            && header[8] == 0x57 && header[9] == 0x45
            && header[10] == 0x42 && header[11] == 0x50
    }

    // MARK: - Progress

    /// Serialises stage fractions behind a lock, composes them with the ONE
    /// overall accumulator and emits at most ~12 updates per second on the main
    /// thread. This is what keeps a per-frame encoder from spawning a
    /// main-actor Task per frame.
    private final class ProgressRelay: @unchecked Sendable {
        private let lock = NSLock()
        private var accumulator = ProgressAccumulator()
        private var lastEmit: CFAbsoluteTime = 0
        private var active = true
        private let onStage: ((StickerCreationStage) -> Void)?
        private let onProgress: ((Double) -> Void)?

        init(
            onStage: ((StickerCreationStage) -> Void)?,
            onProgress: ((Double) -> Void)?
        ) {
            self.onStage = onStage
            self.onProgress = onProgress
        }

        var isActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return active
        }

        func update(_ fraction: Double, in stage: ProgressAccumulator.Stage, force: Bool = false) {
            lock.lock()
            guard active else {
                lock.unlock()
                return
            }
            let value = accumulator.update(fraction, in: stage)
            let now = CFAbsoluteTimeGetCurrent()
            let emit = force || now - lastEmit >= 1.0 / 12.0
            if emit { lastEmit = now }
            lock.unlock()
            guard emit else { return }
            deliver(Self.stage(stage, value), progress: value)
        }

        /// Stops accepting stage updates; terminal `.saving`/`.done` go through
        /// `sendTerminal` so a late compression tick can't overwrite them.
        func close() {
            lock.lock()
            active = false
            lock.unlock()
        }

        func sendTerminal(_ stage: StickerCreationStage) {
            guard let onStage else { return }
            Self.onMain { onStage(stage) }
        }

        private func deliver(_ stage: StickerCreationStage, progress: Double) {
            guard onStage != nil || onProgress != nil else { return }
            Self.onMain {
                guard self.isActive else { return }
                self.onStage?(stage)
                self.onProgress?(progress)
            }
        }

        private static func stage(
            _ stage: ProgressAccumulator.Stage,
            _ value: Double
        ) -> StickerCreationStage {
            switch stage {
            case .extraction: .extracting(value)
            case .cut: .cutting(value)
            case .compression: .compressing(value)
            case .saving: .saving
            }
        }

        private static func onMain(_ body: @escaping () -> Void) {
            if Thread.isMainThread {
                body()
            } else {
                DispatchQueue.main.async(execute: body)
            }
        }
    }

    // MARK: - Loading

    private static func movieURL(from item: PhotosPickerItem) async throws -> URL {
        do {
            guard let movie = try await item.loadTransferable(type: MovieFile.self) else {
                throw Failure.empty
            }
            return movie.url
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
    }
}
