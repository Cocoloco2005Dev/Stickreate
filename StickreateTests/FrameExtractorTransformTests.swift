import XCTest
import CoreGraphics
@testable import Stickreate

/// Placement math for the single-pass video reader. This is the regression guard
/// for the upside-down/rotated exports: the track's preferred transform must be
/// baked into the layer transform so the content lands at the canvas origin.
final class FrameExtractorTransformTests: XCTestCase {

    private let accuracy: CGFloat = 0.001

    private func assertMappedAtOrigin(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> FrameExtractor.CanvasPlacement {
        let placement = FrameExtractor.canvasPlacement(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )
        let mapped = CGRect(origin: .zero, size: naturalSize)
            .applying(placement.transform)
        XCTAssertEqual(mapped.minX, 0, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(mapped.minY, 0, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(mapped.width, placement.contentSize.width, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(mapped.height, placement.contentSize.height, accuracy: accuracy, file: file, line: line)
        // Content fits and is centred inside the square canvas.
        XCTAssertGreaterThanOrEqual(placement.contentRect.minX, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(placement.contentRect.minY, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(placement.contentRect.maxX, CGFloat(Limits.canvas), file: file, line: line)
        XCTAssertLessThanOrEqual(placement.contentRect.maxY, CGFloat(Limits.canvas), file: file, line: line)
        return placement
    }

    func testLandscapeIdentityIsLetterboxedCentred() {
        let placement = assertMappedAtOrigin(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity
        )
        XCTAssertEqual(placement.contentSize, CGSize(width: 512, height: 288))
        XCTAssertEqual(placement.contentRect, CGRect(x: 0, y: 112, width: 512, height: 288))
    }

    /// Portrait video is stored landscape with a 90° preferred transform. The
    /// placement must be portrait and start at the origin (not flipped/offset).
    func testPortraitRotationBecomesUprightPortrait() {
        let rotate90 = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let placement = assertMappedAtOrigin(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: rotate90
        )
        XCTAssertEqual(placement.contentSize, CGSize(width: 288, height: 512))
        XCTAssertEqual(placement.contentRect, CGRect(x: 112, y: 0, width: 288, height: 512))
    }

    /// A 180° transform maps the natural rect to a negative origin; the
    /// placement must translate it back so frame row 0 stays at the top.
    func testUpsideDownTransformIsTranslatedToOrigin() {
        let rotate180 = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)
        let placement = assertMappedAtOrigin(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: rotate180
        )
        XCTAssertEqual(placement.contentSize, CGSize(width: 512, height: 288))
        XCTAssertEqual(placement.contentRect, CGRect(x: 0, y: 112, width: 512, height: 288))
    }

    /// Square video fills the canvas.
    func testSquareVideoFillsCanvas() {
        let placement = assertMappedAtOrigin(
            naturalSize: CGSize(width: 1080, height: 1080),
            preferredTransform: .identity
        )
        XCTAssertEqual(placement.contentSize, CGSize(width: 512, height: 512))
        XCTAssertEqual(placement.contentRect, CGRect(x: 0, y: 0, width: 512, height: 512))
    }

    /// Degenerate metadata must not produce a zero or negative render size.
    func testDegenerateSizeFallsBackToFullCanvas() {
        let placement = FrameExtractor.canvasPlacement(
            naturalSize: .zero,
            preferredTransform: .identity
        )
        XCTAssertEqual(placement.contentSize, CGSize(width: 512, height: 512))
        XCTAssertEqual(placement.contentRect, CGRect(x: 0, y: 0, width: 512, height: 512))
    }
}
