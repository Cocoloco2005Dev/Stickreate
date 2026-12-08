import XCTest
@testable import Stickreate

final class SoundClipTests: XCTestCase {
    func testDurationIsClampedToTheCeiling() {
        let long = SoundClip(duration: 42, source: .recorded, container: .opus, data: Data([1]))
        XCTAssertEqual(long.duration, SoundClip.maxDuration)

        let negative = SoundClip(duration: -3, source: .file, container: .m4a, data: Data([1]))
        XCTAssertEqual(negative.duration, 0)
    }

    /// Decoded clips are a trust boundary: a hand-edited manifest must not be
    /// able to claim a 40 s sound.
    func testDecodeClampsDurationToo() throws {
        let json = #"{"duration":99,"source":"video","container":"m4a","data":"AQ=="}"#
        let clip = try JSONDecoder().decode(SoundClip.self, from: Data(json.utf8))
        XCTAssertEqual(clip.duration, SoundClip.maxDuration)
        XCTAssertEqual(clip.container, .m4a)
        XCTAssertEqual(clip.source, .video)
    }

    func testContainerExtensions() {
        XCTAssertEqual(SoundClip.Container.opus.fileExtension, "opus")
        XCTAssertEqual(SoundClip.Container.m4a.fileExtension, "m4a")
    }

    /// Old sticker JSON has no `sound` key at all and must keep decoding.
    func testStickerItemWithoutSoundDecodesAsNil() throws {
        let legacy = """
        {"id":"\(UUID().uuidString)","kind":"static","emojis":["x"],
         "stickerData":"AQ==","previewData":"Ag=="}
        """
        let item = try JSONDecoder().decode(StickerItem.self, from: Data(legacy.utf8))
        XCTAssertNil(item.sound)
        XCTAssertEqual(item.stickerData, Data([1]))
    }

    func testStickerItemRoundTripsSound() throws {
        let clip = SoundClip(duration: 2.5, source: .recorded, container: .m4a, data: Data([7, 8, 9]))
        let item = StickerItem(
            kind: .animated,
            stickerData: Data([1]),
            previewData: Data([2]),
            sound: clip
        )
        let decoded = try JSONDecoder().decode(StickerItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded.sound, clip)
    }
}

@MainActor
final class SoundSettingsTests: XCTestCase {
    func testMaximumSoundLengthPersistsAndRejectsOffListValues() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.soundMaxLength, 10)
        XCTAssertEqual(store.soundMaxDuration, 10)

        store.soundMaxLength = 5
        XCTAssertEqual(SettingsStore(defaults: defaults).soundMaxLength, 5)

        store.soundMaxLength = 7
        XCTAssertEqual(store.soundMaxLength, 10, "only 3, 5 and 10 are offered")
    }
}

@MainActor
final class SoundStorageTests: XCTestCase {
    private let fileManager = FileManager.default

    private func makeTempDirectory() throws -> URL {
        let url = fileManager.temporaryDirectory
            .appendingPathComponent("SoundStorageTests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSticker(sound: SoundClip?) -> StickerItem {
        StickerItem(
            kind: .animated,
            stickerData: Data([0x52, 0x49, 0x46, 0x46]),
            previewData: Data([0x89]),
            sound: sound
        )
    }

    func testManifestWithoutSoundOmitsTheKey() throws {
        let pack = StickerPack(name: "Silent", stickers: [makeSticker(sound: nil)])
        let data = try PackStorage.encode([pack])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("\"sound\""))
    }

    func testManifestStoresSoundMetadataButNotBytes() throws {
        let clip = SoundClip(
            duration: 3.2,
            source: .video,
            container: .opus,
            data: Data(repeating: 0x41, count: 256)
        )
        let pack = StickerPack(name: "Loud", stickers: [makeSticker(sound: clip)])
        let data = try PackStorage.encode([pack])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"sound\""))
        XCTAssertTrue(text.contains("\"duration\":3.2"))
        XCTAssertFalse(text.contains(clip.data.base64EncodedString()))
    }

    func testSoundRoundTripsThroughBlobFiles() async throws {
        let directory = try makeTempDirectory()
        defer { try? fileManager.removeItem(at: directory) }

        let clip = SoundClip(
            duration: 2.4,
            source: .recorded,
            container: .opus,
            data: Data(repeating: 0x11, count: 128)
        )
        let sticker = makeSticker(sound: clip)
        let pack = StickerPack(name: "Sound", stickers: [sticker])

        let store = PackStore(directory: directory)
        XCTAssertTrue(store.importPack(pack))
        await store.waitForPendingSaves()
        XCTAssertNil(store.persistenceError)

        let soundURL = PackStorage.soundURL(
            packID: pack.id,
            stickerID: sticker.id,
            container: .opus,
            in: directory
        )
        XCTAssertTrue(fileManager.fileExists(atPath: soundURL.path))

        let reloaded = PackStore(directory: directory)
        XCTAssertEqual(reloaded.packs.first?.stickers.first?.sound, clip)
    }

    func testMissingSoundFileDropsTheClipButKeepsTheSticker() async throws {
        let directory = try makeTempDirectory()
        defer { try? fileManager.removeItem(at: directory) }

        let clip = SoundClip(
            duration: 1.5,
            source: .file,
            container: .m4a,
            data: Data(repeating: 0x22, count: 64)
        )
        let sticker = makeSticker(sound: clip)
        let pack = StickerPack(name: "Gone", stickers: [sticker])

        let store = PackStore(directory: directory)
        store.importPack(pack)
        await store.waitForPendingSaves()

        try fileManager.removeItem(at: PackStorage.soundURL(
            packID: pack.id,
            stickerID: sticker.id,
            container: .m4a,
            in: directory
        ))

        let reloaded = PackStore(directory: directory)
        let loaded = try XCTUnwrap(reloaded.packs.first?.stickers.first)
        XCTAssertNil(loaded.sound)
        XCTAssertEqual(loaded.stickerData, sticker.stickerData)
    }

    /// Switching containers writes the new blob and removes the old one.
    func testChangingContainerLeavesNoStaleBlob() async throws {
        let directory = try makeTempDirectory()
        defer { try? fileManager.removeItem(at: directory) }

        let sticker = makeSticker(sound: SoundClip(
            duration: 1,
            source: .recorded,
            container: .opus,
            data: Data([0x01])
        ))
        let pack = StickerPack(name: "Swap", stickers: [sticker])
        let store = PackStore(directory: directory)
        store.importPack(pack)
        await store.waitForPendingSaves()

        let m4a = SoundClip(duration: 1, source: .recorded, container: .m4a, data: Data([0x02]))
        store.updateSticker(StickerItem(
            id: sticker.id,
            kind: sticker.kind,
            stickerData: sticker.stickerData,
            previewData: sticker.previewData,
            sound: m4a
        ), in: pack.id)
        await store.waitForPendingSaves()

        XCTAssertTrue(fileManager.fileExists(atPath: PackStorage.soundURL(
            packID: pack.id, stickerID: sticker.id, container: .m4a, in: directory
        ).path))
        XCTAssertFalse(fileManager.fileExists(atPath: PackStorage.soundURL(
            packID: pack.id, stickerID: sticker.id, container: .opus, in: directory
        ).path))
    }
}
