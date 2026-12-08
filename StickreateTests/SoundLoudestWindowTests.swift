import XCTest
@testable import Stickreate

final class SoundLoudestWindowTests: XCTestCase {
    private let rate: Double = 1000
    private let blockFrames = 20

    /// Builds `[(duration, amplitude)]` segments at 1 kHz.
    private func samples(_ segments: [(duration: Double, amplitude: Float)]) -> [Float] {
        var result: [Float] = []
        for segment in segments {
            let frames = Int((segment.duration * rate).rounded())
            result.append(contentsOf: [Float](repeating: segment.amplitude, count: frames))
        }
        return result
    }

    func testFindsTheLoudWindow() {
        let audio = samples([
            (2, 0.002),
            (1, 0.5),
            (2, 0.002)
        ])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.startMs, 2000)
        XCTAssertFalse(result.isSilent)
    }

    func testTiesKeepTheEarliestWindow() {
        let audio = samples([
            (1, 0.002),
            (0.5, 0.5),
            (0.5, 0.002),
            (0.5, 0.5)
        ])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.startMs, 1000)
    }

    func testSilenceReturnsStartZero() {
        let audio = samples([(2, 0.001)])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.startMs, 0)
        XCTAssertTrue(result.isSilent)
        XCTAssertEqual(result.leadingSilenceMs, 2000)
    }

    func testShortAudioReturnsWholeClip() {
        let audio = samples([(0.3, 0.5)])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.startMs, 0)
        XCTAssertFalse(result.isSilent)
    }

    func testLeadingSilenceIsMeasured() {
        let audio = samples([(0.4, 0.001), (0.6, 0.5)])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.leadingSilenceMs, 400)
        XCTAssertEqual(result.startSeconds, 0.4, accuracy: 0.001)
    }

    func testStartIsClampedToTheTail() {
        let audio = samples([(0.6, 0.001), (0.4, 0.5)])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 500)
        XCTAssertEqual(result.startMs, 500)
    }

    func testTenSecondWindow() {
        let audio = samples([(4, 0.5), (2, 0.001), (4, 0.5)])
        let result = SoundLoudestWindow.suggest(samples: audio, sampleRate: rate, windowMs: 10_000)
        XCTAssertEqual(result.startMs, 0)
        XCTAssertEqual(result.windowMs, 10_000)
    }

    func testEmptySamplesAreSilent() {
        let result = SoundLoudestWindow.suggest(samples: [], sampleRate: rate, windowMs: 5000)
        XCTAssertTrue(result.isSilent)
        XCTAssertEqual(result.startMs, 0)
    }

    func testBlockFloorIsSixteenBitFriendly() {
        // 0.004 is below the 0.005 floor; 0.006 is above it.
        let below = SoundLoudestWindow.suggest(
            samples: samples([(1, 0.004)]),
            sampleRate: rate,
            windowMs: 500
        )
        XCTAssertTrue(below.isSilent)

        let above = SoundLoudestWindow.suggest(
            samples: samples([(1, 0.006)]),
            sampleRate: rate,
            windowMs: 500
        )
        XCTAssertFalse(above.isSilent)
    }
}
