import XCTest
@testable import Stickreate

/// Unit tests for the pure size-model policy that drives the animated WebP
/// encode ladder: encode once, predict how many frames fit, re-encode once.
/// No encoding, no images.
final class StickerEncodeLadderTests: XCTestCase {

    // MARK: - fittedFrameCount

    /// A payload that already fits keeps every frame.
    func testFittingPayloadKeepsAllFrames() {
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 120, encodedBytes: 400_000, budget: 480 * 1024),
            120
        )
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 120, encodedBytes: 480 * 1024, budget: 480 * 1024),
            120
        )
    }

    /// Bytes scale linearly with frame count: 120 frames at 1 MiB predict 56 at
    /// the 480 KB target.
    func testPredictionScalesWithBytes() {
        let fitted = StickerEncoder.fittedFrameCount(
            currentCount: 120,
            encodedBytes: 1_048_576,
            budget: 480 * 1024
        )
        XCTAssertEqual(fitted, 56)
    }

    /// The prediction never drops below the motion floor.
    func testPredictionClampsToFloor() {
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 100, encodedBytes: 100_000_000, budget: 480 * 1024),
            StickerEncoder.minAnimatedFrames
        )
    }

    /// The prediction never exceeds the input frame count.
    func testPredictionNeverIncreasesFrames() {
        for bytes in [481 * 1024, 600_000, 2_000_000] {
            XCTAssertLessThanOrEqual(
                StickerEncoder.fittedFrameCount(currentCount: 60, encodedBytes: bytes, budget: 480 * 1024),
                60
            )
        }
    }

    /// A clip already at the floor is returned unchanged (quality steps handle it).
    func testAtFloorReturnsUnchanged() {
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 8, encodedBytes: 10_000_000, budget: 480 * 1024),
            8
        )
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 5, encodedBytes: 10_000_000, budget: 480 * 1024),
            5
        )
    }

    /// A zero budget (test failure path) must not divide by zero or shrink frames.
    func testNonPositiveBudgetIsIdentity() {
        XCTAssertEqual(
            StickerEncoder.fittedFrameCount(currentCount: 30, encodedBytes: 1000, budget: 0),
            30
        )
    }

    // MARK: - resampleIndices

    /// Requesting the full count returns every source index.
    func testResampleFullCountKeepsEveryIndex() {
        XCTAssertEqual(StickerEncoder.resampleIndices(sourceCount: 5, count: 5), [0, 1, 2, 3, 4])
    }

    /// A smaller count picks evenly spaced, strictly ascending, in-range indices.
    func testResampleDescendsEvenly() {
        let indices = StickerEncoder.resampleIndices(sourceCount: 10, count: 4)
        XCTAssertEqual(indices.count, 4)
        XCTAssertEqual(indices.first, 0)
        XCTAssertEqual(indices, indices.sorted())
        XCTAssertEqual(Set(indices).count, indices.count)
        XCTAssertTrue(indices.allSatisfy { $0 >= 0 && $0 < 10 })
    }

    /// More output frames than source frames keeps the source length.
    func testResampleNeverInventsFrames() {
        XCTAssertEqual(StickerEncoder.resampleIndices(sourceCount: 3, count: 10), [0, 1, 2])
    }

    /// Degenerate inputs report no frames.
    func testResampleDegenerate() {
        XCTAssertTrue(StickerEncoder.resampleIndices(sourceCount: 0, count: 5).isEmpty)
        XCTAssertTrue(StickerEncoder.resampleIndices(sourceCount: 5, count: 0).isEmpty)
    }
}
