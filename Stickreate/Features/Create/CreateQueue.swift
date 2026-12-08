import SwiftUI
import UIKit
import PhotosUI
import Observation

/// Entry point for media that arrives from outside the Create tab (open-in,
/// share, the Library file importer). The files land in the shared queue and
/// `arrivals` changes so the shell can select the Create tab.
@MainActor
@Observable
final class IncomingMedia {
    static let shared = IncomingMedia()

    /// Bumped once per `enqueue` call that carried files.
    private(set) var arrivals = 0

    private init() {}

    func enqueue(urls: [URL]) {
        guard !urls.isEmpty else { return }
        CreateQueue.shared.addFiles(urls)
        arrivals += 1
    }
}

/// What kind of media a queue row holds.
enum CreateMedia: Equatable {
    case photo
    case video
    case gif

    init(_ source: StickerSource) {
        switch source {
        case .image: self = .photo
        case .video: self = .video
        case .gif: self = .gif
        }
    }

    var kind: StickerKind {
        switch self {
        case .photo: .static
        case .video, .gif: .animated
        }
    }

    var label: String {
        switch self {
        case .photo: String(localized: "Photo")
        case .video: String(localized: "Video")
        case .gif: String(localized: "GIF")
        }
    }

    var symbol: String {
        switch self {
        case .photo: "photo"
        case .video: "video.fill"
        case .gif: "photo.stack"
        }
    }
}

/// The Create tab's work list. Every item moves on its own through
/// importing, queued, processing and ready (or failed), so one failure never
/// takes the other rows with it.
@MainActor
@Observable
final class CreateQueue {
    static let shared = CreateQueue()

    enum Phase: Equatable {
        /// Copying the picked media into app storage.
        case importing
        /// In storage, waiting for a turn (or for the user, see `autoCreate`).
        case queued
        /// Building the sticker. `fraction` is nil while the stage has no
        /// measurable progress.
        case processing(stage: String, fraction: Double?)
        case ready
        case failed(String)
    }

    struct Item: Identifiable {
        let id: UUID
        var source: StickerSource?
        var media: CreateMedia?
        var phase: Phase
        /// Photos and GIFs are created with defaults as soon as they are
        /// queued. Videos wait for the user (trim first) unless they ask for
        /// defaults.
        var autoCreate = false
        var sticker: StickerItem?
        /// Short description of what was done to the item.
        var note: String?
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let message: String
        var isError = false
    }

    struct CommitSummary {
        let packID: UUID
        let packName: String
        let added: Int
        let failed: Int
    }

    private(set) var items: [Item] = []

    /// One-shot message for the view to show as a banner.
    var notice: Notice?

    @ObservationIgnored private var importers: [UUID: @MainActor () async throws -> StickerSource] = [:]
    @ObservationIgnored private var createTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var createWorker: Task<Void, Never>?
    @ObservationIgnored private var importWorker: Task<Void, Never>?
    @ObservationIgnored private var rejectedInBatch = 0

    private init() {}

    // MARK: - Derived state

    var capacityLeft: Int { max(0, Limits.maxStickers - items.count) }

    var readyCount: Int { items.filter { $0.phase == .ready }.count }

    var failedCount: Int {
        items.filter { if case .failed = $0.phase { true } else { false } }.count
    }

    /// Items the user has to open before they can be added.
    var needsEditCount: Int {
        items.filter { $0.phase == .queued && !$0.autoCreate }.count
    }

    /// Items still importing or being created.
    var busyCount: Int {
        items.filter {
            switch $0.phase {
            case .importing, .processing: true
            case .queued: $0.autoCreate
            default: false
            }
        }.count
    }

    /// The kind the queue is locked to by its first resolved item.
    var lockedKind: StickerKind? {
        items.compactMap { $0.media?.kind }.first
    }

    func item(_ id: UUID) -> Item? {
        items.first { $0.id == id }
    }

    func source(for id: UUID) -> StickerSource? {
        item(id)?.source
    }

    /// "Photo 2" style name: the ordinal counts items of the same media.
    func title(for item: Item) -> String {
        guard let media = item.media else { return String(localized: "Importing") }
        var ordinal = 0
        for other in items {
            if other.media == media { ordinal += 1 }
            if other.id == item.id { break }
        }
        return "\(media.label) \(max(ordinal, 1))"
    }

    // MARK: - Adding media

    func addPicked(_ picks: [PhotosPickerItem]) {
        guard !picks.isEmpty else { return }
        let room = capacityLeft
        for pick in picks.prefix(room) {
            addPlaceholder { try await StickerSourceStore.importPicked(pick) }
        }
        reportOverflow(picks.count - min(picks.count, room))
        pumpImports()
    }

