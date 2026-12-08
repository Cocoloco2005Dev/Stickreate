import Foundation

/// Metadata-only manifest codec + on-disk blob layout + the serialized writer.
///
/// Layout inside the store's directory (the app's Documents in production):
///
/// ```
/// packs.json                         metadata only (schemaVersion 2)
/// packs.json.bak                     last manifest known to be readable
/// packs.v1-backup.json               v1 file preserved by the one-time migration
/// Stickers/<packID>/<stickerID>.webp WhatsApp sticker bytes
/// Previews/<packID>/<stickerID>.png  UI preview PNG
/// Sounds/<packID>/<stickerID>.<ext>  optional companion audio (opus or m4a)
/// Sources/<uuid>.<ext>               original media (StickerSourceStore)
/// ```
///
/// Blobs live in their own files so a rename/move never re-encodes tens of MB
/// of base64. The legacy v1 `packs.json` (an array whose stickers carry inline
/// blobs) is read once, migrated idempotently, and kept aside as
/// `packs.v1-backup.json`. `.bak` is never touched by a migration.
enum PackStorage {
    static let schemaVersion = 2

    // MARK: - Records

    struct Manifest: Codable {
        var schemaVersion: Int
        var packs: [PackRecord]
    }

    struct PackRecord: Codable {
        var id: UUID
        var name: String
        var publisher: String
        var folder: String?
        var stickers: [StickerRecord]

        init(_ pack: StickerPack) {
            id = pack.id
            name = pack.name
            publisher = pack.publisher
            folder = pack.folder
            stickers = pack.stickers.map(StickerRecord.init)
        }
    }

    struct StickerRecord: Codable {
        var id: UUID
        var kind: StickerKind
        var emojis: [String]
        var source: StickerSource?
        /// Metadata only; the bytes are in `Sounds/<packID>/<stickerID>.<ext>`.
        /// Optional so manifests written before sound existed still decode.
        var sound: SoundRecord?

        init(_ item: StickerItem) {
            id = item.id
            kind = item.kind
            emojis = item.emojis
            source = item.source
            sound = item.sound.map(SoundRecord.init)
        }
    }

    /// The part of a `SoundClip` that belongs in the manifest.
    struct SoundRecord: Codable, Equatable, Sendable {
        var duration: TimeInterval
        var source: SoundClip.Source
        var container: SoundClip.Container

        init(_ clip: SoundClip) {
            duration = clip.duration
            source = clip.source
            container = clip.container
        }
    }

    /// What `PackStore` needs to know after reading the store once.
    struct LoadOutcome {
        var packs: [StickerPack]
        var message: String?
        /// True only when a manifest was decoded completely; gates orphan repair.
        var isComplete: Bool
        /// True when the current `packs.json` may be rotated into `.bak`.
        var isKnownGood: Bool
        /// True when every sticker blob on disk matches the decoded library.
        var blobsMatchFiles: Bool
    }

    // MARK: - Paths

    static func manifestURL(in directory: URL) -> URL {
        directory.appendingPathComponent("packs.json", isDirectory: false)
    }

    static func backupURL(in directory: URL) -> URL {
        directory.appendingPathComponent("packs.json.bak", isDirectory: false)
    }

    static func preservedV1URL(in directory: URL) -> URL {
        directory.appendingPathComponent("packs.v1-backup.json", isDirectory: false)
    }

