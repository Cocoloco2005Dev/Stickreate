import AVFoundation

/// Renders a `SoundTrimPlan` into 48 kHz mono float samples.
///
/// This is the one audio path used by the MP4, the Ogg Opus companion and the
/// AAC fallback, so the trim, the optional silence prefix and the 10 ms
/// anti-click ramp cannot drift between them. The editor preview uses the
/// plan's `sourceRange`.
enum SoundAudioRenderer {
    static let sampleRate: Double = SoundTrimPlan.sampleRate

    /// Exactly `plan.outputFrames` mono samples. Silence when muted, when there
    /// is no audio, or when the offset fills the whole target.
    nonisolated static func render(
        url: URL?,
        plan: SoundTrimPlan,
        muted: Bool = false
    ) throws -> [Float] {
        let frames = plan.outputFrames
        guard frames > 0 else { throw SoundExportError.emptyRange }

        var output = [Float](repeating: 0, count: frames)
        guard !muted, let url, plan.audioDuration > 0 else {
            try SoundTrimPlan.validateDuration(
                actual: Double(frames) / sampleRate,
                expected: plan.outputDuration
            )
            return output
        }

        var segment = try readSegment(url: url, plan: plan)
        guard !segment.isEmpty else { throw SoundExportError.unreadableAudio }

        let segmentDuration = Double(segment.count) / sampleRate
        try SoundTrimPlan.validateDuration(
            actual: segmentDuration,
            expected: plan.audioDuration
        )

        if segment.count > plan.insertedAudioFrames {
            segment.removeLast(segment.count - plan.insertedAudioFrames)
        }
        if plan.appliesRamp {
            SoundTrimPlan.applyRampOut(&segment, frames: plan.rampFrames)
        }

        let start = min(plan.insertedSilenceFrames, frames)
        let count = min(segment.count, frames - start)
        if count > 0 {
            output.replaceSubrange(start..<(start + count), with: segment[0..<count])
        }

        try SoundTrimPlan.validateDuration(
            actual: Double(frames) / sampleRate,
            expected: plan.outputDuration
        )
        return output
    }

    /// Reads and resamples the plan's source range to 48 kHz mono.
    private nonisolated static func readSegment(url: URL, plan: SoundTrimPlan) throws -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else {
            throw SoundExportError.unreadableAudio
        }
        let inputFormat = file.processingFormat
        let inputRate = inputFormat.sampleRate
        guard inputRate > 0 else { throw SoundExportError.unreadableAudio }

        let startFrame = AVAudioFramePosition((plan.sourceStart * inputRate).rounded())
        let requested = (plan.audioDuration * inputRate).rounded(.up)
        let remaining = Double(file.length) - Double(startFrame)
        guard remaining > 0, requested > 0 else { return [] }

        let frameCount = AVAudioFrameCount(min(remaining, requested))
        guard frameCount > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            throw SoundExportError.unreadableAudio
        }

        file.framePosition = startFrame
        do {
            try file.read(into: pcm, frameCount: frameCount)
        } catch {
            throw SoundExportError.unreadableAudio
        }
        guard pcm.frameLength > 0 else { return [] }

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw SoundExportError.cannotExport
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int((plan.audioDuration * sampleRate).rounded(.up)))
        var supplied = false
        var rounds = 0

        while rounds < 512 {
            rounds += 1
            let capacity = AVAudioFrameCount(min(Int((plan.audioDuration * sampleRate).rounded(.up)) + 64, 8192))
            guard let chunk = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                break
            }
            var error: NSError?
            let status = converter.convert(to: chunk, error: &error) { _, outStatus in
                if supplied {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return pcm
            }
            if error != nil { throw SoundExportError.cannotExport }

            if let data = chunk.floatChannelData?[0], chunk.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(
                    start: data,
                    count: Int(chunk.frameLength)
                ))
            }

            if status == .endOfStream || status == .error { break }
            if chunk.frameLength == 0 { break }
        }

        return samples
    }
}
