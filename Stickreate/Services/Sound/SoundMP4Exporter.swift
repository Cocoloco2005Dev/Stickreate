import AVFoundation
import SwiftUI
import UIKit

/// How the MP4's audio track is chosen when the item has a video source.
enum SoundAudioMode: String, CaseIterable, Hashable, Sendable {
    case original
    case replace
    case mute

    var label: String {
        switch self {
        case .original: String(localized: "Original")
        case .replace: String(localized: "Replace")
        case .mute: String(localized: "Mute")
        }
    }
}

/// Solid matte drawn behind transparent pixels, in 0...1 RGB. Default white.
struct SoundMatte: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = SoundMatte(red: 1, green: 1, blue: 1)
    static let black = SoundMatte(red: 0, green: 0, blue: 0)
    static let lightGray = SoundMatte(red: 0.92, green: 0.92, blue: 0.92)

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    init(color: Color) {
        let uiColor = UIColor(color)
        var red: CGFloat = 1
        var green: CGFloat = 1
        var blue: CGFloat = 1
        var alpha: CGFloat = 1
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(red: Double(red), green: Double(green), blue: Double(blue))
    }

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: 1)
    }
}

/// One MP4 export request.
struct SoundMP4Request: Sendable {
    var imageData: Data
    var audioURL: URL?
    /// Duration of the selected audio source, used to clamp the trim.
    var audioDuration: TimeInterval
    /// Trim window on the selected audio source.
    var audioTrim: SoundRange
    /// Silence prefix inside the sticker window; positive = audio starts later.
    var audioOffsetMs: Int = 0
    var duration: TimeInterval = SoundMP4Policy.defaultDuration
    var matte: SoundMatte = .white
    var isMuted: Bool = false
}

/// Writes a square H.264/AAC MP4 with the sticker frames and its sound.
///
/// This is the route that works with WhatsApp's own sticker creator: a square
/// MP4 with audio. It is not a WhatsApp sticker pack and does not claim to be.
enum SoundMP4Exporter {
    static let videoBitRate = 1_500_000
    static let audioBitRate = 64_000

