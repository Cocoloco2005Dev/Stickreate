import CoreGraphics
import Foundation

/// Pure geometry for the square MP4. Never upscales and always lands on an even
/// side so H.264 4:2:0 has whole chroma blocks.
enum SoundMP4Dimensions {
    static let maxSide = 512

    static func side(width: Int, height: Int) -> Int {
        let shortest = min(max(1, width), max(1, height))
        let base = min(maxSide, shortest)
        let even = base - (base % 2)
        return max(2, even)
    }

    /// Aspect-fit inside the square, centred. The rest is the matte.
    static func aspectFitRect(source: CGSize, side: Int) -> CGRect {
        guard source.width > 0, source.height > 0, side > 0 else { return .zero }
        let scale = min(CGFloat(side) / source.width, CGFloat(side) / source.height)
        let width = source.width * scale
        let height = source.height * scale
        return CGRect(
            x: (CGFloat(side) - width) / 2,
            y: (CGFloat(side) - height) / 2,
            width: width,
            height: height
        )
    }
}

/// Frame delays for an animated WebP/GIF, normalized the way the StikSound
/// port expects: missing or sub-20 ms delays become 100 ms, every frame lasts at
/// least 10 ms, and the last frame is clamped to 100 ms.
struct SoundFrameSchedule: Equatable, Sendable {
    static let defaultDelay: TimeInterval = 0.1
    static let minimumDelay: TimeInterval = 0.01
    static let lowDelayThreshold: TimeInterval = 0.02

    var durations: [TimeInterval]

    var totalDuration: TimeInterval { durations.reduce(0, +) }

    static let still = SoundFrameSchedule(durations: [1])

    static func sanitized(_ raw: [TimeInterval]) -> SoundFrameSchedule {
        guard !raw.isEmpty else { return SoundFrameSchedule(durations: []) }

        var values = raw.map { value -> TimeInterval in
            guard value.isFinite, value > 0 else { return defaultDelay }
            if value < lowDelayThreshold { return defaultDelay }
            return max(value, minimumDelay)
        }
        if values.count > 1 {
            let last = values[values.count - 1]
            values[values.count - 1] = min(max(last, minimumDelay), defaultDelay)
        }
        return SoundFrameSchedule(durations: values)
    }

    /// Looping index for a time on the output timeline.
    func frameIndex(at time: TimeInterval) -> Int {
        guard !durations.isEmpty else { return 0 }
        let total = totalDuration
        guard total > 0 else { return 0 }

        var local = time.truncatingRemainder(dividingBy: total)
        if local < 0 { local += total }

        var cursor: TimeInterval = 0
        for (index, duration) in durations.enumerated() {
            cursor += duration
            if local < cursor { return index }
        }
        return durations.count - 1
    }
}

/// MP4 length and frame-rate policy. Stills use 25 fps, motion 24 fps, and the
/// duration is clamped to 100 ms...10 s.
enum SoundMP4Policy {
    static let defaultDuration: TimeInterval = 5
    static let maxDuration: TimeInterval = 10
    static let minDuration: TimeInterval = 0.1
    static let motionFPS = 24
    static let stillFPS = 25

    static func clampedDuration(_ requested: TimeInterval) -> TimeInterval {
        guard requested.isFinite else { return defaultDuration }
        return min(max(requested, minDuration), maxDuration)
    }

    static func fps(isAnimated: Bool) -> Int {
        isAnimated ? motionFPS : stillFPS
    }

    static func frameCount(duration: TimeInterval, fps: Int) -> Int {
        guard fps > 0, duration > 0 else { return 1 }
        return max(1, Int((duration * Double(fps)).rounded()))
    }
}
