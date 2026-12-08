import Foundation

/// A trim window on a source audio timeline. Pure value type: the waveform
/// trimmer, the video-audio prefill and the exporter all speak this.
struct SoundRange: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval

    var duration: TimeInterval { max(0, end - start) }

    static let empty = SoundRange(start: 0, end: 0)

    var closedRange: ClosedRange<TimeInterval> { start...max(start, end) }
}

/// Pure trim math, independent of AVFoundation so it can be unit-tested.
enum SoundTrimMath {
    /// Smallest window a trimmer lets the user keep.
    static let minSpan: TimeInterval = 0.1

    /// Fits a requested window inside the available audio and the 10 s ceiling.
    ///
    /// - The start is clamped to `0...available`.
    /// - The end is clamped to `start...available`.
    /// - When the window is longer than `maxDuration`, the end moves back, so
    ///   the start is never silently changed.
    static func clamp(
        _ range: SoundRange,
        available: TimeInterval,
        maxDuration: TimeInterval = SoundClip.maxDuration
    ) -> SoundRange {
        let available = max(0, available)
        let limit = max(0, min(maxDuration, SoundClip.maxDuration))
        guard available > 0, limit > 0 else { return .empty }

        let start = min(max(range.start, 0), available)
        var end = min(max(range.end, start), available)
        if end - start > limit {
            end = start + limit
        }
        return SoundRange(start: start, end: end)
    }

    /// The whole usable window, trimmed to the animation length.
    static func initialRange(
        available: TimeInterval,
        maxDuration: TimeInterval = SoundClip.maxDuration
    ) -> SoundRange {
        clamp(
            SoundRange(start: 0, end: max(0, available)),
            available: available,
            maxDuration: maxDuration
        )
    }

    /// Moves the lower edge, keeping the minimum span and the ceiling.
    static func movingStart(
        to proposed: TimeInterval,
        current: SoundRange,
        available: TimeInterval,
        maxDuration: TimeInterval = SoundClip.maxDuration,
        minSpan: TimeInterval = SoundTrimMath.minSpan
    ) -> SoundRange {
        let available = max(0, available)
        let limit = max(0, min(maxDuration, SoundClip.maxDuration))
        guard available > 0, limit > 0 else { return .empty }

        let end = min(max(current.end, 0), available)
        let latestStart = max(0, min(end - minSpan, limit - minSpan, available - minSpan))
        let start = min(max(proposed, 0), max(0, latestStart))
        return clamp(SoundRange(start: start, end: end), available: available, maxDuration: limit)
    }

    /// Moves the upper edge, keeping the minimum span and the ceiling.
    static func movingEnd(
        to proposed: TimeInterval,
        current: SoundRange,
        available: TimeInterval,
        maxDuration: TimeInterval = SoundClip.maxDuration,
        minSpan: TimeInterval = SoundTrimMath.minSpan
    ) -> SoundRange {
        let available = max(0, available)
        let limit = max(0, min(maxDuration, SoundClip.maxDuration))
        guard available > 0, limit > 0 else { return .empty }

        let start = min(max(current.start, 0), available)
        let earliestEnd = min(available, start + minSpan)
        let latestEnd = min(available, start + limit)
        let end = min(max(proposed, earliestEnd), latestEnd)
        return clamp(SoundRange(start: start, end: end), available: available, maxDuration: limit)
    }

    /// Moves the whole window by `delta`, preserving its span.
    static func movingWindow(
        by delta: TimeInterval,
        current: SoundRange,
        available: TimeInterval,
        maxDuration: TimeInterval = SoundClip.maxDuration
    ) -> SoundRange {
        let clamped = clamp(current, available: available, maxDuration: maxDuration)
        let span = clamped.duration
        guard span > 0 else { return clamped }
        let latestStart = max(0, available - span)
        let start = min(max(clamped.start + delta, 0), latestStart)
        return SoundRange(start: start, end: start + span)
    }

    /// `0...1` position of `time` inside `total`, safe for zero-length media.
    static func fraction(of time: TimeInterval, in total: TimeInterval) -> Double {
        guard total > 0, time.isFinite else { return 0 }
        return min(max(time / total, 0), 1)
    }

    /// Seconds for a `0...1` fraction of `total`.
    static func time(forFraction fraction: Double, in total: TimeInterval) -> TimeInterval {
        guard total > 0, fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1) * total
    }
}
