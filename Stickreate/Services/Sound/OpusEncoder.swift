import AVFoundation
import AudioToolbox

/// Encodes 48 kHz mono float samples into an Ogg Opus stream.
///
/// `AVAudioConverter` + `kAudioFormatOpus` produce the Opus packets; Apple
/// supplies no Ogg container, so `OggOpusMuxer` wraps them. Every failure path
/// returns `nil` so `SoundAudioEncoder` can fall back to M4A/AAC instead of
/// losing the user's take.
///
/// The samples arrive already trimmed, offset and ramped from
/// `SoundAudioRenderer`, so this file only encodes.
enum OpusEncoder {
    static let sampleRate: Double = 48_000
    static let channels: AVAudioChannelCount = 1
    static let bitRate = 64_000
    private static let maximumPacketBytes = 4_096

    /// Returns a complete `.opus` (Ogg) file, or `nil` when Opus is unavailable.
    nonisolated static func oggOpus(
        samples: [Float],
        sampleRate: Double = OpusEncoder.sampleRate
    ) -> Data? {
        guard !samples.isEmpty, sampleRate > 0 else { return nil }
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ), let pcm = AVAudioPCMBuffer(
            pcmFormat: pcmFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress,
                  let channel = pcm.floatChannelData?[0] else { return }
            channel.update(from: base, count: samples.count)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatOpus,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVEncoderBitRateKey: bitRate
        ]
        guard let opusFormat = AVAudioFormat(settings: settings),
              let converter = AVAudioConverter(from: pcmFormat, to: opusFormat) else {
            return nil
        }

        let estimatedPackets = max(1, Int((Double(samples.count) / (sampleRate * 0.02)).rounded(.up)) + 2)
        let packets = encode(
            pcm: pcm,
            converter: converter,
            format: opusFormat,
            packetCapacity: estimatedPackets
        )
        guard !packets.isEmpty else { return nil }

        return OggOpusMuxer.mux(
            packets: packets,
            channels: UInt8(clamping: Int(channels)),
            inputSampleRate: UInt32(clamping: Int(sampleRate)),
            preSkip: OggOpusMuxer.defaultPreSkip,
            samplesPerPacket: OggOpusMuxer.samplesPerPacket
        )
    }

    /// Feeds the whole PCM buffer once, then drains the converter until it
    /// reports end of stream. Packets are copied out per output buffer.
    private static func encode(
        pcm: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        format: AVAudioFormat,
        packetCapacity: Int
    ) -> [Data] {
        var packets: [Data] = []
        var supplied = false
        var idleRounds = 0
        var rounds = 0

        while rounds < 4096 {
            rounds += 1
            let buffer = AVAudioCompressedBuffer(
                format: format,
                packetCapacity: AVAudioPacketCount(clamping: packetCapacity),
                maximumPacketSize: maximumPacketBytes
            )
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, outStatus in
                if supplied {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return pcm
            }
            if error != nil { return [] }

            let produced = Self.packets(from: buffer)
            packets.append(contentsOf: produced)
            idleRounds = produced.isEmpty ? idleRounds + 1 : 0

            switch status {
            case .endOfStream:
                return packets
            case .error:
                return []
            case .inputRanDry, .haveData:
                if idleRounds >= 2 { return packets }
            @unknown default:
                return []
            }
        }
        return packets
    }

    private static func packets(from buffer: AVAudioCompressedBuffer) -> [Data] {
        let count = Int(buffer.packetCount)
        guard count > 0 else { return [] }
        let base = buffer.data

        if let descriptions = buffer.packetDescriptions {
            return (0..<count).map { index in
                let description = descriptions[index]
                return Data(
                    bytes: base.advanced(by: Int(description.mStartOffset)),
                    count: Int(description.mDataByteSize)
                )
            }
        }
        return [Data(bytes: base, count: Int(buffer.byteLength))]
    }
}