    /// Exports to `outputURL` (or a temp file) and returns the MP4 URL.
    /// Progress is `0...1`; cancellation throws `CancellationError` and removes
    /// the partial file.
    nonisolated static func export(
        _ request: SoundMP4Request,
        to outputURL: URL? = nil,
        onProgress: ((Double) -> Void)? = nil
    ) async throws -> URL {
        let duration = SoundMP4Policy.clampedDuration(request.duration)
        let media = try SoundMP4Media(data: request.imageData)
        let side = SoundMP4Dimensions.side(width: media.pixelWidth, height: media.pixelHeight)
        let fps = SoundMP4Policy.fps(isAnimated: media.isAnimated)
        let targetURL: URL
        if let outputURL {
            targetURL = outputURL
        } else {
            // Own directory: the share-sheet cleanup removes the parent, so it
            // must never be the shared temp root.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("sticker-sound-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            targetURL = directory.appendingPathComponent("sticker-sound").appendingPathExtension("mp4")
        }
        try? FileManager.default.removeItem(at: targetURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: targetURL, fileType: .mp4)
        } catch {
            throw SoundExportError.cannotExport
        }
        writer.shouldOptimizeForNetworkUse = true
        writer.movieFragmentInterval = .invalid

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: videoBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let sourceAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourceAttributes
        )

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: SoundAudioRenderer.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: audioBitRate
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput) else { throw SoundExportError.cannotExport }
        writer.add(videoInput)
        guard writer.canAdd(audioInput) else { throw SoundExportError.cannotExport }
        writer.add(audioInput)

        guard writer.startWriting() else {
            throw writer.error ?? SoundExportError.cannotExport
        }
        writer.startSession(atSourceTime: .zero)

        let plan = SoundTrimPlan.make(
            sourceDuration: request.audioDuration,
            trim: request.audioTrim,
            targetDuration: duration,
            offsetMs: request.audioOffsetMs
        )

        do {
            try await writeVideo(
                media: media,
                side: side,
                fps: fps,
                duration: duration,
                matte: request.matte,
                writer: writer,
                input: videoInput,
                adaptor: adaptor,
                onProgress: onProgress
            )
            videoInput.markAsFinished()

            try await writeAudio(
                plan: plan,
                request: request,
                writer: writer,
                input: audioInput
            )
            audioInput.markAsFinished()

            await finish(writer)
            guard writer.status == .completed else {
                throw writer.error ?? SoundExportError.cannotExport
            }

            let asset = AVURLAsset(url: targetURL)
            let loaded = try await asset.load(.duration)
            try SoundTrimPlan.validateDuration(
                actual: CMTimeGetSeconds(loaded),
                expected: duration
            )
            onProgress?(1)
            return targetURL
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: targetURL)
            throw error
        }
    }

    // MARK: - Video

    private nonisolated static func writeVideo(
        media: SoundMP4Media,
        side: Int,
        fps: Int,
        duration: TimeInterval,
        matte: SoundMatte,
        writer: AVAssetWriter,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        onProgress: ((Double) -> Void)?
    ) async throws {
        let frames = SoundMP4Policy.frameCount(duration: duration, fps: fps)

        for index in 0..<frames {
            if Task.isCancelled { throw CancellationError() }
            if writer.status == .failed {
                throw writer.error ?? SoundExportError.cannotExport
            }
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled { throw CancellationError() }
                if writer.status == .failed {
                    throw writer.error ?? SoundExportError.cannotExport
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard let pool = adaptor.pixelBufferPool else {
                throw SoundExportError.cannotExport
            }
            var optionalBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &optionalBuffer)
                    == kCVReturnSuccess,
                  let pixelBuffer = optionalBuffer else {
                throw SoundExportError.cannotExport
            }

            let time = Double(index) / Double(fps)
            media.render(into: pixelBuffer, side: side, time: time, matte: matte)

            let presentation = CMTime(
                value: CMTimeValue(index),
                timescale: CMTimeScale(fps)
            )
            guard adaptor.append(pixelBuffer, withPresentationTime: presentation) else {
                throw writer.error ?? SoundExportError.cannotExport
            }
            onProgress?(0.9 * Double(index + 1) / Double(frames))
        }
    }

    // MARK: - Audio

    private nonisolated static func writeAudio(
        plan: SoundTrimPlan,
        request: SoundMP4Request,
        writer: AVAssetWriter,
        input: AVAssetWriterInput
    ) async throws {
        let url = request.isMuted ? nil : request.audioURL
        let samples = try SoundAudioRenderer.render(
            url: url,
            plan: plan,
            muted: request.isMuted
        )
        guard !samples.isEmpty,
              let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: SoundAudioRenderer.sampleRate,
                channels: 1,
                interleaved: true
              ) else {
            throw SoundExportError.cannotExport
        }

        let chunkFrames = 1024
        var offset = 0
        while offset < samples.count {
            if Task.isCancelled { throw CancellationError() }
            if writer.status == .failed {
                throw writer.error ?? SoundExportError.cannotExport
            }
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled { throw CancellationError() }
                if writer.status == .failed {
                    throw writer.error ?? SoundExportError.cannotExport
                }
                try await Task.sleep(for: .milliseconds(2))
            }

            let count = min(chunkFrames, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(count)
            ) else {
                throw SoundExportError.cannotExport
            }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress,
                      let channel = buffer.floatChannelData?[0] else { return }
                channel.update(from: base.advanced(by: offset), count: count)
            }

            let presentation = CMTime(
                value: CMTimeValue(offset),
                timescale: CMTimeScale(SoundAudioRenderer.sampleRate)
            )
            guard let sampleBuffer = SoundSampleBuffer.make(
                from: buffer,
                presentationTime: presentation
            ), input.append(sampleBuffer) else {
                throw writer.error ?? SoundExportError.cannotExport
            }
            offset += count
        }
        input.markAsFinished()
    }

    // MARK: - Finish

    private nonisolated static func finish(_ writer: AVAssetWriter) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
    }
}
