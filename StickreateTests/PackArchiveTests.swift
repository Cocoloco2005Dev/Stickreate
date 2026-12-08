import XCTest
import UIKit
@testable import Stickreate

final class PackArchiveTests: XCTestCase {

    private func preview(_ seed: UInt8) -> Data {
        PackTestFixtures.previewPNG(seed)
    }

    private func sticker(_ seed: UInt8) -> StickerItem {
        StickerItem(
            kind: .static,
            emojis: ["😀", "🎉"],
            stickerData: PackTestFixtures.staticWebP(seed),
            previewData: preview(seed)
        )
    }

    private func animatedSticker() -> StickerItem {
        StickerItem(
            kind: .animated,
            stickerData: PackTestFixtures.animatedWebP,
            previewData: preview(1)
        )
    }

    func testExportedDataIsAZip() throws {
        let pack = StickerPack(name: "Test Pack", stickers: [sticker(1), sticker(2), sticker(3)])
        let data = try PackArchive.exportData(pack)
        XCTAssertEqual(data.prefix(2), Data([0x50, 0x4B]))
    }

    func testExportImportRoundTripsPackAndStickerBytes() throws {
        let pack = StickerPack(
            name: "Test Pack",
            publisher: "Unit Tests",
            stickers: [sticker(1), sticker(2), sticker(3)],
            folder: "Favorites"
        )

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.name, "Test Pack")
        XCTAssertEqual(imported.publisher, "Unit Tests")
        XCTAssertNil(imported.folder) // the ZIP manifest carries no folder
        XCTAssertEqual(imported.stickers.count, 3)
        XCTAssertEqual(imported.kind, .static)
        XCTAssertEqual(imported.stickers.map(\.emojis), [["😀", "🎉"], ["😀", "🎉"], ["😀", "🎉"]])
        XCTAssertEqual(imported.stickers.map(\.stickerData), pack.stickers.map(\.stickerData))
        XCTAssertTrue(imported.stickers.allSatisfy { !$0.previewData.isEmpty })
    }

    func testImportedStickersAreNotReEditable() throws {
        let pack = StickerPack(name: "Test Pack", stickers: [sticker(1), sticker(2), sticker(3)])
        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))
        XCTAssertTrue(imported.stickers.allSatisfy { $0.source == nil })
    }

    func testImportThrowsOnMalformedData() {
        XCTAssertThrowsError(try PackArchive.importPack(from: Data("not json".utf8)))
    }

    func testLegacyJSONStillImports() throws {
        let legacy = """
        {"format":"stickreate.pack","version":1,"name":"Legacy","publisher":"Old",
         "stickers":[{"kind":"static","emojis":["😀"],
         "sticker":"\(PackTestFixtures.staticWebP(7).base64EncodedString())",
         "preview":"\(preview(9).base64EncodedString())"}]}
        """
        let pack = try PackArchive.importPack(from: Data(legacy.utf8))
        XCTAssertEqual(pack.name, "Legacy")
        XCTAssertEqual(pack.publisher, "Old")
        XCTAssertEqual(pack.stickers.count, 1)
        XCTAssertEqual(pack.stickers[0].stickerData, PackTestFixtures.staticWebP(7))
    }

    // MARK: - Round-trip: order, emojis, single-kind

    func testRoundTripPreservesStickerOrder() throws {
        let seeds: [UInt8] = [10, 20, 30, 40]
        let pack = StickerPack(name: "Order", stickers: seeds.map { sticker($0) })

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        // Distinct payloads, so any reorder would show up in the byte sequence.
        XCTAssertEqual(imported.stickers.map(\.stickerData), pack.stickers.map(\.stickerData))
        XCTAssertEqual(Set(imported.stickers.map(\.stickerData)).count, seeds.count)
    }

    func testRoundTripPreservesEmojisPerSticker() throws {
        let pack = StickerPack(name: "Emoji", stickers: [
            StickerItem(kind: .static, emojis: ["😀", "🎉"], stickerData: PackTestFixtures.staticWebP(1), previewData: preview(1)),
            StickerItem(kind: .static, emojis: ["🔥"], stickerData: PackTestFixtures.staticWebP(2), previewData: preview(2)),
            StickerItem(kind: .static, emojis: [], stickerData: PackTestFixtures.staticWebP(3), previewData: preview(3))
        ])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.stickers.map(\.emojis), [["😀", "🎉"], ["🔥"], []])
    }

    func testRoundTripCapsEmojisAtThree() throws {
        let pack = StickerPack(name: "EmojiCap", stickers: [
            StickerItem(kind: .static, emojis: ["1", "2", "3", "4", "5"], stickerData: PackTestFixtures.staticWebP(1), previewData: preview(1)),
            sticker(2),
            sticker(3)
        ])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.stickers[0].emojis, ["1", "2", "3"])
    }

    func testRoundTripStaticPackStaysStatic() throws {
        let pack = StickerPack(name: "S", stickers: [sticker(1), sticker(2), sticker(3)])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.kind, .static)
        XCTAssertTrue(imported.stickers.allSatisfy { $0.kind == .static })
        XCTAssertFalse(imported.isMixed)
    }

    func testRoundTripAnimatedPackStaysAnimated() throws {
        let pack = StickerPack(name: "A", stickers: [animatedSticker(), animatedSticker(), animatedSticker()])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.kind, .animated)
        XCTAssertTrue(imported.stickers.allSatisfy { $0.kind == .animated })
        XCTAssertFalse(imported.isMixed)
    }

    /// The manifest's `animated_sticker_pack` flag is not trusted: the kind comes
    /// from each WebP's own bytes.
    func testImportDerivesKindFromBytesNotManifestFlag() throws {
        let lyingSticker = StickerItem(
            kind: .static,
            stickerData: PackTestFixtures.animatedWebP,
            previewData: preview(1)
        )
        let pack = StickerPack(name: "Lying", stickers: [lyingSticker, lyingSticker, lyingSticker])
        XCTAssertFalse(pack.isMixed)

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.kind, .animated)
    }

    // MARK: - Rejection paths

    func testImportThrowsOnMalformedZIP() {
        // Starts with the ZIP magic ("PK") but is not a valid archive. Whether
        // ZIPFoundation refuses to open it or yields an empty archive, the importer
        // must surface `.invalid`, never a crash or a phantom pack.
        let garbage = Data([0x50, 0x4B, 0x03, 0x04, 0xFF, 0x00, 0x11, 0x22, 0x33])
        XCTAssertThrowsError(try PackArchive.importPack(from: garbage)) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .invalid)
        }
    }

    func testLegacyWrongFormatIsRejected() {
        let json = #"{"format":"other.pack","version":1,"name":"X","publisher":"Y","stickers":[]}"#
        XCTAssertThrowsError(try PackArchive.importPack(from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .invalid)
        }
    }

    func testLegacyUnsupportedVersionIsRejected() {
        let json = #"{"format":"stickreate.pack","version":99,"name":"Future","publisher":"X","stickers":[]}"#
        XCTAssertThrowsError(try PackArchive.importPack(from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .unsupportedVersion)
        }
    }

    func testZipImportRejectsOverCapArchive() throws {
        // 31 stickers: `exportData` doesn't validate count, so the import-time cap
        // check is what must reject it.
        let pack = StickerPack(
            name: "TooMany",
            stickers: (0...Limits.maxStickers).map { _ in sticker(1) }
        )
        let data = try PackArchive.exportData(pack)

        XCTAssertThrowsError(try PackArchive.importPack(from: data)) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .tooManyStickers)
        }
    }

    func testZipImportRejectsOversizedEntry() throws {
        // 1.5 MB: over the per-entry cap.
        let big = Data(repeating: 0x41, count: 1_500_000)
        let pack = StickerPack(name: "Big", stickers: [
            StickerItem(kind: .static, stickerData: big, previewData: preview(1))
        ])
        let data = try PackArchive.exportData(pack)

        XCTAssertThrowsError(try PackArchive.importPack(from: data)) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .payloadTooLarge)
        }
    }

    func testZipImportRejectsArchiveOverTotalCap() throws {
        // 22 × 1 MB entries: each is over the per-entry cap too, but the declared
        // total is checked before extracting anything.
        let oneMB = Data(repeating: 0x42, count: 1_000_000)
        let pack = StickerPack(name: "Bomb", stickers: (0..<22).map { _ in
            StickerItem(kind: .static, stickerData: oneMB, previewData: preview(1))
        })
        let data = try PackArchive.exportData(pack)

        XCTAssertThrowsError(try PackArchive.importPack(from: data)) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .payloadTooLarge)
        }
    }

    func testLegacyImportRejectsNonWebPBytes() {
        let json = legacyJSON(sticker: Data([0xFF, 0xD8, 0xFF, 0xE0]).base64EncodedString())
        XCTAssertThrowsError(try PackArchive.importPack(from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .unsupportedFormat)
        }
    }

    func testLegacyImportRejectsWrongDimensions() {
        let fake = PackTestFixtures.fakeWebP(width: 500, height: 512)
        let json = legacyJSON(sticker: fake.base64EncodedString())
        XCTAssertThrowsError(try PackArchive.importPack(from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .wrongDimensions(500, 512))
        }
    }

    func testLegacyImportRejectsMixedKindsFromBytes() {
        let json = """
        {"format":"stickreate.pack","version":1,"name":"Mixed","publisher":"T","stickers":[
         {"kind":"static","emojis":[],"sticker":"\(PackTestFixtures.staticWebP(1).base64EncodedString())","preview":"\(preview(1).base64EncodedString())"},
         {"kind":"static","emojis":[],"sticker":"\(PackTestFixtures.animatedWebP.base64EncodedString())","preview":"\(preview(2).base64EncodedString())"}]}
        """
        XCTAssertThrowsError(try PackArchive.importPack(from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? PackArchive.Failure, .mixedKinds)
        }
    }

    // MARK: - Content sniffing

    func testIsPackDataSniffsZipAndLegacyJSON() throws {
        let pack = StickerPack(name: "Sniff", stickers: [sticker(1)])
        XCTAssertTrue(PackArchive.isPackData(try PackArchive.exportData(pack)))

        let legacy = Data(legacyJSON(sticker: PackTestFixtures.staticWebP(1).base64EncodedString()).utf8)
        XCTAssertTrue(PackArchive.isPackData(legacy))

        XCTAssertFalse(PackArchive.isPackData(preview(1)))
        XCTAssertFalse(PackArchive.isPackData(Data("plain text".utf8)))
    }

    func testIsPackFileSniffsContentNotExtension() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PackArchiveSniff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pack = StickerPack(name: "Sniff", stickers: [sticker(1)])
        let disguised = directory.appendingPathComponent("not-a-pack.txt")
        try PackArchive.exportData(pack).write(to: disguised, options: .atomic)

        XCTAssertTrue(PackArchive.isPackFile(at: disguised))
        XCTAssertFalse(PackArchive.isPackFile(at: directory.appendingPathComponent("missing.bin")))
    }

    // MARK: - Helpers

    private func legacyJSON(sticker: String) -> String {
        """
        {"format":"stickreate.pack","version":1,"name":"L","publisher":"T","stickers":[
         {"kind":"static","emojis":[],"sticker":"\(sticker)","preview":"\(preview(1).base64EncodedString())"}]}
        """
    }
}