    static func stickersDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("Stickers", isDirectory: true)
    }

    static func previewsDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("Previews", isDirectory: true)
    }

    static func packStickerDirectory(packID: UUID, in directory: URL) -> URL {
        stickersDirectory(in: directory).appendingPathComponent(packID.uuidString, isDirectory: true)
    }

    static func packPreviewDirectory(packID: UUID, in directory: URL) -> URL {
        previewsDirectory(in: directory).appendingPathComponent(packID.uuidString, isDirectory: true)
    }

    static func stickerURL(packID: UUID, stickerID: UUID, in directory: URL) -> URL {
        packStickerDirectory(packID: packID, in: directory)
            .appendingPathComponent(stickerID.uuidString, isDirectory: false)
            .appendingPathExtension("webp")
    }

    static func previewURL(packID: UUID, stickerID: UUID, in directory: URL) -> URL {
        packPreviewDirectory(packID: packID, in: directory)
            .appendingPathComponent(stickerID.uuidString, isDirectory: false)
            .appendingPathExtension("png")
    }

    static func soundsDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("Sounds", isDirectory: true)
    }

    static func packSoundDirectory(packID: UUID, in directory: URL) -> URL {
        soundsDirectory(in: directory).appendingPathComponent(packID.uuidString, isDirectory: true)
    }

    static func soundURL(
        packID: UUID,
        stickerID: UUID,
        container: SoundClip.Container,
        in directory: URL
    ) -> URL {
        packSoundDirectory(packID: packID, in: directory)
            .appendingPathComponent(stickerID.uuidString, isDirectory: false)
            .appendingPathExtension(container.fileExtension)
    }

    // MARK: - Load

    static func load(in directory: URL) -> LoadOutcome {
        let fileManager = FileManager.default
        let manifest = manifestURL(in: directory)
        let backup = backupURL(in: directory)

        if fileManager.fileExists(atPath: manifest.path) {
            guard let data = try? Data(contentsOf: manifest) else {
                let name = quarantine(manifest, in: directory)
                return recoverFromBackup(in: directory, quarantineName: name)
            }
            switch decode(data, in: directory) {
            case .manifest(let packs, let skipped):
                // Keep the bytes of a partially unreadable manifest: the packs
                // that failed to hydrate are still recoverable by hand.
                if skipped > 0 {
                    quarantine(manifest, in: directory)
                }
                return LoadOutcome(
                    packs: packs,
                    message: skipped == 0 ? nil : String(localized: "Some packs couldn't be read and were skipped."),
                    isComplete: skipped == 0,
                    isKnownGood: skipped == 0,
                    blobsMatchFiles: skipped == 0
                )
            case .legacy(let packs, let skipped):
                let upgraded = migrate(packs, original: data, in: directory)
                return LoadOutcome(
                    packs: packs,
                    message: migrationMessage(skipped: skipped, upgraded: upgraded),
                    isComplete: skipped == 0 && upgraded,
                    isKnownGood: skipped == 0 && upgraded,
                    blobsMatchFiles: upgraded
                )
            case .invalid:
                let name = quarantine(manifest, in: directory)
                return recoverFromBackup(in: directory, quarantineName: name)
            }
        }

        if fileManager.fileExists(atPath: backup.path) {
            return recoverFromBackup(in: directory, quarantineName: nil)
        }

        // No manifest at all: not a loaded library, so orphan repair stays off
        // until the first successful save. This is the first-launch path.
        return LoadOutcome(packs: [], message: nil, isComplete: false, isKnownGood: false, blobsMatchFiles: true)
    }

    // MARK: - Save

    static func encode(_ packs: [StickerPack]) throws -> Data {
        let manifest = Manifest(schemaVersion: schemaVersion, packs: packs.map(PackRecord.init))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(manifest)
    }

    static func writeManifest(_ data: Data, in directory: URL, rotateBackup: Bool) throws {
        let fileManager = FileManager.default
        let manifest = manifestURL(in: directory)
        let backup = backupURL(in: directory)
        if rotateBackup, fileManager.fileExists(atPath: manifest.path) {
            if fileManager.fileExists(atPath: backup.path) {
                try fileManager.removeItem(at: backup)
            }
            try fileManager.moveItem(at: manifest, to: backup)
        }
        try data.write(to: manifest, options: .atomic)
    }

    static func message(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteOutOfSpaceError {
            return String(localized: "Not enough storage. Your last change wasn't saved.")
        }
        return String(localized: "Your library couldn't be saved.")
    }

    // MARK: - Decoding

    private enum Decoded {
        case manifest(packs: [StickerPack], skipped: Int)
        case legacy(packs: [StickerPack], skipped: Int)
        case invalid
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private struct LossyManifest: Decodable {
        var schemaVersion: Int
        var packs: [Lossy<PackRecord>]
    }

    private static func decode(_ data: Data, in directory: URL) -> Decoded {
        guard let first = firstSignificantByte(in: data) else { return .invalid }

        if first == 0x5B { // "[": v1 array
            guard let lossy = try? JSONDecoder().decode([Lossy<StickerPack>].self, from: data) else {
                return .invalid
            }
            let packs = lossy.compactMap(\.value)
            return .legacy(packs: packs, skipped: lossy.count - packs.count)
        }

        if first == 0x7B { // "{": v2 manifest
            guard let manifest = try? JSONDecoder().decode(LossyManifest.self, from: data),
                  manifest.schemaVersion >= schemaVersion else { return .invalid }
            var packs: [StickerPack] = []
            var skipped = 0
            for entry in manifest.packs {
                guard let record = entry.value,
                      let pack = hydrate(record, in: directory) else {
                    skipped += 1
                    continue
                }
                packs.append(pack)
            }
            return .manifest(packs: packs, skipped: skipped)
        }

        return .invalid
    }

    private static func hydrate(_ record: PackRecord, in directory: URL) -> StickerPack? {
        var stickers: [StickerItem] = []
        stickers.reserveCapacity(record.stickers.count)
        for sticker in record.stickers {
            let stickerURL = stickerURL(packID: record.id, stickerID: sticker.id, in: directory)
            let previewURL = previewURL(packID: record.id, stickerID: sticker.id, in: directory)
            guard let stickerData = try? Data(contentsOf: stickerURL),
                  let previewData = try? Data(contentsOf: previewURL) else { return nil }
            stickers.append(
                StickerItem(
                    id: sticker.id,
                    kind: sticker.kind,
                    emojis: sticker.emojis,
                    stickerData: stickerData,
                    previewData: previewData,
                    source: sticker.source,
                    sound: sticker.sound.flatMap {
                        hydrateSound($0, packID: record.id, stickerID: sticker.id, in: directory)
                    }
                )
            )
        }
        return StickerPack(
            id: record.id,
            name: record.name,
            publisher: record.publisher,
            stickers: stickers,
            folder: record.folder
        )
    }

    /// Reads a sound blob. A missing file drops the clip instead of advertising
    /// a sound that can't play.
    private static func hydrateSound(
        _ record: SoundRecord,
        packID: UUID,
        stickerID: UUID,
        in directory: URL
    ) -> SoundClip? {
        let url = soundURL(packID: packID, stickerID: stickerID, container: record.container, in: directory)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return SoundClip(
            duration: record.duration,
            source: record.source,
            container: record.container,
            data: data
        )
    }

    // MARK: - Migration (v1 → v2)

    /// Idempotent: writes blobs, preserves the v1 bytes without touching `.bak`,
    /// then writes the v2 manifest. A crash leaves the v1 file readable.
    private static func migrate(_ packs: [StickerPack], original: Data, in directory: URL) -> Bool {
        let fileManager = FileManager.default
        do {
            let preserved = preservedV1URL(in: directory)
            if !fileManager.fileExists(atPath: preserved.path) {
                try original.write(to: preserved, options: .atomic)
            }
            try writeBlobs(for: packs, in: directory)
            let data = try encode(packs)
            try writeManifest(data, in: directory, rotateBackup: false)
            return true
        } catch {
            Log.error(.archive, "v1→v2 migration failed: \(error.localizedDescription)")
            return false
        }
    }

    private static func writeBlobs(for packs: [StickerPack], in directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stickersDirectory(in: directory), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: previewsDirectory(in: directory), withIntermediateDirectories: true)
        for pack in packs {
            try fileManager.createDirectory(
                at: packStickerDirectory(packID: pack.id, in: directory),
                withIntermediateDirectories: true
            )
            try fileManager.createDirectory(
                at: packPreviewDirectory(packID: pack.id, in: directory),
                withIntermediateDirectories: true
            )
            for sticker in pack.stickers {
                try sticker.stickerData.write(
                    to: stickerURL(packID: pack.id, stickerID: sticker.id, in: directory),
                    options: .atomic
                )
                try sticker.previewData.write(
                    to: previewURL(packID: pack.id, stickerID: sticker.id, in: directory),
                    options: .atomic
                )
                if let sound = sticker.sound {
                    try writeSound(sound, packID: pack.id, stickerID: sticker.id, in: directory)
                }
            }
        }
    }

    /// Writes a sound blob and removes the other container's file, so switching
    /// between Opus and AAC never leaves a stale take behind.
    static func writeSound(
        _ sound: SoundClip,
        packID: UUID,
        stickerID: UUID,
        in directory: URL
    ) throws {
        let url = soundURL(packID: packID, stickerID: stickerID, container: sound.container, in: directory)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try sound.data.write(to: url, options: .atomic)

        let stale: SoundClip.Container = sound.container == .opus ? .m4a : .opus
        try? FileManager.default.removeItem(
            at: soundURL(packID: packID, stickerID: stickerID, container: stale, in: directory)
        )
    }

    private static func migrationMessage(skipped: Int, upgraded: Bool) -> String? {
        if !upgraded {
            return String(localized: "Your library couldn't be upgraded. A copy of the old library was kept.")
        }
        if skipped > 0 {
            return String(localized: "Some packs couldn't be read and were skipped.")
        }
        return nil
    }

    // MARK: - Recovery

    private static func recoverFromBackup(in directory: URL, quarantineName: String?) -> LoadOutcome {
        let backup = backupURL(in: directory)
        guard let data = try? Data(contentsOf: backup), !data.isEmpty else {
            return unreadableOutcome(quarantineName: quarantineName)
        }

        switch decode(data, in: directory) {
        case .manifest(let packs, let skipped), .legacy(let packs, let skipped):
            return LoadOutcome(
                packs: packs,
                message: skipped > 0
                    ? String(localized: "Some packs couldn't be read and were skipped.")
                    : String(localized: "Your library was restored from a backup."),
                isComplete: false,
                isKnownGood: false,
                blobsMatchFiles: false
            )
        case .invalid:
            quarantine(backup, in: directory, prefix: "packs.corrupt-backup-")
            return unreadableOutcome(quarantineName: quarantineName)
        }
    }

    private static func unreadableOutcome(quarantineName: String?) -> LoadOutcome {
        let message: String
        if let quarantineName {
            message = String(localized: "Your library couldn't be read. A copy was kept as \(quarantineName).")
        } else {
            message = String(localized: "Your library couldn't be read.")
        }
        return LoadOutcome(packs: [], message: message, isComplete: false, isKnownGood: false, blobsMatchFiles: true)
    }

    /// Copies the unreadable bytes next to the original; returns the copy's name.
    @discardableResult
    private static func quarantine(_ url: URL, in directory: URL, prefix: String = "packs.corrupt-") -> String? {
        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let name = "\(prefix)\(timestamp).json"
        let destination = directory.appendingPathComponent(name, isDirectory: false)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return name
        } catch {
            return nil
        }
    }

    private static func firstSignificantByte(in data: Data) -> UInt8? {
        for byte in data.prefix(64) {
            switch byte {
            case 0x20, 0x0A, 0x0D, 0x09, 0xEF, 0xBB, 0xBF:
                continue
            default:
                return byte
            }
        }
        return nil
    }

    // MARK: - Blob bookkeeping

    struct BlobKey: Hashable, Sendable {
        let packID: UUID
        let stickerID: UUID
    }

    static func index(_ packs: [StickerPack]) -> [BlobKey: StickerItem] {
        var index: [BlobKey: StickerItem] = [:]
        for pack in packs {
            for sticker in pack.stickers {
                index[BlobKey(packID: pack.id, stickerID: sticker.id)] = sticker
            }
        }
        return index
    }
}

