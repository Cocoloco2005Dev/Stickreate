import Observation
import Foundation

/// Owns the user's packs and persists them to disk in the app's Documents folder.
///
/// The store is a `@MainActor` observable facade: it mutates `packs`
/// synchronously so SwiftUI updates immediately, then hands an immutable
/// snapshot to `PackPersistence` (an actor) for off-main writes. If a write
/// fails, the mutation is rolled back to the snapshot taken before it.
///
/// Layout and migration live in `PackStorage`. On disk:
/// `packs.json` is metadata only, sticker bytes live in `Stickers/` and
/// `Previews/`, and `packs.json.bak` holds the last readable manifest.
@MainActor
@Observable
final class PackStore {
    /// One store shared by RootView and the library so they present the same data.
    static let shared = PackStore()

    var packs: [StickerPack] = []

    /// User-facing message for the most recent persistence problem, if any.
    /// Set when a load had to recover/quarantine or a save failed; RootView
    /// observes it and presents it in an alert.
    var persistenceError: String?

    /// True only after a manifest was decoded completely (or written by a
    /// successful save). Orphan cleanup refuses to run otherwise: an empty or
    /// partial `packs` would make every source look orphaned.
    private(set) var canRepairOrphans = false

    private let directory: URL
    private let persistence: PackPersistence

    /// True when the current `packs.json` may be rotated into `.bak`. A manifest
    /// that was recovered from a backup (or salvaged per pack) must never replace
    /// the last good backup.
    @ObservationIgnored private var fileIsKnownGood = false

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saveGeneration = 0

    /// `directory` is injectable so tests can point the store at a temp folder;
    /// production uses the app's Documents directory.
    ///
    /// Loading stays synchronous because the store must be usable as soon as it
    /// is constructed. It reads the metadata manifest and the per-sticker blobs;
    /// writes after launch happen on `PackPersistence`.
    init(directory: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        let outcome = PackStorage.load(in: directory)
        self.directory = directory
        self.persistence = PackPersistence(
            lastSaved: PackStorage.index(outcome.packs),
            filesAreConsistent: outcome.blobsMatchFiles
        )
        self.packs = outcome.packs
        self.persistenceError = outcome.message
        self.canRepairOrphans = outcome.isComplete
        self.fileIsKnownGood = outcome.isKnownGood
    }

    /// Clears the current persistence message, e.g. after the alert is dismissed.
    func clearPersistenceError() {
        persistenceError = nil
    }

    // MARK: - Mutations

    @discardableResult
    func createPack(named name: String = "Untitled Pack") -> StickerPack {
        let pack = StickerPack(name: name)
        let previous = packs
        packs.append(pack)
        commit(previous: previous)
        return pack
    }

    /// Validates and inserts an imported pack, then persists it.
    ///
    /// Imported packs may hold fewer than WhatsApp's minimum of 3, so the
    /// minimum isn't enforced here — but a pack must be non-empty, within
    /// `Limits.maxStickers`, and single-kind. Rejected packs aren't stored; their
    /// already-copied source files are deleted and the reason is surfaced through
    /// `persistenceError`.
    @discardableResult
    func importPack(_ pack: StickerPack) -> Bool {
        guard !pack.stickers.isEmpty,
              pack.stickers.count <= Limits.maxStickers,
              !pack.isMixed else {
            deleteUnreferencedSources(in: pack)
            persistenceError = String(
                localized: "This pack couldn't be imported: it's empty, too large, or mixes sticker types."
            )
            return false
        }
        let previous = packs
        packs.append(pack)
        commit(previous: previous)
        return true
    }

    func pack(with id: UUID) -> StickerPack? {
        packs.first { $0.id == id }
    }

    func add(_ item: StickerItem, to packID: UUID) throws {
        guard let index = packs.firstIndex(where: { $0.id == packID }) else { return }
        var pack = packs[index]

        // Packs are single-kind: adding the other kind would mix them.
        if let existing = pack.stickers.first, existing.kind != item.kind {
            throw StickerPack.ValidationError.mixedKinds
        }
        guard pack.stickers.count < Limits.maxStickers else {
            throw StickerPack.ValidationError.tooMany(Limits.maxStickers)
        }

        let previous = packs
        pack.stickers.append(item)
        packs[index] = pack
        commit(previous: previous)
    }

