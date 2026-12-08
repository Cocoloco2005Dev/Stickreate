import XCTest
@testable import Stickreate

@MainActor
final class PackStorePersistenceTests: XCTestCase {

    private let fm = FileManager.default

    private func makeTempDirectory() throws -> URL {
        let url = fm.temporaryDirectory
            .appendingPathComponent("PackStoreTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func packsURL(_ directory: URL) -> URL {
        PackStorage.manifestURL(in: directory)
    }

    private func backupURL(_ directory: URL) -> URL {
        PackStorage.backupURL(in: directory)
    }

    private func quarantineFiles(in directory: URL) -> [URL] {
        let contents = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix("packs.corrupt-") }
    }

    private func legacyPacks(at url: URL) throws -> [StickerPack] {
        try JSONDecoder().decode([StickerPack].self, from: Data(contentsOf: url))
    }

    private func manifestPacks(at url: URL) throws -> [PackStorage.PackRecord] {
        try JSONDecoder().decode(PackStorage.Manifest.self, from: Data(contentsOf: url)).packs
    }

    // MARK: - load()

    func testMissingFileStartsEmptyWithoutError() throws {
        let directory = try makeTempDirectory()
        let store = PackStore(directory: directory)

        XCTAssertTrue(store.packs.isEmpty)
        XCTAssertNil(store.persistenceError)
        XCTAssertFalse(store.canRepairOrphans)
    }

    func testCorruptFileWithBackupRecoversFromBackup() throws {
        let directory = try makeTempDirectory()
        let backup = StickerPack(name: "Backup Pack")
        try JSONEncoder().encode([backup]).write(to: backupURL(directory), options: .atomic)
        try Data("not valid json".utf8).write(to: packsURL(directory), options: .atomic)

        let store = PackStore(directory: directory)

        XCTAssertEqual(store.packs.count, 1)
        XCTAssertEqual(store.packs.first?.name, "Backup Pack")
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(quarantineFiles(in: directory).count, 1)
    }

    func testCorruptFileWithoutBackupQuarantinesAndReports() throws {
        let directory = try makeTempDirectory()
        try Data("garbage".utf8).write(to: packsURL(directory), options: .atomic)

        let store = PackStore(directory: directory)

        XCTAssertTrue(store.packs.isEmpty)
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(quarantineFiles(in: directory).count, 1)
        // The bad bytes are preserved, never deleted or overwritten.
        XCTAssertEqual(try Data(contentsOf: packsURL(directory)), Data("garbage".utf8))
    }

    /// P0: a missing `packs.json` with a valid `.bak` must restore the library
    /// and must never let orphan cleanup touch `Sources/`.
    func testMissingManifestWithValidBackupRestoresLibraryAndKeepsSources() throws {
        let directory = try makeTempDirectory()
        let sources = directory.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        let keptName = "kept-\(UUID().uuidString).jpg"
        let keptURL = sources.appendingPathComponent(keptName)
        try Data([0x01]).write(to: keptURL, options: .atomic)

        let pack = StickerPack(name: "Backup Pack", stickers: [
            StickerItem(
                kind: .static,
                stickerData: Data([0x52, 0x49, 0x46, 0x46]),
                previewData: Data([0x89]),
                source: .image(fileName: keptName)
            )
        ])
        try JSONEncoder().encode([pack]).write(to: backupURL(directory), options: .atomic)
        XCTAssertFalse(fm.fileExists(atPath: packsURL(directory).path))

        let store = PackStore(directory: directory)
        store.reconcileSources() // an explicit repair must still refuse a recovered view

        XCTAssertEqual(store.packs.map(\.name), ["Backup Pack"])
        XCTAssertNotNil(store.persistenceError)
        XCTAssertFalse(store.canRepairOrphans)
        XCTAssertTrue(fm.fileExists(atPath: keptURL.path), "recovered load must not wipe Sources")
    }

