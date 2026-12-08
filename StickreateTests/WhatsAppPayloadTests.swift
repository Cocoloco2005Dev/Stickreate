import XCTest
import UIKit
@testable import Stickreate

/// WhatsApp export tests.
///
/// The payload builder is now a nonisolated pure function, so these tests can
/// inspect the exact JSON WhatsApp reads. The pasteboard write is exercised
/// directly; opening `whatsapp://` is the only part left to a device.
@MainActor
final class WhatsAppPayloadTests: XCTestCase {

    private func preview(_ seed: UInt8) -> Data {
        PackTestFixtures.previewPNG(seed)
    }

    private func item(
        kind: StickerKind = .static,
        emojis: [String] = [],
        seed: UInt8
    ) -> StickerItem {
        StickerItem(
            kind: kind,
            emojis: emojis,
            stickerData: kind == .animated ? PackTestFixtures.animatedWebP : PackTestFixtures.staticWebP(seed),
            previewData: preview(seed)
        )
    }

    // MARK: - Validation seam (throws before touching the pasteboard)

    func testExportRejectsMixedPack() {
        let pack = StickerPack(name: "Mixed", stickers: [
            item(seed: 1), item(seed: 2), item(seed: 3),
            item(kind: .animated, seed: 4), item(kind: .animated, seed: 5), item(kind: .animated, seed: 6)
        ])
        XCTAssertThrowsError(try WhatsAppExporter.export(pack)) { error in
            XCTAssertEqual(error as? StickerPack.ValidationError, .mixedKinds)
        }
    }

    func testExportRejectsPackBelowMinimum() {
        let pack = StickerPack(name: "Small", stickers: [item(seed: 1), item(seed: 2)])
        XCTAssertThrowsError(try WhatsAppExporter.export(pack)) { error in
            XCTAssertEqual(error as? StickerPack.ValidationError, .tooFew(Limits.minStickers))
        }
    }

    func testExportRejectsPackOverCap() {
        let pack = StickerPack(
            name: "Big",
            stickers: (0...Limits.maxStickers).map { _ in item(seed: 1) }
        )
        XCTAssertThrowsError(try WhatsAppExporter.export(pack)) { error in
            XCTAssertEqual(error as? StickerPack.ValidationError, .tooMany(Limits.maxStickers))
        }
    }

    func testExportRejectsEmptyPack() {
        XCTAssertThrowsError(try WhatsAppExporter.export(StickerPack(name: "Empty"))) { error in
            XCTAssertTrue(error is WhatsAppExporter.Failure)
        }
    }

    /// A pack whose first preview can't be decoded must be rejected while building
    /// the tray, before any pasteboard/open side effect.
    func testExportRejectsMissingPreviewBeforeBuildingPayload() {
        let bad = StickerItem(kind: .static, stickerData: PackTestFixtures.staticWebP(1), previewData: Data([0x00]))
        XCTAssertThrowsError(
            try WhatsAppExporter.export(
                stickers: [bad, item(seed: 2), item(seed: 3)],
                kind: .static,
                name: "N",
                publisher: "P",
                identifier: "test-identifier"
            )
        ) { error in
            XCTAssertTrue(error is WhatsAppExporter.Failure)
        }
    }

    // MARK: - Payload shape

    func testPayloadHasPerStickerAccessibilityAndEmojiCap() throws {
        let stickers = [
            item(emojis: ["a", "b", "c", "d"], seed: 11),
            item(emojis: ["x"], seed: 22),
            item(seed: 33)
        ]
        let data = try WhatsAppExporter.payload(
            stickers: stickers,
            kind: .static,
            name: "Pack",
            publisher: "T",
            identifier: "pack-id"
        )
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["identifier"] as? String, "pack-id")
        XCTAssertEqual(root["name"] as? String, "Pack")
        XCTAssertEqual(root["publisher"] as? String, "T")
        XCTAssertNil(root["animated_sticker_pack"])

        let tray = try XCTUnwrap(root["tray_image"] as? String)
        let trayData = try XCTUnwrap(Data(base64Encoded: tray))
        XCTAssertTrue(WebPFormat.isPNG(trayData))
        let traySize = try XCTUnwrap(WebPFormat.pixelSize(trayData))
        XCTAssertEqual(traySize.width, Limits.traySize)
        XCTAssertEqual(traySize.height, Limits.traySize)
        XCTAssertLessThanOrEqual(trayData.count, Limits.maxTrayBytes)

