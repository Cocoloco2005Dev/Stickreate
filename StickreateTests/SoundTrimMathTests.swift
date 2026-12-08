import XCTest
@testable import Stickreate

final class SoundTrimMathTests: XCTestCase {
    func testClampFitsInsideAvailableAndCeiling() {
        let range = SoundTrimMath.clamp(
            SoundRange(start: 2, end: 40),
            available: 30,
            maxDuration: 10
        )
        XCTAssertEqual(range.start, 2)
        XCTAssertEqual(range.end, 12)
        XCTAssertEqual(range.duration, 10)
    }

    func testClampMovesStartInsideMedia() {
        let range = SoundTrimMath.clamp(
            SoundRange(start: -4, end: 3),
            available: 2,
            maxDuration: 10
        )
        XCTAssertEqual(range.start, 0)
        XCTAssertEqual(range.end, 2)
    }

    func testClampReturnsEmptyForNoMedia() {
        XCTAssertEqual(
            SoundTrimMath.clamp(SoundRange(start: 1, end: 2), available: 0),
            .empty
        )
    }

    func testInitialRangeUsesTheCeiling() {
        let range = SoundTrimMath.initialRange(available: 25, maxDuration: 5)
        XCTAssertEqual(range.start, 0)
        XCTAssertEqual(range.end, 5)
    }

    func testMovingStartKeepsTheMinimumSpan() {
        let current = SoundRange(start: 1, end: 3)
        let moved = SoundTrimMath.movingStart(to: 2.95, current: current, available: 10)
        XCTAssertEqual(moved.end, 3, accuracy: 0.0001)
        XCTAssertEqual(moved.start, 3 - SoundTrimMath.minSpan, accuracy: 0.0001)
    }

    func testMovingStartCannotMakeTheWindowLongerThanTheCeiling() {
        let current = SoundRange(start: 0, end: 4)
        let moved = SoundTrimMath.movingStart(to: -5, current: current, available: 30, maxDuration: 4)
        XCTAssertEqual(moved.start, 0)
        XCTAssertEqual(moved.end, 4)
    }

    func testMovingEndHonoursAvailableAndCeiling() {
        let current = SoundRange(start: 2, end: 4)
        let moved = SoundTrimMath.movingEnd(to: 50, current: current, available: 9, maxDuration: 3)
        XCTAssertEqual(moved.start, 2)
        XCTAssertEqual(moved.end, 5)
    }

    func testMovingEndCannotCrossTheStart() {
        let current = SoundRange(start: 2, end: 4)
        let moved = SoundTrimMath.movingEnd(to: 0, current: current, available: 10)
        XCTAssertEqual(moved.start, 2)
        XCTAssertEqual(moved.end, 2 + SoundTrimMath.minSpan, accuracy: 0.0001)
    }

    func testMovingWindowPreservesSpanAndStaysInside() {
        let current = SoundRange(start: 1, end: 3)
        let moved = SoundTrimMath.movingWindow(by: 100, current: current, available: 6)
        XCTAssertEqual(moved.duration, 2, accuracy: 0.0001)
        XCTAssertEqual(moved.end, 6, accuracy: 0.0001)

        let back = SoundTrimMath.movingWindow(by: -100, current: current, available: 6)
        XCTAssertEqual(back.start, 0)
        XCTAssertEqual(back.duration, 2, accuracy: 0.0001)
    }

    func testFractionAndTimeMappingAreSafe() {
        XCTAssertEqual(SoundTrimMath.fraction(of: 2, in: 4), 0.5)
        XCTAssertEqual(SoundTrimMath.fraction(of: 9, in: 4), 1)
        XCTAssertEqual(SoundTrimMath.fraction(of: 1, in: 0), 0)
        XCTAssertEqual(SoundTrimMath.time(forFraction: 0.5, in: 4), 2)
        XCTAssertEqual(SoundTrimMath.time(forFraction: 2, in: 4), 4)
        XCTAssertEqual(SoundTrimMath.time(forFraction: 0.5, in: 0), 0)
    }
}

final class SoundWaveformTests: XCTestCase {
    func testEmptySamplesYieldSilence() {
        XCTAssertEqual(
            SoundWaveform.peaks(fromSamples: [], count: 3),
            [0, 0, 0]
        )
    }

    func testZeroCountIsEmpty() {
        XCTAssertTrue(SoundWaveform.peaks(fromSamples: [1, 2], count: 0).isEmpty)
    }

    func testPeaksAreNormalized() {
        let peaks = SoundWaveform.peaks(fromSamples: [0, 0.25, 0, -1, 0, 0.5], count: 2)
        XCTAssertEqual(peaks.count, 2)
        XCTAssertEqual(peaks.max() ?? 0, 1, accuracy: 0.0001)
        XCTAssertEqual(peaks[0], 0.25, accuracy: 0.0001)
        XCTAssertEqual(peaks[1], 1, accuracy: 0.0001)
    }

    func testFewerSamplesThanBucketsStillProducesCountValues() {
        let peaks = SoundWaveform.peaks(fromSamples: [0.5], count: 4)
        XCTAssertEqual(peaks.count, 4)
        XCTAssertEqual(peaks.max() ?? 0, 1, accuracy: 0.0001)
    }

    func testSilenceStaysSilent() {
        XCTAssertEqual(
            SoundWaveform.peaks(fromSamples: [0, 0, 0, 0], count: 2),
            [0, 0]
        )
    }
}
