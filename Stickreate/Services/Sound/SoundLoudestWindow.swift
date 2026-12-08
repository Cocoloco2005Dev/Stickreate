import AVFoundation

/// Finds the loudest window of audio (5 s or 10 s) so the editor can offer a
/// one-tap "use suggested trim".
///
/// Ported from StikSound's loudest-window algorithm (constants and idea, not
/// code; see docs/legal/THIRD_PARTY.md). The added part is a silence guard:
/// StikSound happily returns a silent window, this returns start 0 and flags it
/// so the UI can say "Mostly silence".
enum SoundLoudestWindow {
    /// Energy is measured over fixed 20 ms blocks.
    static let blockMs = 20
    /// -46 dBFS RMS. Below this the whole window counts as silence.
    static let silenceFloor: Float = 0.005
    /// A later window must beat the best by 0.01% to replace it, so ties keep
    /// the earliest (a deterministic suggestion).
    static let tieTolerance = 1.0001

    struct Result: Equatable, Sendable {
        var startMs: Int
        var leadingSilenceMs: Int
        var isSilent: Bool
        var windowMs: Int

        var startSeconds: TimeInterval { Double(startMs) / 1000 }
        var leadingSilence: TimeInterval { Double(leadingSilenceMs) / 1000 }
    }

    // MARK: - Pure

    /// Suggestion for in-memory mono samples at any sample rate. Pure, so the
    /// sliding window and tie rules are unit-tested without media fixtures.
    static func suggest(samples: [Float], sampleRate: Double, windowMs: Int) -> Result {
        guard !samples.isEmpty, sampleRate > 0, windowMs > 0 else {
            return Result(startMs: 0, leadingSilenceMs: 0, isSilent: true, windowMs: max(0, windowMs))
        }

        let framesPerBlock = max(1, Int((sampleRate * Double(blockMs) / 1000).rounded()))
        let blockCount = max(1, (samples.count + framesPerBlock - 1) / framesPerBlock)
        var sums = [Double](repeating: 0, count: blockCount)
        var counts = [Int](repeating: 0, count: blockCount)
        for (index, sample) in samples.enumerated() {
            let block = index / framesPerBlock
            sums[block] += Double(sample * sample)
            counts[block] += 1
        }
        var meanSquares: [Double] = []
        meanSquares.reserveCapacity(blockCount)
        for index in 0..<blockCount {
            meanSquares.append(sums[index] / Double(max(1, counts[index])))
        }

        let totalMs = Int((Double(samples.count) / sampleRate * 1000).rounded())
        return core(
            meanSquares: meanSquares,
            blockMs: blockMs,
            totalMs: totalMs,
            windowMs: windowMs,
            floor: silenceFloor
        )
    }

    /// Sliding-window core. `meanSquares` is one value per `blockMs` block.
    static func core(
        meanSquares: [Double],
        blockMs: Int,
        totalMs: Int,
        windowMs: Int,
        floor: Float
    ) -> Result {
        let windowMs = max(0, windowMs)
        guard !meanSquares.isEmpty, totalMs > 0, blockMs > 0 else {
            return Result(startMs: 0, leadingSilenceMs: 0, isSilent: true, windowMs: windowMs)
        }

        let leading = leadingSilence(meanSquares, blockMs: blockMs, totalMs: totalMs, floor: floor)
        let blocksInWindow = max(1, min(meanSquares.count, windowMs / blockMs))

        // Audio shorter than the window: the whole clip is the selection.
        if meanSquares.count <= blocksInWindow || totalMs <= windowMs {
            let mean = meanSquares.reduce(0, +) / Double(meanSquares.count)
            return Result(
                startMs: 0,
                leadingSilenceMs: leading,
                isSilent: sqrt(mean) < Double(floor),
                windowMs: windowMs
            )
        }

        var current = meanSquares[0..<blocksInWindow].reduce(0, +)
        var best = current
        var bestStartBlock = 0
        for start in 1...(meanSquares.count - blocksInWindow) {
            current += meanSquares[start + blocksInWindow - 1] - meanSquares[start - 1]
            // Strictly better by the tolerance, so equal windows keep the
            // earliest one.
            if current > best * tieTolerance {
                best = current
                bestStartBlock = start
            }
        }

        let rms = sqrt(best / Double(blocksInWindow))
        let isSilent = rms < Double(floor)
        let startMs = isSilent
            ? 0
            : min(bestStartBlock * blockMs, max(0, totalMs - windowMs))

        return Result(
            startMs: startMs,
            leadingSilenceMs: leading,
            isSilent: isSilent,
            windowMs: windowMs
        )
    }

    private static func leadingSilence(
        _ meanSquares: [Double],
        blockMs: Int,
        totalMs: Int,
        floor: Float
    ) -> Int {
        for (index, mean) in meanSquares.enumerated() where sqrt(mean) >= Double(floor) {
            return min(index * blockMs, totalMs)
        }
        return totalMs
    }

    // MARK: - File

    /// Streams the file in chunks, so a long recording never sits in memory.
    nonisolated static func suggest(for url: URL, windowMs: Int) throws -> Result {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0 else { throw SoundExportError.unreadableAudio }

        let framesPerBlock = max(1, Int((rate * Double(blockMs) / 1000).rounded()))
        let channels = max(1, Int(format.channelCount))
        let chunkFrames = 8192

        var sums: [Double] = []
        var counts: [Int] = []
        var pendingSum: Double = 0
        var pendingCount = 0

        file.framePosition = 0
        while true {
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(chunkFrames)
            ) else {
                throw SoundExportError.unreadableAudio
            }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(chunkFrames))
            let length = Int(buffer.frameLength)
            if length == 0 { break }
            guard let data = buffer.floatChannelData else { throw SoundExportError.unreadableAudio }

            for frame in 0..<length {
                var energy: Float = 0
                for channel in 0..<channels {
                    let value = data[channel][frame]
                    energy += value * value
                }
                pendingSum += Double(energy) / Double(channels)
                pendingCount += 1
                if pendingCount == framesPerBlock {
                    sums.append(pendingSum)
                    counts.append(pendingCount)
                    pendingSum = 0
                    pendingCount = 0
                }
            }
        }
        if pendingCount > 0 {
            sums.append(pendingSum)
            counts.append(pendingCount)
        }

        var meanSquares: [Double] = []
        meanSquares.reserveCapacity(sums.count)
        for (sum, count) in zip(sums, counts) {
            meanSquares.append(sum / Double(max(1, count)))
        }
        let totalMs = Int((Double(file.length) / rate * 1000).rounded())
        return core(
            meanSquares: meanSquares,
            blockMs: blockMs,
            totalMs: totalMs,
            windowMs: windowMs,
            floor: silenceFloor
        )
    }
}