/// Serializes manifest + blob writes off the main actor.
///
/// Saves are chained by `PackStore`, so only one write is ever in flight.
/// `lastSaved` holds `StickerItem` values whose `Data` shares storage with the
/// in-memory packs (Swift `Data` is copy-on-write), so unchanged stickers are
/// detected without re-encoding or extra copies.
actor PackPersistence {
    enum SaveResult: Sendable {
        case success
        case failure(String)
    }

    private var lastSaved: [PackStorage.BlobKey: StickerItem]
    private var filesAreConsistent: Bool

    init(lastSaved: [PackStorage.BlobKey: StickerItem] = [:], filesAreConsistent: Bool = false) {
        self.lastSaved = lastSaved
        self.filesAreConsistent = filesAreConsistent
    }

    func save(current: [StickerPack], in directory: URL, rotateBackup: Bool) -> SaveResult {
        do {
            try writeBlobs(current: current, in: directory)
            let data = try PackStorage.encode(current)
            try PackStorage.writeManifest(data, in: directory, rotateBackup: rotateBackup)
            lastSaved = PackStorage.index(current)
            filesAreConsistent = true
            return .success
        } catch {
            // Any partial write makes the on-disk blobs untrustworthy: the next
            // save rewrites every sticker instead of trusting `lastSaved`.
            filesAreConsistent = false
            return .failure(PackStorage.message(for: error))
        }
    }

    private func writeBlobs(current: [StickerPack], in directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: PackStorage.stickersDirectory(in: directory), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: PackStorage.previewsDirectory(in: directory), withIntermediateDirectories: true)

        for pack in current {
            for sticker in pack.stickers {
                let key = PackStorage.BlobKey(packID: pack.id, stickerID: sticker.id)

                // A removed sound deletes its blob; otherwise a mute sticker
                // would leave audio on disk forever.
                if sticker.sound == nil, let old = lastSaved[key]?.sound {
                    try? fileManager.removeItem(
                        at: PackStorage.soundURL(
                            packID: pack.id,
                            stickerID: sticker.id,
                            container: old.container,
                            in: directory
                        )
                    )
                }

                if filesAreConsistent,
                   let saved = lastSaved[key],
                   saved.stickerData == sticker.stickerData,
                   saved.previewData == sticker.previewData,
                   saved.sound == sticker.sound {
                    continue
                }

                let stickerURL = PackStorage.stickerURL(packID: pack.id, stickerID: sticker.id, in: directory)
                let previewURL = PackStorage.previewURL(packID: pack.id, stickerID: sticker.id, in: directory)
                try fileManager.createDirectory(
                    at: stickerURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.createDirectory(
                    at: previewURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try sticker.stickerData.write(to: stickerURL, options: .atomic)
                try sticker.previewData.write(to: previewURL, options: .atomic)
                if let sound = sticker.sound {
                    try PackStorage.writeSound(
                        sound,
                        packID: pack.id,
                        stickerID: sticker.id,
                        in: directory
                    )
                }
            }
        }
    }
}
