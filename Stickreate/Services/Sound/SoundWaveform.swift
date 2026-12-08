import AVFoundation

/// Waveform peaks for the trimmer, plus the pure downsampler behind them.
enum SoundWaveform {
    /// Reads at most `maxDuration` seconds and reduces them to `count` peaks in
    /// `0...1`. Throws for an unreadable file so the editor can show the inline
    /// error the spec asks for.
    nonisolated static func peaks(
        from url: URL,
        count: Int = 160,
        maxDuration: TimeInterval = SoundClip.maxDuration
    ) throws -> [Float] {
        guard count > 0 else { return [] }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0 else { return [] }

        let wanted = min(Double(file.length), max(0, maxDuration) * rate)
        let frames = Int(wanted.rounded())
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return []
        }

        file.framePosition = 0
        try file.read(into: buffer, frameCount: AVAudioFrameCount(frames))

        let length = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        guard length > 0, channels > 0, let data = buffer.floatChannelData else { return [] }

        var mono = [Float](repeating: 0, count: length)
        for frame in 0..<length {
            var peak: Float = 0
            for channel in 0..<channels {
                peak = max(peak, abs(data[channel][frame]))
            }
            mono[frame] = peak
        }
        return peaks(fromSamples: mono, count: count)
    }

    /// Reduces samples to `count` normalized peaks. Pure: the tests cover empty
    /// input, short input, silence and the longest-sample-wins rule.
    static func peaks(fromSamples samples: [Float], count: Int) -> [Float] {
        guard count > 0 else { return [] }
        guard !samples.isEmpty else { return Array(repeating: 0, count: count) }

        var result = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let lower = samples.count * index / count
            let upper = max(lower + 1, samples.count * (index + 1) / count)
            var peak: Float = 0
            for sample in samples[lower..<min(upper, samples.count)] {
                peak = max(peak, abs(sample))
            }
            result[index] = peak
        }

        let maximum = result.max() ?? 0
        guard maximum > 0 else { return result }
        return result.map { $0 / maximum }
    }
}
