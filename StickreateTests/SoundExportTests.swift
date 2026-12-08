import XCTest
@testable import Stickreate

final class SoundExportTests: XCTestCase {
    func testPairFilesShareOneBaseName() throws {
        let clip = SoundClip(duration: 2, source: .video, container: .m4a, data: Data([1, 2, 3]))
        let urls = try SoundExporter.pairFiles(
            stickerWebP: Data([9, 9]),
            clip: clip,
            baseName: "Beach Sticker"
        )
        defer {
            if let directory = urls.first?.deletingLastPathComponent() {
                try? FileManager.default.removeItem(at: directory)
            }
        }

        XCTAssertEqual(urls.count, 3)
        XCTAssertEqual(urls.map(\.lastPathComponent), [
            "Beach Sticker.webp",
            "Beach Sticker.m4a",
            "Beach Sticker.json"
        ])

        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: urls[2])) as? [String: Any]
        XCTAssertEqual(object?["whatsapp_sound_support"] as? String, "unconfirmed")
        XCTAssertEqual(object?["whatsapp_native"] as? Bool, false)
        XCTAssertEqual(object?["duration_seconds"] as? Double, 2)
        XCTAssertEqual(object?["audio_container"] as? String, "m4a")
        XCTAssertEqual(object?["sticker"] as? String, "Beach Sticker.webp")
        XCTAssertEqual(object?["audio"] as? String, "Beach Sticker.m4a")

        let bundle = object?["bundle"] as? [String: Any]
        XCTAssertEqual(bundle?["kind"] as? String, "sound-bundle")
        XCTAssertEqual((bundle?["files"] as? [String])?.count, 2)

        let encoding = object?["audio_encoding"] as? [String: Any]
        XCTAssertEqual(encoding?["container"] as? String, "m4a")
        XCTAssertEqual(encoding?["codec"] as? String, "aac")
        XCTAssertEqual(encoding?["channels"] as? Int, 1)
        XCTAssertEqual(encoding?["sample_rate"] as? Int, 48_000)
        XCTAssertEqual(encoding?["bitrate_bps"] as? Int, 64_000)

        let limits = object?["limits"] as? [String: Any]
        XCTAssertEqual(limits?["sticker_px"] as? Int, 512)
        XCTAssertEqual(limits?["max_static_bytes"] as? Int, 102_400)
        XCTAssertEqual(limits?["max_audio_ms"] as? Int, 10_000)
    }

    func testOpusMetadataUsesOggContainer() {
        let clip = SoundClip(duration: 1, source: .recorded, container: .opus, data: Data([1]))
        let metadata = SoundExporter.metadata(
            stickerFile: "sticker.webp",
            audioFile: "sticker.opus",
            clip: clip
        )
        let encoding = metadata["audio_encoding"] as? [String: Any]
        XCTAssertEqual(encoding?["container"] as? String, "ogg")
        XCTAssertEqual(encoding?["codec"] as? String, "opus")
        
        let bundle = metadata["bundle"] as? [String: Any]
        XCTAssertEqual((bundle?["files"] as? [String]), ["sticker.webp", "sticker.opus"])
    }

    func testPairBundleIsAZip() throws {
        let clip = SoundClip(duration: 2, source: .file, container: .opus, data: Data([1, 2, 3]))
        let url = try SoundExporter.pairBundle(
            stickerWebP: Data([9]),
            clip: clip,
            baseName: "Bundle"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(url.pathExtension, "zip")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.prefix(2), Data([0x50, 0x4B]))
    }

    func testPairFilesRejectEmptyAudio() {
        let clip = SoundClip(duration: 1, source: .file, container: .opus, data: Data())
        XCTAssertThrowsError(try SoundExporter.pairFiles(
            stickerWebP: Data([1]),
            clip: clip,
            baseName: "x"
        ))
    }

    func testBaseNameIsSanitized() {
        XCTAssertEqual(SoundExporter.sanitizedBaseName("a/b:c"), "abc")
        XCTAssertEqual(SoundExporter.sanitizedBaseName("   "), "sticker-sound")
        XCTAssertEqual(SoundExporter.sanitizedBaseName(String(repeating: "x", count: 100)).count, 64)
    }
}

final class SoundArchiveTests: XCTestCase {
    private func sticker(seed: UInt8, sound: SoundClip? = nil) -> StickerItem {
        StickerItem(
            kind: .static,
            emojis: ["a"],
            stickerData: PackTestFixtures.staticWebP(seed),
            previewData: PackTestFixtures.previewPNG(seed),
            sound: sound
        )
    }

    func testPackArchiveRoundTripsSound() throws {
        let clip = SoundClip(
            duration: 3.2,
            source: .recorded,
            container: .opus,
            data: Data(repeating: 0x33, count: 96)
        )
        let pack = StickerPack(name: "Sound Pack", stickers: [
            sticker(seed: 1, sound: clip),
            sticker(seed: 2),
            sticker(seed: 3)
        ])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertEqual(imported.stickers[0].sound, clip)
        XCTAssertNil(imported.stickers[1].sound)
        XCTAssertNil(imported.stickers[2].sound)
    }

    func testPackArchiveWithoutSoundStillImports() throws {
        let pack = StickerPack(name: "Silent", stickers: [sticker(seed: 1), sticker(seed: 2), sticker(seed: 3)])
        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))
        XCTAssertTrue(imported.stickers.allSatisfy { $0.sound == nil })
    }

    /// A sound over the 1 MB cap is dropped, never used to fail the pack.
    func testOversizedSoundIsDroppedOnImport() throws {
        let big = SoundClip(
            duration: 1,
            source: .file,
            container: .opus,
            data: Data(repeating: 0x44, count: SoundClip.maxBytes + 1)
        )
        let pack = StickerPack(name: "Big", stickers: [
            sticker(seed: 1, sound: big),
            sticker(seed: 2),
            sticker(seed: 3)
        ])

        let imported = try PackArchive.importPack(from: try PackArchive.exportData(pack))

        XCTAssertNil(imported.stickers[0].sound)
        XCTAssertEqual(imported.stickers.count, 3)
    }
}
