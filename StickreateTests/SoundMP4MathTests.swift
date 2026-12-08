import XCTest
@testable import Stickreate

final class SoundMP4MathTests: XCTestCase {
    func testSideNeverUpscalesAndStaysEven() {
        XCTAssertEqual(SoundMP4Dimensions.side(width: 512, height: 512), 512)
        XCTAssertEqual(SoundMP4Dimensions.side(width: 1024, height: 768), 512)
        XCTAssertEqual(SoundMP4Dimensions.side(width: 300, height: 200), 200)
        XCTAssertEqual(SoundMP4Dimensions.side(width: 201, height: 400), 200)
        XCTAssertEqual(SoundMP4Dimensions.side(width: 3, height: 5), 2)
        XCTAssertEqual(SoundMP4Dimensions.side(width: 1, height: 1), 2)
    }

    func testAspectFitRectIsCentred() {
        let square = SoundMP4Dimensions.aspectFitRect(source: CGSize(width: 512, height: 512), side: 512)
        XCTAssertEqual(square, CGRect(x: 0, y: 0, width: 512, height: 512))

        let wide = SoundMP4Dimensions.aspectFitRect(source: CGSize(width: 200, height: 100), side: 512)
        XCTAssertEqual(wide.width, 512, accuracy: 0.001)
        XCTAssertEqual(wide.height, 256, accuracy: 0.001)
        XCTAssertEqual(wide.midX, 256, accuracy: 0.001)
        XCTAssertEqual(wide.midY, 256, accuracy: 0.001)
    }

    func testDurationClamp() {
        XCTAssertEqual(SoundMP4Policy.clampedDuration(5), 5)
        XCTAssertEqual(SoundMP4Policy.clampedDuration(10), 10)
        XCTAssertEqual(SoundMP4Policy.clampedDuration(0.01), 0.1)
        XCTAssertEqual(SoundMP4Policy.clampedDuration(99), 10)
        XCTAssertEqual(SoundMP4Policy.clampedDuration(.nan), 5)
    }

    func testFrameRatePolicy() {
        XCTAssertEqual(SoundMP4Policy.fps(isAnimated: true), 24)
        XCTAssertEqual(SoundMP4Policy.fps(isAnimated: false), 25)
        XCTAssertEqual(SoundMP4Policy.frameCount(duration: 5, fps: 25), 125)
        XCTAssertEqual(SoundMP4Policy.frameCount(duration: 1, fps: 24), 24)
        XCTAssertEqual(SoundMP4Policy.frameCount(duration: 0, fps: 24), 1)
    }

    func testMissingAndShortDelaysBecome100ms() {
        let schedule = SoundFrameSchedule.sanitized([0.05, 0, -1, 0.01])
        XCTAssertEqual(schedule.durations, [0.05, 0.1, 0.1, 0.1])
    }

    func testLastFrameIsClamped() {
        let schedule = SoundFrameSchedule.sanitized([0.05, 0.5])
        XCTAssertEqual(schedule.durations, [0.05, 0.1])
    }

    func testFrameIndexLoops() {
        let schedule = SoundFrameSchedule.sanitized([0.05, 0.05, 0.05])
        XCTAssertEqual(schedule.frameIndex(at: 0), 0)
        XCTAssertEqual(schedule.frameIndex(at: 0.04), 0)
        XCTAssertEqual(schedule.frameIndex(at: 0.06), 1)
        XCTAssertEqual(schedule.frameIndex(at: 0.12), 2)
        XCTAssertEqual(schedule.frameIndex(at: 0.16), 0, "loops after 0.15 s")
    }

    func testFrameIndexHandlesEmptyAndNegativeTimes() {
        XCTAssertEqual(SoundFrameSchedule.sanitized([]).frameIndex(at: 1), 0)
        let schedule = SoundFrameSchedule.sanitized([0.1, 0.2])
        XCTAssertEqual(schedule.frameIndex(at: -0.05), 1)
    }
}
