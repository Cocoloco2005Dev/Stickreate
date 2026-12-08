import XCTest
import CoreGraphics
@testable import Stickreate

/// Grid semantics for the subject mask model: instance union, hit-testing,
/// manual edits with top-left coordinates, and undo/redo.
final class SubjectMaskModelTests: XCTestCase {

    // MARK: - Fixtures

    private func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func mask(width: Int, height: Int, include: (Int, Int) -> Bool) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where include(x, y) {
                bytes[y * width + x] = 255
            }
        }
        return bytes
    }

    private func makeModel(
        width: Int = 8,
        height: Int = 8,
        masks: [Int: [UInt8]] = [:],
        selected: Set<Int> = [],
        source: SubjectMaskModel.Source = .visionInstances,
        outcome: SubjectMaskModel.Outcome = .subjects
    ) -> SubjectMaskModel {
        SubjectMaskModel(
            sourceImage: makeImage(width: width, height: height),
            width: width,
            height: height,
            instanceMasks: masks,
            selected: selected,
            source: source,
            outcome: outcome
        )
    }

    private func fullMaskModel(width: Int = 8, height: Int = 8) -> SubjectMaskModel {
        let full = [UInt8](repeating: 255, count: width * height)
        return makeModel(width: width, height: height, masks: [1: full], selected: [1])
    }

    // MARK: - Instance union and selection

    func testMaskBytesUnionsSelectedInstances() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let right = mask(width: 8, height: 8) { x, _ in x >= 4 }
        let model = makeModel(masks: [1: left, 2: right], selected: [1, 2])

        let bytes = model.maskBytes()
        XCTAssertEqual(bytes[0], 255)
        XCTAssertEqual(bytes[7], 255)
    }

    func testDeselectingAnInstanceRemovesItFromTheMask() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let right = mask(width: 8, height: 8) { x, _ in x >= 4 }
        var model = makeModel(masks: [1: left, 2: right], selected: [1, 2])

        model.setSelected([1])

        let bytes = model.maskBytes()
        XCTAssertEqual(bytes[0], 255)
        XCTAssertEqual(bytes[7], 0)
    }

    func testEmptySelectionRendersNothing() {
        let full = [UInt8](repeating: 255, count: 64)
        let model = makeModel(masks: [1: full], selected: [])
        XCTAssertTrue(model.maskBytes().allSatisfy { $0 == 0 })
    }

    func testToggleUnknownInstanceIsIgnored() {
        var model = fullMaskModel()
        model.toggle(instance: 9)

        XCTAssertEqual(model.selected, [1])
        XCTAssertFalse(model.canUndo)
    }

    func testToggleSelectionUndoRedo() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let right = mask(width: 8, height: 8) { x, _ in x >= 4 }
        var model = makeModel(masks: [1: left, 2: right], selected: [1])

        model.toggle(instance: 2)
        XCTAssertEqual(model.selected, [1, 2])
        XCTAssertEqual(model.maskBytes()[7], 255)

        model.undo()
        XCTAssertEqual(model.selected, [1])
        XCTAssertEqual(model.maskBytes()[7], 0)

        model.redo()
        XCTAssertEqual(model.selected, [1, 2])
        XCTAssertEqual(model.maskBytes()[7], 255)
    }

    // MARK: - Hit testing

    func testHitTestPicksInstanceUnderPoint() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let right = mask(width: 8, height: 8) { x, _ in x >= 4 }
        let model = makeModel(masks: [1: left, 2: right], selected: [1, 2])

        XCTAssertEqual(model.instanceID(atNormalized: CGPoint(x: 0.25, y: 0.5)), 1)
        XCTAssertEqual(model.instanceID(atNormalized: CGPoint(x: 0.75, y: 0.5)), 2)
    }

    func testHitTestReturnsNilOverBackground() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let model = makeModel(masks: [1: left], selected: [1])

        XCTAssertNil(model.instanceID(atNormalized: CGPoint(x: 0.75, y: 0.5)))
    }

    func testHitTestTieGoesToLowestInstanceID() {
        let full = [UInt8](repeating: 255, count: 64)
        let model = makeModel(masks: [2: full, 1: full], selected: [1, 2])

        XCTAssertEqual(model.instanceID(atNormalized: CGPoint(x: 0.5, y: 0.5)), 1)
    }

    func testHitTestClampsNormalizedEdges() {
        let bottomRight = mask(width: 8, height: 8) { x, y in x == 7 && y == 7 }
        let model = makeModel(masks: [1: bottomRight], selected: [1])

        XCTAssertEqual(model.instanceID(atNormalized: CGPoint(x: 1, y: 1)), 1)
        XCTAssertEqual(model.instanceID(atNormalized: CGPoint(x: 4, y: 4)), 1)
    }

    // MARK: - Region edits

    func testRectangleRemoveUsesTopLeftOrigin() {
        var model = fullMaskModel()

        model.apply(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), restoring: false))

        let bytes = model.maskBytes()
        XCTAssertEqual(bytes[0], 0, "top-left pixel should be removed")
        XCTAssertEqual(bytes[7], 255, "top-right pixel should be kept")
        XCTAssertEqual(bytes[7 * 8 + 7], 255, "bottom-right pixel should be kept")
    }

    func testBrushRemovesCenterAndUndoRestores() {
        var model = fullMaskModel()

        model.beginStroke()
        model.stroke(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.5), radius: 0.5, restoring: false)
        model.endStroke()

        var bytes = model.maskBytes()
        XCTAssertEqual(bytes[4 * 8 + 4], 0, "center pixel should be removed")
        XCTAssertEqual(bytes[0], 255, "corner pixel should be kept")

        model.undo()
        bytes = model.maskBytes()
        XCTAssertEqual(bytes[4 * 8 + 4], 255)

        model.redo()
        bytes = model.maskBytes()
        XCTAssertEqual(bytes[4 * 8 + 4], 0)
    }

    func testLassoRemoveFillsPolygon() {
        var model = fullMaskModel()

        model.apply(.lasso(
            [
                CGPoint(x: 0, y: 0),
                CGPoint(x: 0.5, y: 0),
                CGPoint(x: 0.5, y: 1),
                CGPoint(x: 0, y: 1)
            ],
            restoring: false
        ))

        let bytes = model.maskBytes()
        XCTAssertEqual(bytes[0], 0)
        XCTAssertEqual(bytes[3], 0)
        XCTAssertEqual(bytes[4], 255)
        XCTAssertEqual(bytes[7], 255)
    }

    func testUndoRevertsOnlyTheLastEdit() {
        var model = fullMaskModel()

        model.apply(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1), restoring: false))
        model.apply(.rectangle(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), restoring: false))
        XCTAssertTrue(model.maskBytes().allSatisfy { $0 == 0 })

        model.undo()

        let bytes = model.maskBytes()
        XCTAssertEqual(bytes[0], 0, "left half stays removed")
        XCTAssertEqual(bytes[7], 255, "right half is restored")
    }

    func testCancelStrokeRecordsNothing() {
        var model = fullMaskModel()

        model.beginStroke()
        model.stroke(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.5), radius: 0.5, restoring: false)
        model.cancelStroke()

        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(model.maskBytes()[4 * 8 + 4], 255)
    }

    func testInstanceIDsAreSortedAndEmptyForFullImage() {
        let left = mask(width: 8, height: 8) { x, _ in x < 4 }
        let right = mask(width: 8, height: 8) { x, _ in x >= 4 }
        let model = makeModel(masks: [2: right, 1: left], selected: [1, 2])
        XCTAssertEqual(model.instanceIDs, [1, 2])

        let full = SubjectMaskModel.fullImage(sourceImage: makeImage(width: 8, height: 8), width: 8, height: 8)
        XCTAssertTrue(full.instanceIDs.isEmpty)
        XCTAssertNil(full.instanceID(atNormalized: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertEqual(full.outcome, .noSubjects)
        XCTAssertEqual(full.source, .fullImage)
        XCTAssertTrue(full.maskBytes().allSatisfy { $0 == 255 })
    }
}