    func testReconcileRefusesWithoutAnyLoadedManifest() throws {
        let directory = try makeTempDirectory()
        let sources = directory.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        let keptURL = sources.appendingPathComponent("keep-\(UUID().uuidString).jpg")
        try Data([0x01]).write(to: keptURL, options: .atomic)

        let store = PackStore(directory: directory)
        store.reconcileSources()

        XCTAssertTrue(store.packs.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: keptURL.path))
        XCTAssertNotNil(store.persistenceError)
    }

    // MARK: - persist()

    func testSaveCreatesBackupOfPreviousGoodFile() async throws {
        let directory = try makeTempDirectory()
        let store = PackStore(directory: directory)

        store.createPack(named: "One")
        await store.waitForPendingSaves()
        XCTAssertFalse(fm.fileExists(atPath: backupURL(directory).path))

        store.createPack(named: "Two")
        await store.waitForPendingSaves()
        XCTAssertTrue(fm.fileExists(atPath: backupURL(directory).path))

        let backedUp = try manifestPacks(at: backupURL(directory))
        XCTAssertEqual(backedUp.map(\.name), ["One"])
        XCTAssertNil(store.persistenceError)

        // A further save refreshes the backup with the previous good file.
        store.createPack(named: "Three")
        await store.waitForPendingSaves()
        XCTAssertEqual(try manifestPacks(at: backupURL(directory)).map(\.name), ["One", "Two"])
    }

    /// The manifest is metadata only: sticker bytes live in `Stickers/`.
    func testManifestHoldsNoStickerBytes() async throws {
        let directory = try makeTempDirectory()
        let store = PackStore(directory: directory)
        let pack = store.createPack(named: "Metadata")
        let sticker = StickerItem(
            kind: .static,
            stickerData: Data(repeating: 0x41, count: 512),
            previewData: Data(repeating: 0x42, count: 64)
        )
        try store.add(sticker, to: pack.id)
        await store.waitForPendingSaves()

        let text = try XCTUnwrap(String(data: Data(contentsOf: packsURL(directory)), encoding: .utf8))
        XCTAssertTrue(text.contains("\"schemaVersion\":2"))
        XCTAssertFalse(text.contains("stickerData"))
        XCTAssertFalse(text.contains("previewData"))

        XCTAssertTrue(fm.fileExists(
            atPath: PackStorage.stickerURL(packID: pack.id, stickerID: sticker.id, in: directory).path
        ))
        XCTAssertTrue(fm.fileExists(
            atPath: PackStorage.previewURL(packID: pack.id, stickerID: sticker.id, in: directory).path
        ))
    }

    /// P0-2: a failed write rolls the in-memory mutation back.
    func testFailedSaveRollsBackMutation() async throws {
        let directory = try makeTempDirectory()
        // A regular file where `Stickers/` should be makes the blob write fail.
        try Data([0x00]).write(to: PackStorage.stickersDirectory(in: directory), options: .atomic)

        let store = PackStore(directory: directory)
        store.createPack(named: "Doomed")
        await store.waitForPendingSaves()

        XCTAssertTrue(store.packs.isEmpty, "a failed save must not keep the mutation")
        XCTAssertNotNil(store.persistenceError)
        XCTAssertFalse(fm.fileExists(atPath: packsURL(directory).path))
    }

    /// P0-3: a recovered corrupt manifest must not be rotated into `.bak`.
    func testRecoveredLibraryDoesNotRotateCorruptManifestIntoBackup() async throws {
        let directory = try makeTempDirectory()
        let original = StickerPack(name: "Good")
        try JSONEncoder().encode([original]).write(to: backupURL(directory), options: .atomic)
        try Data("garbage".utf8).write(to: packsURL(directory), options: .atomic)

        let store = PackStore(directory: directory)
        XCTAssertEqual(store.packs.map(\.name), ["Good"])

        store.createPack(named: "New")
        await store.waitForPendingSaves()

        // `.bak` still holds the original good library, in its v1 form.
        let backedUp = try legacyPacks(at: backupURL(directory))
        XCTAssertEqual(backedUp.map(\.name), ["Good"])
        XCTAssertNotEqual(try Data(contentsOf: backupURL(directory)), Data("garbage".utf8))
    }

    /// A single unreadable pack is skipped, the rest of the library loads.
    func testV2ManifestSalvagesGoodPacksAndReportsSkipped() async throws {
        let directory = try makeTempDirectory()
        let first = PackStore(directory: directory)
        first.createPack(named: "Good")
        await first.waitForPendingSaves()

        let manifestURL = packsURL(directory)
        var manifest = try JSONDecoder().decode(PackStorage.Manifest.self, from: Data(contentsOf: manifestURL))
        let missing = StickerPack(name: "Missing", stickers: [
            StickerItem(kind: .static, stickerData: Data([0x01]), previewData: Data([0x01]))
        ])
        manifest.packs.append(PackStorage.PackRecord(missing))
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)

        let reloaded = PackStore(directory: directory)

        XCTAssertEqual(reloaded.packs.map(\.name), ["Good"])
        XCTAssertNotNil(reloaded.persistenceError)
        XCTAssertFalse(reloaded.canRepairOrphans)
    }

    // MARK: - v1 migration

    func testLegacyManifestMigratesToBlobFilesAndKeepsCopy() throws {
        let directory = try makeTempDirectory()
        let sticker = StickerItem(
            kind: .static,
            stickerData: Data([0x01, 0x02, 0x03]),
            previewData: Data([0x04, 0x05])
        )
        let pack = StickerPack(name: "Legacy", stickers: [sticker])
        try JSONEncoder().encode([pack]).write(to: packsURL(directory), options: .atomic)

        let store = PackStore(directory: directory)

        XCTAssertEqual(store.packs.map(\.name), ["Legacy"])
        XCTAssertNil(store.persistenceError)
        XCTAssertTrue(store.canRepairOrphans)
        XCTAssertTrue(fm.fileExists(atPath: PackStorage.preservedV1URL(in: directory).path))
        XCTAssertTrue(fm.fileExists(
            atPath: PackStorage.stickerURL(packID: pack.id, stickerID: sticker.id, in: directory).path
        ))
        XCTAssertFalse(fm.fileExists(atPath: backupURL(directory).path), "migration must not touch .bak")

        // Idempotent: a second load of the migrated manifest keeps the v1 copy.
        let preserved = try Data(contentsOf: PackStorage.preservedV1URL(in: directory))
        let reloaded = PackStore(directory: directory)
        XCTAssertEqual(reloaded.packs.map(\.name), ["Legacy"])
        XCTAssertEqual(try Data(contentsOf: PackStorage.preservedV1URL(in: directory)), preserved)
    }

    // MARK: - removePack()

    func testRemovePackDeletesStickerSourcesAndBlobs() async throws {
        let directory = try makeTempDirectory()

        // Source files live under StickerSourceStore's own (sandbox) directory.
        let source = StickerSource.image(fileName: "test-\(UUID().uuidString).jpg")
        let sourceURL = StickerSourceStore.url(for: source)
        try fm.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x01, 0x02, 0x03]).write(to: sourceURL, options: .atomic)
        defer { try? fm.removeItem(at: sourceURL) }
        XCTAssertTrue(fm.fileExists(atPath: sourceURL.path))

        let sticker = StickerItem(
            kind: .static,
            stickerData: Data([0x00]),
            previewData: Data([0x00]),
            source: source
        )
        let pack = StickerPack(name: "Doomed", stickers: [sticker])
        let store = PackStore(directory: directory)
        store.importPack(pack)
        await store.waitForPendingSaves()
        XCTAssertTrue(fm.fileExists(
            atPath: PackStorage.stickerURL(packID: pack.id, stickerID: sticker.id, in: directory).path
        ))

        store.removePack(pack.id)
        await store.waitForPendingSaves()

        XCTAssertFalse(fm.fileExists(atPath: sourceURL.path))
        XCTAssertFalse(fm.fileExists(
            atPath: PackStorage.packStickerDirectory(packID: pack.id, in: directory).path
        ))
        XCTAssertTrue(store.packs.isEmpty)
    }

    /// The media is deleted only after the new manifest is written.
    func testFailedRemoveKeepsMedia() async throws {
        let directory = try makeTempDirectory()
        let source = StickerSource.image(fileName: "keep-\(UUID().uuidString).jpg")
        let sourceURL = StickerSourceStore.url(for: source)
        try fm.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x01]).write(to: sourceURL, options: .atomic)
        defer { try? fm.removeItem(at: sourceURL) }

        let sticker = StickerItem(
            kind: .static,
            stickerData: Data([0x00]),
            previewData: Data([0x00]),
            source: source
        )
        let pack = StickerPack(name: "Kept", stickers: [sticker])
        let store = PackStore(directory: directory)
        store.importPack(pack)
        await store.waitForPendingSaves()

        // Break blob writes so the removal's manifest write fails.
        let stickersDirectory = PackStorage.stickersDirectory(in: directory)
        try? fm.removeItem(at: stickersDirectory)
        try Data([0x00]).write(to: stickersDirectory, options: .atomic)

        store.removePack(pack.id)
        await store.waitForPendingSaves()

        XCTAssertTrue(fm.fileExists(atPath: sourceURL.path), "media must survive a failed save")
        XCTAssertEqual(store.packs.map(\.name), ["Kept"], "the removal must roll back")
    }
}