    /// Removes a sticker and, once the new manifest is safely written, its media.
    func removeSticker(_ stickerID: UUID, from packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }),
              let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.id == stickerID }) else { return }

        let previous = packs
        let sticker = packs[packIndex].stickers.remove(at: stickerIndex)
        var media = [
            PackStorage.stickerURL(packID: packID, stickerID: stickerID, in: directory),
            PackStorage.previewURL(packID: packID, stickerID: stickerID, in: directory)
        ]
        if let source = sticker.source {
            media.append(StickerSourceStore.url(for: source))
        }
        if let sound = sticker.sound {
            media.append(
                PackStorage.soundURL(
                    packID: packID,
                    stickerID: stickerID,
                    container: sound.container,
                    in: directory
                )
            )
        }
        commit(previous: previous, removing: media)
    }

    /// Replaces a sticker in place, keeping its order.
    ///
    /// Primary lookup is by id. Re-encoding an edited sticker (via
    /// `StickerFactory`) produces a fresh id, so when no id matches we fall back
    /// to the sticker's unique source file and keep the original stable id.
    func updateSticker(_ sticker: StickerItem, in packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }) else { return }
        let stickers = packs[packIndex].stickers
        let previous = packs

        if let index = stickers.firstIndex(where: { $0.id == sticker.id }) {
            var updated = sticker
            // Re-encoding an edit rebuilds the item without its sound; keep the
            // one already attached so adjusting a sticker never mutes it.
            if updated.sound == nil { updated.sound = stickers[index].sound }
            packs[packIndex].stickers[index] = updated
        } else if let source = sticker.source,
                  let index = stickers.firstIndex(where: { $0.source == source }) {
            let existing = stickers[index]
            packs[packIndex].stickers[index] = StickerItem(
                id: existing.id,
                kind: sticker.kind,
                emojis: sticker.emojis,
                stickerData: sticker.stickerData,
                previewData: sticker.previewData,
                source: sticker.source,
                sound: sticker.sound ?? existing.sound
            )
        } else {
            return
        }
        commit(previous: previous)
    }

    /// Attaches (`sound != nil`) or removes a sticker's companion sound.
    ///
    /// The persisted blob follows the manifest: `PackPersistence` deletes the
    /// old file when the new sticker has none, and writes the new container.
    func setSound(_ sound: SoundClip?, for stickerID: UUID, in packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }),
              let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.id == stickerID }) else { return }
        let previous = packs
        packs[packIndex].stickers[stickerIndex].sound = sound
        commit(previous: previous)
    }

    /// Reorders stickers, e.g. from a SwiftUI `ForEach` `.onMove`.
    func moveStickers(in packID: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let index = packs.firstIndex(where: { $0.id == packID }) else { return }
        var stickers = packs[index].stickers
        let previous = packs

        let moving = fromOffsets.sorted().map { stickers[$0] }
        for offset in fromOffsets.sorted(by: >) {
            stickers.remove(at: offset)
        }
        let removedBeforeDestination = fromOffsets.filter { $0 < toOffset }.count
        let insertion = max(0, min(toOffset - removedBeforeDestination, stickers.count))
        stickers.insert(contentsOf: moving, at: insertion)

        packs[index].stickers = stickers
        commit(previous: previous)
    }

    /// Moves a sticker to index 0 so it becomes the pack's tray/cover image.
    func setCover(_ stickerID: UUID, in packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }),
              let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.id == stickerID }),
              stickerIndex != 0 else { return }
        let previous = packs
        let sticker = packs[packIndex].stickers.remove(at: stickerIndex)
        packs[packIndex].stickers.insert(sticker, at: 0)
        commit(previous: previous)
    }

    /// Duplicates a sticker next to the original with a new id. The source file
    /// is copied too, so deleting one copy can't remove the other's media. If the
    /// copy fails, nothing is inserted — a copy with no source would silently be
    /// uneditable.
    func duplicateSticker(_ stickerID: UUID, in packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }),
              let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.id == stickerID }),
              packs[packIndex].stickers.count < Limits.maxStickers else { return }

        let original = packs[packIndex].stickers[stickerIndex]
        var copiedSource: StickerSource?
        if let source = original.source {
            guard let copy = StickerSourceStore.duplicate(source) else {
                persistenceError = String(localized: "Couldn't duplicate this sticker.")
                return
            }
            copiedSource = copy
        }

        let previous = packs
        let copy = StickerItem(
            kind: original.kind,
            emojis: original.emojis,
            stickerData: original.stickerData,
            previewData: original.previewData,
            source: copiedSource,
            // The bytes are shared; the copy gets its own file under its id.
            sound: original.sound
        )
        packs[packIndex].stickers.insert(copy, at: stickerIndex + 1)
        commit(previous: previous)
    }

    /// Removes a pack and, once the new manifest is safely written, its media.
    func removePack(_ packID: UUID) {
        guard let pack = packs.first(where: { $0.id == packID }) else { return }
        let previous = packs
        var media = [
            PackStorage.packStickerDirectory(packID: packID, in: directory),
            PackStorage.packPreviewDirectory(packID: packID, in: directory),
            PackStorage.packSoundDirectory(packID: packID, in: directory)
        ]
        media.append(contentsOf: pack.stickers.compactMap { sticker in
            sticker.source.map { StickerSourceStore.url(for: $0) }
        })
        packs.removeAll { $0.id == packID }
        commit(previous: previous, removing: media)
    }

    func rename(_ packID: UUID, to name: String) {
        guard let index = packs.firstIndex(where: { $0.id == packID }) else { return }
        let previous = packs
        packs[index].name = name
        commit(previous: previous)
    }

    /// Assigns (or clears) a pack's folder. Blank strings clear the folder.
    func setFolder(_ folder: String?, for packID: UUID) {
        guard let index = packs.firstIndex(where: { $0.id == packID }) else { return }
        let trimmed = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = packs
        packs[index].folder = (trimmed?.isEmpty ?? true) ? nil : trimmed
        commit(previous: previous)
    }

    /// All distinct, non-empty folders, sorted for display.
    var folders: [String] {
        Set(packs.compactMap { $0.folder }).sorted()
    }

    func setEmojis(_ emojis: [String], for stickerID: UUID, in packID: UUID) {
        guard let packIndex = packs.firstIndex(where: { $0.id == packID }),
              let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.id == stickerID }) else { return }
        let previous = packs
        packs[packIndex].stickers[stickerIndex].emojis = Array(emojis.prefix(Limits.maxEmojisPerSticker))
        commit(previous: previous)
    }

    // MARK: - Orphan repair

    /// Deletes files in `Sources/` that no pack's `sticker.source` references.
    ///
    /// Explicit repair action only; `init` never runs it. It refuses to run
    /// unless a manifest was decoded completely, because a missing or partially
    /// recovered library would make every source look orphaned. Only regular
    /// files directly inside `Sources/` are removed (directories are kept).
    func reconcileSources() {
        guard canRepairOrphans else {
            persistenceError = String(localized: "The library isn't fully loaded, so cleanup was skipped.")
            return
        }

        let fileManager = FileManager.default
        let sourcesURL = directory.appendingPathComponent("Sources", isDirectory: true)
        guard let files = try? fileManager.contentsOfDirectory(
            at: sourcesURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return }

        let referenced = Set(packs.flatMap { $0.stickers.compactMap { $0.source?.fileName } })
        for file in files where !referenced.contains(file.lastPathComponent) {
            let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isRegular else { continue }
            try? fileManager.removeItem(at: file)
        }
        persistenceError = nil
    }

    /// Test seam: waits until the save queued by the latest mutation finishes.
    func waitForPendingSaves() async {
        if let saveTask {
            await saveTask.value
        }
    }

    // MARK: - Persistence

    /// Applies a mutation snapshot to the writer. Saves are chained so writes
    /// land in mutation order; a newer mutation never cancels an older write.
    private func commit(previous: [StickerPack], removing media: [URL] = []) {
        saveGeneration += 1
        let generation = saveGeneration
        let snapshot = packs
        let rotate = fileIsKnownGood
        let storeDirectory = directory
        let writer = persistence
        let earlier = saveTask

        saveTask = Task { [weak self] in
            if let earlier {
                await earlier.value
            }
            let result = await writer.save(current: snapshot, in: storeDirectory, rotateBackup: rotate)
            self?.finish(result, generation: generation, previous: previous, removing: media)
        }
    }

    private func finish(
        _ result: PackPersistence.SaveResult,
        generation: Int,
        previous: [StickerPack],
        removing media: [URL]
    ) {
        switch result {
        case .success:
            fileIsKnownGood = true
            canRepairOrphans = true
            for url in media {
                try? FileManager.default.removeItem(at: url)
            }
            if generation == saveGeneration {
                persistenceError = nil
            }
        case .failure(let message):
            fileIsKnownGood = false
            canRepairOrphans = false
            // Only the newest mutation owns `packs`; a stale failure would undo a
            // newer change that is already queued.
            guard generation == saveGeneration else { return }
            packs = previous
            persistenceError = message
        }
    }

    /// Deletes source files carried by a rejected import, unless another pack
    /// already references them.
    private func deleteUnreferencedSources(in pack: StickerPack) {
        let referenced = Set(packs.flatMap { $0.stickers.compactMap { $0.source?.fileName } })
        for source in pack.stickers.compactMap(\.source) where !referenced.contains(source.fileName) {
            StickerSourceStore.delete(source)
        }
    }
}
