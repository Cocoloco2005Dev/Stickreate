import UIKit
import AVFoundation
import Accelerate
import CoreMedia
import CoreVideo
import ImageIO

/// Turns videos and GIFs into sticker frames.
enum FrameExtractor {
    enum Failure: LocalizedError {
        case empty
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .empty:
                "No frames found in this file."
            case .failed(let message):
                message
            }
        }
    }

    // MARK: - Video

    /// Longest side of a decoded video/GIF frame. Matches the 512 px sticker
    /// canvas, so frames are never decoded larger than the encoder needs.
    private static let frameMaxDimension: CGFloat = CGFloat(Limits.canvas)

    /// Kept for the still-thumbnail path (filmstrip), which only needs seeks.
    private static let frameTolerance = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)

    /// Loads a video's duration without extracting any frames.
    static func videoDraft(from url: URL) async throws -> VideoDraft {
        let duration = try await loadDuration(of: url)
        return VideoDraft(url: url, duration: duration)
    }

    /// A single still at `time`, with the preferred track transform applied by
    /// `AVAssetImageGenerator`. Decoded off the main thread.
    static func thumbnail(fromVideoAt url: URL, at time: TimeInterval) async throws -> UIImage? {
        let cmTime = CMTime(seconds: max(0, time), preferredTimescale: 600)
        let asset = AVURLAsset(url: url)
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let generator = makeGenerator(for: asset)
            guard let result = try? await generator.image(at: cmTime) else { return nil }
            return autoreleasepool { UIImage(cgImage: result.image) }
        }
        return await task.value
    }

    /// Same still, reused from the draft's cached asset (no file re-open).
    static func thumbnail(from draft: VideoDraft, at time: TimeInterval) async throws -> UIImage? {
        let cmTime = CMTime(seconds: max(0, time), preferredTimescale: 600)
        let asset = draft.asset
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let generator = makeGenerator(for: asset)
            guard let result = try? await generator.image(at: cmTime) else { return nil }
            return autoreleasepool { UIImage(cgImage: result.image) }
        }
        return await task.value
    }

    private static func makeGenerator(for asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: frameMaxDimension, height: frameMaxDimension)
        generator.requestedTimeToleranceBefore = frameTolerance
        generator.requestedTimeToleranceAfter = frameTolerance
        return generator
    }

    /// Where one upright, scaled video frame lands on the 512 sticker canvas.
    struct CanvasPlacement: Equatable {
        /// Layer-instruction transform: preferred transform + scale + centring.
        let transform: CGAffineTransform
        /// Even, up-to-512 content size.
        let contentSize: CGSize
        /// Content origin inside the 512 canvas.
        let contentRect: CGRect
    }

    /// One sequential-read plan for a trimmed video range.
    struct VideoFramePlan {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let videoComposition: AVVideoComposition
        /// Number of sticker frames to keep across the range.
        let count: Int
        /// Seconds per kept frame (`span / count`).
        let step: TimeInterval
        /// Trimmed span in seconds.
        let duration: TimeInterval
        let range: ClosedRange<TimeInterval>
        let placement: CanvasPlacement
    }

    /// Builds the trim/sampling plan and the video composition used by the
    /// single sequential reader pass.
    static func videoPlan(
        for draft: VideoDraft,
        range: ClosedRange<TimeInterval>?,
        fps: Double,
        maxFrames: Int = 240
    ) async throws -> VideoFramePlan {
        let assetDuration = draft.duration
        let lower: TimeInterval
        let upper: TimeInterval
        if let range {
            lower = max(0, min(range.lowerBound, assetDuration))
            upper = max(lower, min(range.upperBound, assetDuration))
        } else {
            lower = 0
            upper = min(assetDuration, Limits.maxAnimationDuration)
        }
        let span = upper - lower
        guard span > 0 else { throw Failure.empty }

        let cap = max(1, maxFrames)
        let requestedFPS = fps > 0 ? min(max(fps, 1), 30) : automaticFPS(span: span, maxFrames: cap)
        let sampled = max(1, min(cap, Int((span * requestedFPS).rounded())))
        let usableFloor: Int
        if span >= 1 {
            usableFloor = 24
        } else if span >= Limits.minFrameDuration * 8 {
            usableFloor = 8
        } else {
            usableFloor = 2
        }
        let count = cap >= 2 ? min(cap, max(usableFloor, sampled)) : sampled
        guard count >= 1 else { throw Failure.empty }

        let tracks = try await draft.asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw Failure.failed("This video has no video track.")
        }
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let placement = canvasPlacement(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )

        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(
            width: max(2, placement.contentSize.width),
            height: max(2, placement.contentSize.height)
        )
        composition.renderScale = 1
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(placement.transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: max(assetDuration, 0.001), preferredTimescale: 600)
        )
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]

        return VideoFramePlan(
            asset: draft.asset,
            track: track,
            videoComposition: composition,
            count: count,
            step: span / Double(count),
            duration: span,
            range: lower...upper,
            placement: placement
        )
    }

    /// Pure placement math: applies the track's preferred transform, scales the
    /// upright result to fit `canvas`, and centres it. The transformed natural
    /// rect must end at the origin, which is what keeps rotated (including
    /// upside-down) video from exporting flipped.
    static func canvasPlacement(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        canvas: Int = Limits.canvas
    ) -> CanvasPlacement {
        let side = CGFloat(canvas)
        let mapped = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let width = mapped.width
        let height = mapped.height
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else {
            return CanvasPlacement(
                transform: .identity,
                contentSize: CGSize(width: side, height: side),
                contentRect: CGRect(x: 0, y: 0, width: side, height: side)
            )
        }

        let fit = min(side / width, side / height)
        // Even dimensions keep hardware decoders happy.
        let contentWidth = max(2, ((width * fit) / 2).rounded(.down) * 2)
        let contentHeight = max(2, ((height * fit) / 2).rounded(.down) * 2)
        let scaleX = contentWidth / width
        let scaleY = contentHeight / height
        let transform = preferredTransform
            .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
            .concatenating(CGAffineTransform(
                translationX: -mapped.minX * scaleX,
                y: -mapped.minY * scaleY
            ))
        let originX = ((side - contentWidth) / 2).rounded(.down)
        let originY = ((side - contentHeight) / 2).rounded(.down)
        return CanvasPlacement(
            transform: transform,
            contentSize: CGSize(width: contentWidth, height: contentHeight),
            contentRect: CGRect(
                x: originX,
                y: originY,
                width: contentWidth,
                height: contentHeight
            )
        )
    }

    /// One sequential `AVAssetReader` pass over the trimmed range, yielding the
    /// requested frame indices as canvas-ready 512×512 frames.
    ///
    /// The reader decodes frames in order (no seeks) with the preferred track
    /// transform baked in by the video composition and hardware-scaled to the
    /// content size. Frames whose index isn't wanted are dropped before any
    /// pixel copy. If the clip ends early, the last frame is repeated so callers
    /// always receive exactly `indices.count` frames.
    static func visit(
        plan: VideoFramePlan,
        indices: [Int],
        _ body: (Int, Frame) throws -> Void
    ) throws {
        guard !indices.isEmpty else { return }
        let reader = try AVAssetReader(asset: plan.asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: plan.range.lowerBound, preferredTimescale: 600),
            duration: CMTime(seconds: plan.duration, preferredTimescale: 600)
        )
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [plan.track],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        output.videoComposition = plan.videoComposition
        guard reader.canAdd(output) else {
            throw Failure.failed("Couldn't read this video.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw Failure.failed(reader.error?.localizedDescription ?? "Couldn't read this video.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        var cursor = 0
        var baseSeconds: Double?
        var lastFrame: Frame?
        var emitted = 0

        while cursor < indices.count, let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard seconds.isFinite else { continue }
            if baseSeconds == nil { baseSeconds = seconds }
            let offset = max(0, seconds - (baseSeconds ?? seconds))
            guard plan.step > 0 else { break }
            let slot = min(plan.count - 1, max(0, Int((offset / plan.step).rounded())))

            // Nothing wanted at or before this sample yet.
            guard cursor < indices.count, indices[cursor] <= slot else { continue }
            guard let sampleBuffer = CMSampleBufferGetImageBuffer(sample),
                  let pixelBuffer = sampleBuffer as? CVPixelBuffer,
                  let frame = makeCanvasFrame(pixelBuffer, plan: plan) else {
                continue
            }
            // An oversized gap reuses this sample for the skipped indices, so the
            // 1 MB canvas conversion happens once.
            while cursor < indices.count, indices[cursor] <= slot {
                try body(indices[cursor], frame)
                lastFrame = frame
                cursor += 1
                emitted += 1
            }
        }

        guard emitted > 0, let padding = lastFrame else { throw Failure.empty }
        if reader.status == .failed {
            throw Failure.failed(reader.error?.localizedDescription ?? "Couldn't read this video.")
        }
        while cursor < indices.count {
            if Task.isCancelled { throw CancellationError() }
            try body(indices[cursor], padding)
            cursor += 1
        }
    }

    /// Converts one BGRA composition buffer into a 512×512 straight-RGBA frame.
    /// The content is centred; the letterbox stays transparent. The RGBA payload
    /// lets the encoder skip its vImage colour pass.
    private static func makeCanvasFrame(_ pixelBuffer: CVPixelBuffer, plan: VideoFramePlan) -> Frame? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let sourceRowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, let sourceBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let side = Limits.canvas
        let content = plan.placement.contentRect.integral
        guard content.width >= 1, content.height >= 1,
              content.maxX <= CGFloat(side), content.maxY <= CGFloat(side),
              Int(content.width) == width, Int(content.height) == height else {
            return nil
        }

        var canvas = Data(count: side * side * 4)
        let wrote = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let destinationBase = raw.baseAddress else { return false }
            var source = vImage_Buffer(
                data: sourceBase,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: sourceRowBytes
            )
            let destinationStart = destinationBase
                .advanced(by: Int(content.minY) * side * 4 + Int(content.minX) * 4)
            var destination = vImage_Buffer(
                data: destinationStart,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: side * 4
            )
            // BGRA -> RGBA (R and B swapped, alpha kept last).
            let map: [UInt8] = [2, 1, 0, 3]
            return vImagePermuteChannels_ARGB8888(
                &source,
                &destination,
                map,
                vImage_Flags(kvImageNoFlags)
            ) == kvImageNoError
        }
        guard wrote else { return nil }

        let rgba = FrameRGBA(width: side, height: side, bytes: canvas)
        return Frame(rgba: rgba, duration: plan.step)
    }

    /// Legacy in-memory extraction over the first 10 s. Production uses
    /// `videoPlan` + `visit` so the clip is streamed; this keeps the old entry
    /// point source-compatible for callers that genuinely need an array.
    static func frames(
        fromVideoAt url: URL,
        maxFrames: Int = 240,
        onProgress: ((Double) -> Void)? = nil
    ) async throws -> [Frame] {
        let duration = try await loadDuration(of: url)
        let span = min(duration, Limits.maxAnimationDuration)
        guard span > 0 else { throw Failure.empty }
        return try await frames(
            fromVideoAt: url,
            range: 0...span,
            fps: 0,
            maxFrames: maxFrames,
            onProgress: onProgress
        )
    }

    /// Legacy array extraction for a trimmed range. Prefer `videoPlan` + the
    /// streaming encoder; this holds every frame.
    static func frames(
        fromVideoAt url: URL,
        range: ClosedRange<TimeInterval>,
        fps: Double = 0,
        maxFrames: Int = 240,
        onProgress: ((Double) -> Void)? = nil
    ) async throws -> [Frame] {
        let duration = try await loadDuration(of: url)
        let draft = VideoDraft(url: url, duration: duration)
        let plan = try await videoPlan(for: draft, range: range, fps: fps, maxFrames: maxFrames)
        let task = Task.detached(priority: .userInitiated) { () throws -> [Frame] in
            var frames: [Frame] = []
            frames.reserveCapacity(plan.count)
            var throttle = ProgressThrottle()
            try visit(plan: plan, indices: Array(0..<plan.count)) { _, frame in
                frames.append(frame)
                let fraction = Double(frames.count) / Double(plan.count)
                if throttle.shouldReport(fraction, force: frames.count == plan.count) {
                    reportProgress(onProgress, fraction)
                }
            }
            return frames
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Automatic frame rate: targets ~24 fps, lowered only when `maxFrames`
    /// can't fit that many frames across the span. Capped at 30.
    private static func automaticFPS(span: TimeInterval, maxFrames: Int) -> Double {
        guard span > 0 else { return 1 }
        return min(24, max(1, Double(max(1, maxFrames)) / span))
    }

    /// Delivers progress on the main queue.
    private static func reportProgress(_ onProgress: ((Double) -> Void)?, _ value: Double) {
        guard let onProgress else { return }
        if Thread.isMainThread {
            onProgress(value)
        } else {
            DispatchQueue.main.async { onProgress(value) }
        }
    }

    /// Asset duration in seconds; `.empty` for a zero/indefinite duration.
    private static func loadDuration(of url: URL) async throws -> TimeInterval {
        do {
            let time = try await AVURLAsset(url: url).load(.duration)
            let seconds = CMTimeGetSeconds(time)
            guard seconds.isFinite, seconds > 0 else { throw Failure.empty }
            return seconds
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
    }

    // MARK: - GIF

    /// Extracts frames (with their delays) from GIF data. `maxFrames` is the cap;
    /// it is high enough (80) that an edited GIF stays fluid.
    ///
    /// Frames are decoded with ImageIO's thumbnail decoder (≤512 px), so the
    /// source bitmap is never materialised at full resolution. Call
    /// `framesAsync(fromGIF:)` to run this off the main actor.
    static func frames(fromGIF data: Data, maxFrames: Int = 80) throws -> [Frame] {
        let started = CFAbsoluteTimeGetCurrent()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw Failure.failed("Couldn't read this GIF.")
        }

        let total = CGImageSourceGetCount(source)
        guard total > 0 else { throw Failure.empty }

        let step = max(1, Int(ceil(Double(total) / Double(max(1, maxFrames)))))
        // A kept frame represents `step` source frames; sum their delays so
        // downsampling preserves the animation length instead of playing fast.
        let keptDelays = downsampledDelays(
            baseDelays: (0..<total).map { frameDelay(source: source, index: $0) },
            step: step
        )
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(frameMaxDimension)
        ]
        var frames: [Frame] = []
        var index = 0
        var kept = 0
        while index < total {
            if Task.isCancelled { throw CancellationError() }
            let frame = autoreleasepool { () -> Frame? in
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
                    source,
                    index,
                    thumbnailOptions as CFDictionary
                ) else { return nil }
                let delay = max(keptDelays[kept], Limits.minFrameDuration)
                return Frame(image: UIImage(cgImage: cgImage), duration: delay)
            }
            if let frame {
                frames.append(frame)
            }
            index += step
            kept += 1
        }

        guard !frames.isEmpty else { throw Failure.empty }

        // A one-frame GIF isn't a valid animation; duplicate it.
        if frames.count == 1, let only = frames.first {
            frames.append(Frame(image: only.image, duration: only.duration))
        }
        #if DEBUG
        let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
        print(String(format: "[FrameExtractor] gif %d frames in %.0fms", frames.count, ms))
        #endif
        Log.timing(
            .extraction,
            "gif frames=\(frames.count) sourceFrames=\(total)",
            ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
        )
        return frames
    }

    /// GIF decode off the main actor. Prefer this over the sync overload from UI
    /// code: the thumbnail decode still costs tens of milliseconds per GIF.
    static func framesAsync(fromGIF data: Data, maxFrames: Int = 80) async throws -> [Frame] {
        let task = Task.detached(priority: .userInitiated) {
            try frames(fromGIF: data, maxFrames: maxFrames)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Sums the delays of the source frames each kept (downsampled) frame
    /// represents. Kept frame `k` covers source indices
    /// `k*step ..< min((k+1)*step, baseDelays.count)`; the final group is short
    /// when the count isn't a multiple of `step`. Pure (no GIF decoding), so the
    /// duration-preservation rule is unit-testable on its own. `step <= 1` is the
    /// identity.
    static func downsampledDelays(baseDelays: [TimeInterval], step: Int) -> [TimeInterval] {
        guard step > 1, !baseDelays.isEmpty else { return baseDelays }
        var result: [TimeInterval] = []
        result.reserveCapacity((baseDelays.count + step - 1) / step)
        var index = 0
        while index < baseDelays.count {
            let end = min(index + step, baseDelays.count)
            result.append(baseDelays[index..<end].reduce(0, +))
            index += step
        }
        return result
    }

    /// Per-frame GIF delay, preferring the unclamped value. Defaults to 0.1 s.
    private static func frameDelay(source: CGImageSource, index: Int) -> TimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any],
              let gif = properties[kCGImagePropertyGIFDictionary as String] as? [String: Any] else {
            return 0.1
        }
        if let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double, unclamped > 0 {
            return unclamped
        }
        if let clamped = gif[kCGImagePropertyGIFDelayTime as String] as? Double, clamped > 0 {
            return clamped
        }
        return 0.1
    }
}
