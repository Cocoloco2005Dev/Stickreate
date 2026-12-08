import XCTest
@testable import Stickreate

final class SoundTrimPlanTests: XCTestCase {
    func testTargetCutsTheTrimAndRamps() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 20,
            trim: SoundRange(start: 2, end: 8),
            targetDuration: 5
        )
        XCTAssertEqual(plan.sourceStart, 2, accuracy: 0.0001)
        XCTAssertEqual(plan.sourceEnd, 7, accuracy: 0.0001)
        XCTAssertEqual(plan.audioDuration, 5, accuracy: 0.0001)
        XCTAssertEqual(plan.outputDuration, 5, accuracy: 0.0001)
        XCTAssertEqual(plan.outputFrames, 240_000)
        XCTAssertEqual(plan.insertedSilenceFrames, 0)
        XCTAssertEqual(plan.insertedAudioFrames, 240_000)
        XCTAssertEqual(plan.rampFrames, 480)
        XCTAssertTrue(plan.appliesRamp)
    }

    func testShortTrimPadsSilenceAndRampsAtTheCut() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 20,
            trim: SoundRange(start: 2, end: 4),
            targetDuration: 5
        )
        XCTAssertEqual(plan.audioDuration, 2, accuracy: 0.0001)
        XCTAssertEqual(plan.insertedAudioFrames, 96_000)
        XCTAssertEqual(plan.outputFrames, 240_000)
        XCTAssertTrue(plan.appliesRamp, "the trim ends before the source does")
    }

    func testOffsetInsertsSilenceAndShortensAudio() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 20,
            trim: SoundRange(start: 2, end: 8),
            targetDuration: 5,
            offsetMs: 500
        )
        XCTAssertEqual(plan.offset, 0.5, accuracy: 0.0001)
        XCTAssertEqual(plan.insertedSilenceFrames, 24_000)
        XCTAssertEqual(plan.insertedAudioFrames, 216_000)
        XCTAssertEqual(plan.audioDuration, 4.5, accuracy: 0.0001)
        XCTAssertTrue(plan.appliesRamp)
    }

    func testOffsetPastTheTargetLeavesSilence() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 20,
            trim: SoundRange(start: 0, end: 4),
            targetDuration: 5,
            offsetMs: 6000
        )
        XCTAssertEqual(plan.offset, 5, accuracy: 0.0001)
        XCTAssertEqual(plan.audioDuration, 0, accuracy: 0.0001)
        XCTAssertEqual(plan.insertedAudioFrames, 0)
        XCTAssertFalse(plan.appliesRamp)
    }

    func testNaturalSourceEndDoesNotRamp() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 10,
            trim: SoundRange(start: 0, end: 10),
            targetDuration: 10
        )
        XCTAssertEqual(plan.sourceEnd, 10, accuracy: 0.0001)
        XCTAssertFalse(plan.appliesRamp)
    }

    func testTrimEndingBeforeSourceRamps() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 10,
            trim: SoundRange(start: 0, end: 5),
            targetDuration: 10
        )
        XCTAssertTrue(plan.appliesRamp)
    }

    func testRampFramesScaleWithSampleRate() {
        let plan = SoundTrimPlan.make(
            sourceDuration: 10,
            trim: SoundRange(start: 0, end: 5),
            targetDuration: 5,
            sampleRate: 1000
        )
        XCTAssertEqual(plan.rampFrames, 10)
    }

    func testDurationToleranceThrows() {
        XCTAssertNoThrow(try SoundTrimPlan.validateDuration(actual: 5.04, expected: 5))
        XCTAssertThrowsError(try SoundTrimPlan.validateDuration(actual: 5.2, expected: 5)) { error in
            guard case SoundExportError.durationOutOfTolerance = error else {
                return XCTFail("wrong error: \(error)")
            }
        }
    }

    func testRampOutReachesZeroWithoutTouchingTheStart() {
        var samples = [Float](repeating: 1, count: 480)
        SoundTrimPlan.applyRampOut(&samples, frames: 480)
        XCTAssertEqual(samples[0], 1, accuracy: 0.0001)
        XCTAssertEqual(samples[239], 0.5, accuracy: 0.002)
        XCTAssertEqual(samples[479], 0, accuracy: 0.0001)
        for index in 1..<samples.count {
            XCTAssertLessThanOrEqual(samples[index], samples[index - 1] + 0.0001)
        }
    }

    func testRampOutIgnoresShortInput() {
        var samples: [Float] = [1, 1, 1]
        SoundTrimPlan.applyRampOut(&samples, frames: 480)
        XCTAssertEqual(samples, [1, 1, 1])
    }
}
