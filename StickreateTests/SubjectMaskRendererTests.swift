import XCTest
import CoreGraphics
@testable import Stickreate

/// Mask rendering: soft edge via smoothstep after bilinear upscale, mask image
/// creation, and source compositing.
final class SubjectMaskRendererTests: XCTestCase {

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

    private func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    // MARK: - Smoothstep

    func testSmoothstepEndpointsAndMidpoint() {
        XCTAssertEqual(MaskRenderer.smoothstep(0), 0, accuracy: 0.0001)
        XCTAssertEqual(MaskRenderer.smoothstep(0.35), 0, accuracy: 0.0001)
        XCTAssertEqual(MaskRenderer.smoothstep(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(MaskRenderer.smoothstep(0.65), 1, accuracy: 0.0001)
        XCTAssertEqual(MaskRenderer.smoothstep(1), 1, accuracy: 0.0001)
    }

    func testSmoothstepIsMonotonic() {
        var previous = -1.0
        for step in 0...100 {
            let value = MaskRenderer.smoothstep(Double(step) / 100)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }

    // MARK: - Upscale

    func testUpscaleKeepsConstantMaskConstant() {
        let white = MaskRenderer.upscale(
            [UInt8](repeating: 255, count: 16),
            width: 4, height: 4,
            outputWidth: 8, outputHeight: 8
        )
        XCTAssertEqual(white.count, 64)
        XCTAssertTrue(white.allSatisfy { $0 == 255 })

        let black = MaskRenderer.upscale(
            [UInt8](repeating: 0, count: 16),
            width: 4, height: 4,
            outputWidth: 8, outputHeight: 8
        )
        XCTAssertTrue(black.allSatisfy { $0 == 0 })
    }

    func testUpscaleSoftensTheEdgeInsteadOfHardCutting() {
        let output = MaskRenderer.upscale(
            [0, 255],
            width: 2, height: 1,
            outputWidth: 16, outputHeight: 1
        )
        XCTAssertEqual(output.count, 16)
        XCTAssertEqual(output[0], 0)
        XCTAssertEqual(output[15], 255)
        XCTAssertTrue(output.contains { $0 > 0 && $0 < 255 }, "edge should have intermediate alpha")
    }

    func testUpscaleOutputSize() {
        let output = MaskRenderer.upscale(
            [UInt8](repeating: 255, count: 64),
            width: 8, height: 8,
            outputWidth: 4, outputHeight: 4
        )
        XCTAssertEqual(output.count, 16)
    }

    // MARK: - Mask image

    func testMaskImageHasRequestedSize() {
        let bytes = [UInt8](repeating: 255, count: 16)
        let image = MaskRenderer.maskImage(
            bytes: bytes,
            gridWidth: 4,
            gridHeight: 4,
            output: CGSize(width: 8, height: 8)
        )

        XCTAssertNotNil(image)
        guard let image else { return }
        XCTAssertEqual(image.width, 8)
        XCTAssertEqual(image.height, 8)

        let roundTrip = MaskRenderer.grayBytes(from: image, width: 8, height: 8)
        XCTAssertTrue(roundTrip.allSatisfy { $0 == 255 })
    }

    // MARK: - Composite

    func testCompositeUsesMaskAsAlpha() {
        let source = makeImage(width: 4, height: 4)
        // 2×2 grid: left column keeps, right column removes.
        let mask: [UInt8] = [255, 0, 255, 0]

        let output = MaskRenderer.composite(
            source: source,
            maskBytes: mask,
            gridWidth: 2,
            gridHeight: 2,
            output: CGSize(width: 4, height: 4)
        )
        XCTAssertNotNil(output)

        let pixels = rgba(output!, width: 4, height: 4)
        let topLeft = 0
        let topRight = 3 * 4
        XCTAssertEqual(pixels[topLeft + 3], 255, "kept pixel should be opaque")
        XCTAssertEqual(pixels[topRight + 3], 0, "removed pixel should be transparent")
        XCTAssertEqual(pixels[topLeft], 255, "kept pixel should keep its red")
    }

    func testCompositeAspectFitsNonSquareSource() {
        let source = makeImage(width: 2, height: 1)
        let output = MaskRenderer.composite(
            source: source,
            maskBytes: [255, 255],
            gridWidth: 2,
            gridHeight: 1,
            output: CGSize(width: 4, height: 4)
        )

        XCTAssertNotNil(output)
        guard let output else { return }
        let pixels = rgba(output, width: 4, height: 4)
        // 2:1 source in a 4x4 canvas fits as 4x2, centred: rows 0 and 3 are
        // transparent letterbox, rows 1 and 2 are the image.
        let topRowAlpha = pixels[0 * 4 + 3]
        let fittedRowAlpha = pixels[(1 * 4 + 0) * 4 + 3]
        XCTAssertEqual(topRowAlpha, 0)
        XCTAssertEqual(fittedRowAlpha, 255)
    }

    func testModelRenderProducesRequestedSize() {
        let source = makeImage(width: 8, height: 8)
        let model = SubjectMaskModel.fullImage(sourceImage: source, width: 8, height: 8)

        let rendered = model.render(size: 64)

        XCTAssertNotNil(rendered)
        guard let rendered else { return }
        XCTAssertEqual(rendered.width, 64)
        XCTAssertEqual(rendered.height, 64)
    }
}