    func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let room = capacityLeft
        for url in urls.prefix(room) {
            addPlaceholder {
                let source = try await StickerSourceStore.importFile(at: url)
                Self.removeStagedCopy(url)
                return source
            }
        }
        for url in urls.dropFirst(room) {
            Self.removeStagedCopy(url)
        }
        reportOverflow(urls.count - min(urls.count, room))
        pumpImports()
    }

    func addCaptured(_ image: UIImage) {
        guard capacityLeft > 0 else {
            reportOverflow(1)
            return
        }
        addPlaceholder {
            try await Task.detached(priority: .userInitiated) {
                try StickerSourceStore.saveImage(image, id: UUID())
            }.value
        }
        pumpImports()
    }

    /// Sources that were already copied into storage (drag and drop).
    func addDropped(_ sources: [StickerSource]) {
        var overflow = 0
        for source in sources {
            guard items.count < Limits.maxStickers else {
                StickerSourceStore.delete(source)
                overflow += 1
                continue
            }
            let id = UUID()
            items.append(Item(id: id, source: nil, media: nil, phase: .importing))
            accept(source, for: id)
        }
        reportOverflow(overflow)
        finishBatch()
    }

    private func addPlaceholder(_ importer: @escaping @MainActor () async throws -> StickerSource) {
        let id = UUID()
        items.append(Item(id: id, source: nil, media: nil, phase: .importing))
        importers[id] = importer
    }

    private func reportOverflow(_ count: Int) {
        guard count > 0 else { return }
        notice = Notice(
            message: String(localized: "A pack holds up to \(Limits.maxStickers) stickers. Skipped \(count)."),
            isError: true
        )
    }

    /// Staged copies made by the import router live in `Incoming-<uuid>`.
    private static func removeStagedCopy(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("Incoming-") else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Import pump

    private func pumpImports() {
        guard importWorker == nil else { return }
        importWorker = Task { @MainActor [weak self] in
            while let queue = self, let id = queue.nextImportID() {
                await queue.runImport(id)
            }
            self?.importWorker = nil
            self?.finishBatch()
        }
    }

    private func nextImportID() -> UUID? {
        items.first { $0.phase == .importing && importers[$0.id] != nil }?.id
    }

    private func runImport(_ id: UUID) async {
        guard let importer = importers[id] else { return }
        do {
            let source = try await importer()
            importers[id] = nil
            accept(source, for: id)
        } catch {
            // Keep the importer so Retry can run it again.
            setPhase(id, .failed(Self.message(for: error)))
        }
    }

    /// Takes an imported source into its row, or deletes it when the kind does
    /// not match the rest of the queue (a pack holds one kind).
    private func accept(_ source: StickerSource, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            StickerSourceStore.delete(source)
            return
        }
        let media = CreateMedia(source)
        if let locked = kindLocked(excluding: id), locked != media.kind {
            StickerSourceStore.delete(source)
            items.remove(at: index)
            rejectedInBatch += 1
            return
        }
        items[index].source = source
        items[index].media = media
        items[index].phase = .queued
        items[index].autoCreate = media != .video
        startCreateWorker()
    }

    private func kindLocked(excluding id: UUID) -> StickerKind? {
        items.first { $0.id != id && $0.media != nil }?.media?.kind
    }

    private func finishBatch() {
        guard rejectedInBatch > 0 else { return }
        rejectedInBatch = 0
        let kept = items.filter { $0.media != nil }.count
        let text: String
        switch lockedKind {
        case .static:
            text = String(localized: "Only one kind per pack. Kept \(kept) photos.")
        case .animated:
            text = String(localized: "Only one kind per pack. Kept \(kept) videos and GIFs.")
        case nil:
            text = String(localized: "Only one kind per pack.")
        }
        notice = Notice(message: text)
    }

    // MARK: - Creating stickers

    private func startCreateWorker() {
        guard createWorker == nil else { return }
        createWorker = Task { @MainActor [weak self] in
            while let queue = self, let id = queue.nextCreatableID() {
                let task = Task { @MainActor in await queue.runCreate(id) }
                queue.createTasks[id] = task
                await task.value
                queue.createTasks[id] = nil
            }
            self?.createWorker = nil
        }
    }

    private func nextCreatableID() -> UUID? {
        items.first { $0.phase == .queued && $0.autoCreate && $0.source != nil }?.id
    }

    private func runCreate(_ id: UUID) async {
        guard let source = item(id)?.source else { return }
        setPhase(id, .processing(stage: String(localized: "Preparing"), fraction: nil))
        let relay: @Sendable (StickerCreationStage) -> Void = { [weak self] stage in
            Task { @MainActor in self?.apply(stage: stage, to: id) }
        }
        do {
            let sticker = try await Self.makeDefaultSticker(source: source, onStage: relay)
            if Task.isCancelled { return }
            finishCreate(id, sticker: sticker, note: nil)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            setPhase(id, .failed(Self.message(for: error)))
        }
    }

    nonisolated private static func makeDefaultSticker(
        source: StickerSource,
        onStage: @escaping @Sendable (StickerCreationStage) -> Void
    ) async throws -> StickerItem {
        switch source {
        case .image:
            return try await Task.detached(priority: .userInitiated) {
                guard let image = StickerSourceStore.image(for: source) else {
                    throw StickerFactory.Failure.empty
                }
                return try StickerFactory.encodeStatic(image, source: source, onStage: onStage)
            }.value

        case .video:
            let draft = try await StickerFactory.loadVideoDraft(from: source)
            guard draft.duration > 0 else { throw StickerFactory.Failure.empty }
            let upper = min(draft.duration, Limits.maxAnimationDuration)
            return try await StickerFactory.makeAnimatedSticker(
                from: draft,
                range: 0...upper,
                fps: 0,
                removeBackground: false,
                source: source,
                onStage: onStage
            )

        case .gif:
            return try await StickerFactory.makeAnimatedSticker(
                fromGIFSource: source,
                onStage: onStage
            )
        }
    }

    private func apply(stage: StickerCreationStage, to id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .processing = items[index].phase else { return }
        let name: String
        switch stage {
        case .loading: name = String(localized: "Preparing")
        case .extracting: name = String(localized: "Extracting frames")
        case .cutting: name = String(localized: "Intelligent Cut")
        case .compressing: name = String(localized: "Optimizing WebP")
        case .optimizing: name = String(localized: "Optimizing WebP")
        case .saving: name = String(localized: "Saving")
        case .done: return
        }
        // Never show 100% before the sticker is stored.
        let fraction = stage.fraction.map { min($0, 0.99) }
        items[index].phase = .processing(stage: name, fraction: fraction)
    }

    private func finishCreate(_ id: UUID, sticker: StickerItem, note: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].sticker = sticker
        items[index].note = note ?? defaultNote(for: items[index].media)
        items[index].phase = .ready
    }

    private func defaultNote(for media: CreateMedia?) -> String {
        switch media {
        case .photo, nil: String(localized: "Original background")
        case .video: String(localized: "First 10 s, original background")
        case .gif: String(localized: "Original GIF")
        }
    }

    /// Stops a running creation. The row waits for the user instead of
    /// restarting on its own.
    func cancelCreate(_ id: UUID) {
        createTasks[id]?.cancel()
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].autoCreate = false
        items[index].phase = .queued
    }

    /// Creates the item with defaults (videos wait for this) or tries a failed
    /// item again.
    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].source == nil {
            items[index].phase = .importing
            pumpImports()
        } else {
            items[index].autoCreate = true
            items[index].phase = .queued
            startCreateWorker()
        }
    }

    /// Stores the result of an editor. The row becomes ready right away.
    func applyEdit(_ id: UUID, sticker: StickerItem, note: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        createTasks[id]?.cancel()
        items[index].sticker = sticker
        items[index].note = note
        items[index].phase = .ready
    }

    // MARK: - Removing

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        createTasks[id]?.cancel()
        importers[id] = nil
        if let source = items[index].source {
            StickerSourceStore.delete(source)
        }
        items.remove(at: index)
    }

    func removeAll() {
        for id in items.map(\.id) { remove(id) }
    }

    // MARK: - Adding to a pack

    /// Adds every ready item to `packID`. Items that cannot be added stay in
    /// the queue as failed rows; the rest are removed once stored.
    func commit(to packID: UUID, store: PackStore) -> CommitSummary? {
        guard let pack = store.pack(with: packID) else { return nil }
        let keepSources = SettingsStore.shared.shouldPersistOriginalSources
        var added = 0
        var failed = 0

        for entry in items where entry.phase == .ready {
            guard let sticker = entry.sticker else { continue }
            var toAdd = sticker
            if !keepSources { toAdd.source = nil }
            do {
                try store.add(toAdd, to: packID)
                if !keepSources, let source = sticker.source {
                    StickerSourceStore.delete(source)
                }
                // Stored: the pack owns the source now, so only the row goes.
                items.removeAll { $0.id == entry.id }
                added += 1
            } catch {
                setPhase(entry.id, .failed(Self.message(for: error)))
                failed += 1
            }
        }
        return CommitSummary(packID: packID, packName: pack.name, added: added, failed: failed)
    }

    // MARK: - Helpers

    private func setPhase(_ id: UUID, _ phase: Phase) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].phase = phase
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