        let json = try XCTUnwrap(root["stickers"] as? [[String: Any]])
        XCTAssertEqual(json.count, 3)
        XCTAssertEqual(json[0]["emojis"] as? [String], ["a", "b", "c"])
        XCTAssertEqual(json[0]["accessibility_text"] as? String, "Pack a b c")
        XCTAssertEqual(json[1]["accessibility_text"] as? String, "Pack x")
        XCTAssertEqual(json[2]["accessibility_text"] as? String, "Pack")
        XCTAssertEqual(
            Data(base64Encoded: try XCTUnwrap(json[0]["image_data"] as? String)),
            PackTestFixtures.staticWebP(11)
        )
    }

    func testAnimatedPayloadSetsTheFlag() throws {
        let data = try WhatsAppExporter.payload(
            stickers: [item(kind: .animated, seed: 1), item(kind: .animated, seed: 2), item(kind: .animated, seed: 3)],
            kind: .animated,
            name: "Animated",
            publisher: "T",
            identifier: "animated-id"
        )
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["animated_sticker_pack"] as? Bool, true)
    }

    // MARK: - Pasteboard

    func testPasteboardCarriesTheExactPayload() throws {
        let data = try WhatsAppExporter.payload(
            stickers: [item(seed: 1), item(seed: 2), item(seed: 3)],
            kind: .static,
            name: "Paste",
            publisher: "T",
            identifier: "paste-test"
        )

        WhatsAppExporter.writePasteboard(data)
        defer { UIPasteboard.general.items = [] }

        XCTAssertEqual(
            UIPasteboard.general.data(forPasteboardType: WhatsAppExporter.pasteboardType),
            data
        )
    }

    // MARK: - Per-sticker validation on import-derived packs

    func testPayloadRejectsTooFewStickers() {
        XCTAssertThrowsError(
            try WhatsAppExporter.payload(
                stickers: [item(seed: 1), item(seed: 2)],
                kind: .static,
                name: "N",
                publisher: "P",
                identifier: "id"
            )
        ) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .tooFewStickers = failure { } else {
                XCTFail("expected tooFewStickers, got \(failure)")
            }
        }
    }

    func testPayloadRejectsNonWebPSticker() {
        let jpeg = StickerItem(
            kind: .static,
            stickerData: Data([0xFF, 0xD8, 0xFF, 0xE0]),
            previewData: preview(1)
        )
        XCTAssertThrowsError(try payload(with: [jpeg, item(seed: 2), item(seed: 3)])) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .unsupportedFormat = failure { } else {
                XCTFail("expected unsupportedFormat, got \(failure)")
            }
        }
    }

    func testPayloadRejectsWrongDimensions() {
        let fake = StickerItem(
            kind: .static,
            stickerData: PackTestFixtures.fakeWebP(width: 500, height: 512),
            previewData: preview(1)
        )
        XCTAssertThrowsError(try payload(with: [fake, item(seed: 2), item(seed: 3)])) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .wrongDimensions(500, 512) = failure { } else {
                XCTFail("expected wrongDimensions, got \(failure)")
            }
        }
    }

    func testPayloadRejectsOversizedStaticSticker() {
        var over = PackTestFixtures.staticWebP(1)
        over.append(Data(repeating: 0x00, count: Limits.maxStaticBytes))
        let big = StickerItem(kind: .static, stickerData: over, previewData: preview(1))

        XCTAssertThrowsError(try payload(with: [big, item(seed: 2), item(seed: 3)])) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .stickerTooLarge = failure { } else {
                XCTFail("expected stickerTooLarge, got \(failure)")
            }
        }
    }

    func testPayloadRejectsKindMismatch() {
        // A static WebP inside a pack declared animated.
        XCTAssertThrowsError(try payload(with: [item(seed: 1), item(seed: 2), item(seed: 3)], kind: .animated)) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .kindMismatch = failure { } else {
                XCTFail("expected kindMismatch, got \(failure)")
            }
        }
    }

    func testPayloadRejectsFramesShorterThanEightMilliseconds() {
        let short = PackTestFixtures.fakeAnimatedWebP(width: 512, height: 512, frameMS: 4, frames: 2)
        let sticker = StickerItem(kind: .animated, stickerData: short, previewData: preview(1))

        XCTAssertThrowsError(try payload(with: [sticker, sticker, sticker], kind: .animated)) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .frameTooShort(4) = failure { } else {
                XCTFail("expected frameTooShort, got \(failure)")
            }
        }
    }

    func testPayloadRejectsLongAnimation() {
        let long = PackTestFixtures.fakeAnimatedWebP(width: 512, height: 512, frameMS: 100, frames: 101)
        let sticker = StickerItem(kind: .animated, stickerData: long, previewData: preview(1))

        XCTAssertThrowsError(try payload(with: [sticker, sticker, sticker], kind: .animated)) { error in
            guard let failure = error as? WhatsAppExporter.Failure else {
                return XCTFail("unexpected error \(error)")
            }
            if case .animationTooLong = failure { } else {
                XCTFail("expected animationTooLong, got \(failure)")
            }
        }
    }

    func testPayloadRejectsEmptyIdentifier() throws {
        XCTAssertThrowsError(
            try WhatsAppExporter.payload(
                stickers: [item(seed: 1), item(seed: 2), item(seed: 3)],
                kind: .static,
                name: "N",
                publisher: "P",
                identifier: "###"
            )
        )
    }

    // MARK: - Helpers

    private func payload(with stickers: [StickerItem], kind: StickerKind = .static) throws -> Data {
        try WhatsAppExporter.payload(
            stickers: stickers,
            kind: kind,
            name: "Pack",
            publisher: "T",
            identifier: "identifier"
        )
    }
}
