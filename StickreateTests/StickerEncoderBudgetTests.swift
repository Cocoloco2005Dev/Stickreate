import XCTest
import UIKit
@testable import Stickreate

final class StickerEncoderBudgetTests: XCTestCase {

    private func solidImage(_ color: UIColor, size: CGFloat = 512) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            color.setFill()
            context.fill(bounds)
        }
    }

    /// Incompressible 512×512 RGB noise (deterministic), to exercise the low end
    /// of the quality/frame ladder.
    private func noiseImage(seed: UInt64, size: CGFloat = 512) -> UIImage {
        let width = Int(size)
        let height = Int(size)
        var rng = SplitMix64(seed: seed)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            bytes[offset] = UInt8(truncatingIfNeeded: rng.next())
            bytes[offset + 1] = UInt8(truncatingIfNeeded: rng.next())
            bytes[offset + 2] = UInt8(truncatingIfNeeded: rng.next())
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return solidImage(.black, size: size)
        }
        return UIImage(cgImage: cgImage)
    }

    private struct SplitMix64 {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testStaticSolidImageEncodesWithinBudget() {
        let data = StickerEncoder.staticSticker(from: solidImage(.systemRed))
        XCTAssertNotNil(data)
        XCTAssertLessThanOrEqual(data?.count ?? .max, Limits.maxStaticBytes)
    }

    /// Worst-case static input: incompressible 512×512 noise. The static path has
    /// no frame-budget to drop, only the quality ladder (1.0 → 0.30), so unlike
    /// the animated path it may legitimately fail to reach the cap and return
    /// `nil`. The guaranteed invariant is that it never returns an over-budget
    /// payload.
    func testStaticImageNeverExceedsBudget() {
        let data = StickerEncoder.staticSticker(from: noiseImage(seed: 0xDEAD_BEEF))
        if let data {
            XCTAssertLessThanOrEqual(data.count, Limits.maxStaticBytes)
        }
    }

    func testAnimatedSolidFramesEncodeWithinBudget() {
        let frames = [
            Frame(image: solidImage(.systemRed), duration: 0.1),
            Frame(image: solidImage(.systemGreen), duration: 0.1),
            Frame(image: solidImage(.systemBlue), duration: 0.1)
        ]
        let data = StickerEncoder.animatedSticker(from: frames)
        XCTAssertNotNil(data)
        XCTAssertLessThanOrEqual(data?.count ?? .max, Limits.maxAnimatedBytes)
    }

    func testAnimatedStickerRejectsFewerThanTwoFrames() {
        XCTAssertNil(StickerEncoder.animatedSticker(from: []))
        XCTAssertNil(
            StickerEncoder.animatedSticker(from: [Frame(image: solidImage(.systemRed), duration: 0.1)])
        )
    }

    /// Forces the animated failure path with a zero byte budget and asserts the
    /// encoder never claims completion: no reported fraction may be 1.0.
    func testFailureNeverReportsOne() {
        let frames = [
            Frame(image: solidImage(.systemRed), duration: 0.1),
            Frame(image: solidImage(.systemGreen), duration: 0.1),
            Frame(image: solidImage(.systemBlue), duration: 0.1)
        ]
        var fractions: [Double] = []
        let data = StickerEncoder.animatedSticker(
            from: frames,
            byteBudget: 0,
            onProgress: { fractions.append($0) }
        )
        XCTAssertNil(data, "a zero budget must never fit a payload")
        XCTAssertFalse(fractions.isEmpty, "the failure path should still report in-flight progress")
        XCTAssertFalse(fractions.contains(1.0), "failure must never report 1.0; got \(fractions)")
        XCTAssertTrue(fractions.allSatisfy { $0 <= 0.999 })
    }

    /// A frame that is already a 512×512 `.up` canvas must be reused, not redrawn
    /// (the pass-through that keeps a single resident frame set).
    func testAlreadyCanvasFrameIsPassedThroughUnredrawn() {
        let image = solidImage(.systemRed, size: 512)
        let frames = [
            Frame(image: image, duration: 0.1),
            Frame(image: image, duration: 0.1)
        ]
        let prepared = StickerEncoder.preparedFramesForTesting(frames)
        XCTAssertEqual(prepared.count, frames.count)
        XCTAssertTrue(
            prepared[0].image === image,
            "an already-512×512 upright frame must be passed through, not redrawn"
        )
    }

    /// Motion-heavy, incompressible input must never return an over-budget
    /// payload. Under the preserve-frames policy the encoder prefers lowering
    /// quality to dropping below `minFramesLastResort` frames, so a 512×512 noise
    /// clip may legitimately not fit the 480 KB target — in that case it must
    /// fail cleanly (no fake 100%) rather than collapse to a couple of frames.
    func testNoisyFrameSetFitsOrFailsCleanly() {
        let frames = (0..<10).map { index in
            Frame(image: noiseImage(seed: UInt64(index) + 1), duration: 0.1)
        }
        var fractions: [Double] = []
        let data = StickerEncoder.animatedSticker(
            from: frames,
            onProgress: { fractions.append($0) }
        )
        guard let data else {
            XCTAssertFalse(fractions.contains(1.0), "a failed noisy encode must never report 1.0")
            XCTAssertTrue(fractions.allSatisfy { $0 <= 0.999 })
            return
        }
        XCTAssertLessThanOrEqual(data.count, Limits.maxAnimatedBytes)
        // If it did fit, it must meet the 480 KB target, not just the 500 KB cap.
        XCTAssertLessThanOrEqual(data.count, 480 * 1024)
    }

    /// A payload that fits on the first probe must not be re-encoded. This is
    /// the whole point of the size model: one encode for the easy case.
    func testFittingProbeUsesASingleEncode() {
        let frames = [
            Frame(image: solidImage(.systemRed), duration: 0.1),
            Frame(image: solidImage(.systemGreen), duration: 0.1),
            Frame(image: solidImage(.systemBlue), duration: 0.1)
        ]
        var attempts: [(Int, Int, Float, Int)] = []
        let data = StickerEncoder.animatedSticker(
            from: frames,
            onAttempt: { attempts.append(($0, $1, $2, $3)) }
        )
        XCTAssertNotNil(data)
        XCTAssertEqual(attempts.count, 1, "a fitting payload must stop after the probe")
        XCTAssertEqual(attempts.first?.0 ?? -1, 1)
        XCTAssertEqual(attempts.first?.2 ?? -1, StickerEncoder.animatedProbeQuality)
    }

    /// The ladder is bounded: even when every attempt overflows it never runs
    /// more than four encodes, and each one gets smaller or cheaper.
    func testEncodeLadderIsBounded() {
        let frames = (0..<20).map { index in
            Frame(image: noiseImage(seed: UInt64(index) + 100), duration: 0.1)
        }
        var attempts: [(Int, Int, Float, Int)] = []
        let data = StickerEncoder.animatedSticker(
            from: frames,
            onAttempt: { attempts.append(($0, $1, $2, $3)) }
        )
        XCTAssertLessThanOrEqual(attempts.count, 4)
        if !attempts.isEmpty {
            XCTAssertEqual(attempts.map { $0.0 }, Array(1...attempts.count))
        }
        guard let data else { return }
        XCTAssertLessThanOrEqual(data.count, Limits.maxAnimatedBytes)
    }

    /// A frame carrying straight RGBA keeps the payload and builds a same-sized,
    /// upright image without a second buffer.
    func testRGBAPayloadBuildsCanvasFrame() {
        let side = 8
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for offset in stride(from: 3, to: bytes.count, by: 4) {
            bytes[offset] = 255
        }
        let rgab = FrameRGBA(width: side, height: side, bytes: Data(bytes))
        guard let frame = Frame(rgba: rgab, duration: 0.05) else {
            return XCTFail("a well-formed RGBA payload must build a frame")
        }
        XCTAssertEqual(frame.image.size, CGSize(width: CGFloat(side), height: CGFloat(side)))
        XCTAssertEqual(frame.rgba?.bytes.count, bytes.count)

        let bad = FrameRGBA(width: side, height: side, bytes: Data(bytes.dropLast()))
        XCTAssertNil(Frame(rgba: bad, duration: 0.05), "a short payload must be rejected")
    }
}
