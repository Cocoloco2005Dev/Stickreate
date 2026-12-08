import Foundation

/// One trim plan for every consumer: the editor's preview and both exporters.
///
/// It resolves the source range once, inserts the optional silence prefix
/// (`audioOffsetMs`), limits the audio to the target duration and decides where
/// the 10 ms anti-click ramp goes. Keeping this pure is what makes the preview
/// and the MP4/Ogg outputs agree on the boundaries.
struct SoundTrimPlan: Equatable, Sendable {
    static let rampMs = 10
    static let sampleRate: Double = 48_000
    /// ±50 ms is the acceptance window for a trimmed clip.
    static let durationTolerance: TimeInterval = 0.05

    var sourceStart: TimeInterval
    var sourceEnd: TimeInterval
    /// Exact target length, quantized to whole frames.
    var outputDuration: TimeInterval
    var offset: TimeInterval
    var audioDuration: TimeInterval
    var insertedSilenceFrames: Int
    var insertedAudioFrames: Int
    var rampFrames: Int
    var appliesRamp: Bool
    var outputFrames: Int

    var sourceRange: SoundRange { SoundRange(start: sourceStart, end: sourceEnd) }

    /// Builds the plan.
    ///
    /// - `trim` is on the source timeline (a `SoundRange`).
    /// - `targetDuration` is the sticker length (5/10 s for the MP4, the trim
    ///   length for the companion audio).
    /// - `offsetMs` is a silence prefix; positive means the audio starts later.
    static func make(
        sourceDuration: TimeInterval,
        trim: SoundRange,
        targetDuration: TimeInterval,
        offsetMs: Int = 0,
        maxDuration: TimeInterval = SoundClip.maxDuration,
        sampleRate: Double = SoundTrimPlan.sampleRate
    ) -> SoundTrimPlan {
        let rate = max(1, sampleRate)
        let limit = min(max(maxDuration, 0), SoundClip.maxDuration)
        let source = max(0, sourceDuration)
        let target = min(max(targetDuration, 0.1), max(0.1, limit))
        let clampedTrim = SoundTrimMath.clamp(trim, available: source, maxDuration: limit)

        let offset = min(max(Double(offsetMs) / 1000, 0), target)
        let availableForAudio = max(0, target - offset)
        let sourceAvailable = max(0, source - clampedTrim.start)
        let audio = min(clampedTrim.duration, min(availableForAudio, sourceAvailable))
        let sourceEnd = clampedTrim.start + audio

        let outputFrames = max(1, Int((target * rate).rounded()))
        let insertedSilenceFrames = min(outputFrames, Int((offset * rate).rounded()))
        let insertedAudioFrames = min(
            outputFrames - insertedSilenceFrames,
            Int((audio * rate).rounded())
        )
        let rampFrames = min(insertedAudioFrames, Int((Double(rampMs) / 1000 * rate).rounded()))

        // Ramp only when the audio is artificially cut: the trim ends before the
        // source ends, or the target cuts the audio. A natural end keeps its
        // waveform intact.
        let cutByTarget = audio < clampedTrim.duration - 0.0005
        let cutBySource = sourceEnd < source - 0.005
        let appliesRamp = insertedAudioFrames > 1 && rampFrames > 1 && (cutByTarget || cutBySource)

        return SoundTrimPlan(
            sourceStart: clampedTrim.start,
            sourceEnd: sourceEnd,
            outputDuration: Double(outputFrames) / rate,
            offset: offset,
            audioDuration: audio,
            insertedSilenceFrames: insertedSilenceFrames,
            insertedAudioFrames: insertedAudioFrames,
            rampFrames: rampFrames,
            appliesRamp: appliesRamp,
            outputFrames: outputFrames
        )
    }

    /// Throws the typed duration error when a rendered clip misses its target by
    /// more than 50 ms.
    static func validateDuration(
        actual: TimeInterval,
        expected: TimeInterval,
        tolerance: TimeInterval = durationTolerance
    ) throws {
        guard abs(actual - expected) <= tolerance else {
            throw SoundExportError.durationOutOfTolerance(actual: actual, expected: expected)
        }
    }

    /// Linear ramp-out over the last `frames` samples. The first ramp sample is
    /// untouched, the last is zero. Pure, tested.
    static func applyRampOut(_ samples: inout [Float], frames: Int) {
        guard frames > 1, samples.count >= frames else { return }
        let start = samples.count - frames
        let divisor = Float(frames - 1)
        for index in 0..<frames {
            samples[start + index] *= Float(frames - index - 1) / divisor
        }
    }
}
