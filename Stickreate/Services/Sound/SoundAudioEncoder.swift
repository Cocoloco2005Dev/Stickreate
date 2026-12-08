import AVFoundation

/// Encodes 48 kHz mono float samples to the two companion containers.
///
/// Opus (Ogg) is the preferred output; AAC in an M4A is the fallback. Both get
/// the same already-trimmed, already-ramped samples from `SoundAudioRenderer`,
/// so the container never changes the audible boundaries.
enum SoundAudioEncoder {
    static let sampleRate: Double = SoundTrimPlan.sampleRate
    static let bitRate = 64_000

    /// M4A/AAC via `AVAudioFile`, which writes compressed packets from a
    /// float-PCM processing format.
    nonisolated static func encodeAAC(
        samples: [Float],
        sampleRate: Double = SoundTrimPlan.sampleRate
    ) throws -> Data {
        guard !samples.isEmpty, sampleRate > 0 else { throw SoundExportError.emptyOutput }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: url)

        try writeAACFile(samples, to: url, sampleRate: sampleRate)

        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else { throw SoundExportError.cannotExport }
            return data
        } catch let error as SoundExportError {
            throw error
        } catch {
            throw SoundExportError.unreadableAudio
        }
    }

    /// Separate function so the `AVAudioFile` is released (and the M4A atom is
    /// written) before the caller reads the file.
    private nonisolated static func writeAACFile(
        _ samples: [Float],
        to url: URL,
        sampleRate: Double
    ) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate
        ]

        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: true
            )
            let format = file.processingFormat
            guard format.channelCount == 1,
                  abs(format.sampleRate - sampleRate) < 1 else {
                throw SoundExportError.cannotExport
            }

            let chunkFrames = 4096
            var offset = 0
            while offset < samples.count {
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
                try file.write(from: buffer)
                offset += count
            }
        } catch let error as SoundExportError {
            throw error
        } catch {
            throw SoundExportError.cannotExport
        }
    }

    /// Ogg Opus via `OpusEncoder`; `nil` means "use the AAC fallback".
    nonisolated static func encodeOpus(
        samples: [Float],
        sampleRate: Double = SoundTrimPlan.sampleRate
    ) -> Data? {
        OpusEncoder.oggOpus(samples: samples, sampleRate: sampleRate)
    }
}
