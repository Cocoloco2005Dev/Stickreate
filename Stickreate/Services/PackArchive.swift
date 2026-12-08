import Foundation
import UIKit
import ZIPFoundation

/// Shareable archive of one or more packs.
///
/// The container is a ZIP so it is generic and interoperable: a WhatsApp
/// `contents.json` manifest plus WebP stickers and a PNG tray. Other sticker
/// tools can read it and we can read theirs. The legacy JSON pack file is still
/// importable, and archives carrying the older `.wasticker` extension are still
/// accepted.
///
/// Every sticker is validated against WhatsApp's real limits on import (WebP,
/// 512×512, byte budget) instead of trusting the manifest's
/// `animated_sticker_pack` flag: the kind is derived from the bytes.
enum PackArchive {
    enum Failure: LocalizedError, Equatable {
        case invalid
        case unsupportedVersion
        case tooManyStickers
        case mixedKinds
        case payloadTooLarge
        case unsupportedFormat
        case wrongDimensions(Int, Int)
        case multiplePacks(Int)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .invalid:
                String(localized: "This isn't a valid sticker pack file.")
            case .unsupportedVersion:
                String(localized: "This pack was made with a newer version of Stickreate.")
            case .tooManyStickers:
                String(localized: "This pack has too many stickers (WhatsApp allows up to \(Limits.maxStickers)).")
            case .mixedKinds:
                String(localized: "This pack mixes static and animated stickers, which WhatsApp can't import.")
            case .payloadTooLarge:
                String(localized: "This pack is too large to import.")
            case .unsupportedFormat:
                String(localized: "This pack contains a sticker that isn't a WebP file. WhatsApp sticker packs use WebP.")
            case .wrongDimensions(let width, let height):
                String(localized: "This pack contains a \(width) × \(height) sticker. WhatsApp stickers are 512 × 512.")
            case .multiplePacks(let count):
                String(localized: "This file contains \(count) sticker packs. Import them one at a time.")
            case .failed(let message):
                message
            }
        }
    }

    /// Canonical extension for exports.
    static let fileExtension = "stickreatepack"
    /// Extensions the importer (and the UI file router) should treat as packs.
    /// `.wasticker` is the older name; it stays readable.
    static let fileExtensions: Set<String> = ["stickreatepack", "wasticker"]

    private static let legacyFormatIdentifier = "stickreate.pack"
    private static let legacyVersion = 1
    /// ZIP local-file-header magic: "PK".
    private static let zipMagic: [UInt8] = [0x50, 0x4B]

    /// Decompression caps aligned to WhatsApp: a sticker entry can't exceed the
    /// animated budget, an optional sound entry can't exceed 1 MB, and a full
    /// archive can't exceed 30 of each plus a tray.
    private static let maxEntryBytes = Limits.maxAnimatedBytes
    private static let maxSoundBytes = SoundClip.maxBytes
    private static let maxTotalBytes = Limits.maxStickers * (Limits.maxAnimatedBytes + SoundClip.maxBytes)
        + Limits.maxTrayBytes

    /// Optional companion-audio manifest. Absent in every pack exported before
    /// sound existed, so its absence is never an error.
    private static let soundManifestPath = "sounds.json"

    private struct SoundManifest: Codable {
        var sounds: [SoundEntry]
    }

    private struct SoundEntry: Codable {
        var imageFile: String
        var audioFile: String
        var duration: TimeInterval
        var source: SoundClip.Source
        var container: SoundClip.Container

        enum CodingKeys: String, CodingKey {
            case imageFile = "image_file"
            case audioFile = "audio_file"
            case duration
            case source
            case container
        }
    }

    // MARK: - Public API

    /// Builds a `.stickreatepack` ZIP for `pack`.
    ///
    /// Entries: `contents.json` (WhatsApp single-pack manifest), `cover.png`
    /// (96×96 tray from the first sticker's preview), `1.webp`, `2.webp`, … (each
    /// sticker's bytes verbatim), `author.txt`, `title.txt`.
    static func exportData(_ pack: StickerPack) throws -> Data {
        guard !pack.stickers.isEmpty else { throw Failure.invalid }
        guard !pack.isMixed else { throw Failure.mixedKinds }
        guard let first = pack.stickers.first else { throw Failure.invalid }
        guard let preview = UIImage(data: first.previewData),
              let cover = StickerEncoder.trayIcon(from: preview) else {
            throw Failure.failed(String(localized: "Couldn't build this pack's tray icon."))
        }

        let isAnimated = pack.kind == .animated
        let manifest = makeManifest(pack, isAnimated: isAnimated)
        guard JSONSerialization.isValidJSONObject(manifest),
              let manifestData = try? JSONSerialization.data(
                  withJSONObject: manifest,
                  options: [.prettyPrinted, .sortedKeys]
              ) else {
            throw Failure.failed(String(localized: "Couldn't build the pack manifest."))
        }

        let sounds: [(index: Int, clip: SoundClip)] = pack.stickers.enumerated().compactMap { index, sticker in
            sticker.sound.map { (index: index, clip: $0) }
        }

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("pack-\(UUID().uuidString)")
            .appendingPathExtension("zip")
        defer { try? FileManager.default.removeItem(at: temporary) }

        let started = CFAbsoluteTimeGetCurrent()
        do {
            // Scope the archive so it is released (closing/flushing its backing
            // file) before we read the finished ZIP back off disk.
            do {
                let archive = try Archive(url: temporary, accessMode: .create)
                try add(archive, path: "contents.json", data: manifestData, compressed: true)
                try add(archive, path: "cover.png", data: cover, compressed: false)
                for (index, sticker) in pack.stickers.enumerated() {
                    try add(archive, path: "\(index + 1).webp", data: sticker.stickerData, compressed: false)
                }
                if !sounds.isEmpty {
                    let entries = sounds.map { entry in
                        SoundEntry(
                            imageFile: "\(entry.index + 1).webp",
                            audioFile: soundPath(entry.index + 1, entry.clip.container),
                            duration: entry.clip.duration,
                            source: entry.clip.source,
                            container: entry.clip.container
                        )
                    }
                    let soundData = try JSONEncoder().encode(SoundManifest(sounds: entries))
                    try add(archive, path: soundManifestPath, data: soundData, compressed: true)
                    for entry in sounds {
                        try add(
                            archive,
                            path: soundPath(entry.index + 1, entry.clip.container),
                            data: entry.clip.data,
                            compressed: false
                        )
                    }
                }
                try add(archive, path: "author.txt", data: Data(pack.publisher.utf8), compressed: true)
                try add(archive, path: "title.txt", data: Data(pack.name.utf8), compressed: true)
            }
            let data = try Data(contentsOf: temporary)
            Log.timing(
                .archive,
                "export bytes=\(data.count) stickers=\(pack.stickers.count) entries=\(pack.stickers.count + 4)",
                ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
            )
            return data
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
    }

    /// Imports every pack in the file. A multi-pack `contents.json` is reported
    /// as a whole so the caller can decide to import all of them.
    static func importPacks(from data: Data) throws -> [StickerPack] {
        guard !data.isEmpty else { throw Failure.invalid }
        let started = CFAbsoluteTimeGetCurrent()
        let packs = data.starts(with: zipMagic)
            ? try importZIP(data)
            : [try importLegacyJSON(data)]
        for pack in packs {
            try validate(pack)
        }
        Log.timing(
            .archive,
            "import bytes=\(data.count) packs=\(packs.count) stickers=\(packs.reduce(0) { $0 + $1.stickers.count })",
            ms: (CFAbsoluteTimeGetCurrent() - started) * 1000
        )
        return packs
    }

    /// Imports a single-pack file. A file with several packs is rejected with a
    /// message that points at `importPacks(from:)` instead of silently dropping
    /// the extra packs.
    static func importPack(from data: Data) throws -> StickerPack {
        let packs = try importPacks(from: data)
        if packs.count == 1, let pack = packs.first {
            return pack
        }
        if packs.isEmpty {
            throw Failure.invalid
        }
        throw Failure.multiplePacks(packs.count)
    }

    /// Sniffs pack bytes by content, not by file extension.
    static func isPackData(_ data: Data) -> Bool {
        if data.starts(with: zipMagic) { return true }
        let text = String(decoding: data.prefix(4096), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("{")
            && (text.contains("\"stickreate.pack\"") || text.contains("\"sticker_packs\""))
    }

    /// Sniffs a file by content. The caller owns security-scoped access.
    static func isPackFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 4096)) ?? Data()
        return isPackData(data)
    }

    /// Rejects packs the app and WhatsApp can't hold: empty, over the sticker
    /// cap, or mixing static and animated stickers. The 3-sticker minimum is a
    /// WhatsApp export rule, not an import rule, so it isn't enforced here.
    private static func validate(_ pack: StickerPack) throws {
        if pack.stickers.isEmpty { throw Failure.invalid }
        if pack.stickers.count > Limits.maxStickers { throw Failure.tooManyStickers }
        if pack.isMixed { throw Failure.mixedKinds }
    }

    /// Writes the archive to a temporary file for sharing.
    static func writeTemporaryFile(_ pack: StickerPack) throws -> URL {
        let data = try exportData(pack)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(sanitizedFileName(pack.name))
            .appendingPathExtension(fileExtension)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
        return url
    }

    // MARK: - Export manifest

    private static func makeManifest(_ pack: StickerPack, isAnimated: Bool) -> [String: Any] {
        let stickers: [[String: Any]] = pack.stickers.enumerated().map { index, sticker in
            [
                "image_file": "\(index + 1).webp",
                "emojis": Array(sticker.emojis.prefix(Limits.maxEmojisPerSticker)),
                "accessibility_text": accessibilityText(
                    for: sticker,
                    packName: pack.name,
                    isAnimated: isAnimated
                )
            ]
        }
        return [
            "android_play_store_link": "",
            "ios_app_store_link": "",
            "sticker_packs": [[
                "identifier": sanitizedIdentifier(pack.id.uuidString),
                "name": String(pack.name.prefix(128)),
                "publisher": String(pack.publisher.prefix(128)),
                "tray_image_file": "cover.png",
                "image_data_version": "1",
                "animated_sticker_pack": isAnimated,
                "stickers": stickers
            ]]
        ]
    }

    /// WhatsApp caps accessibility text at 125 (static) / 255 (animated).
    private static func accessibilityText(for sticker: StickerItem, packName: String, isAnimated: Bool) -> String {
        let emojis = sticker.emojis.prefix(Limits.maxEmojisPerSticker).joined(separator: " ")
        let base = packName.isEmpty ? String(localized: "Sticker") : packName
        let text = emojis.isEmpty ? base : "\(base) \(emojis)"
        return String(text.prefix(isAnimated ? 255 : 125))
    }

    // MARK: - Import: ZIP

    private static func importZIP(_ data: Data) throws -> [StickerPack] {
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw Failure.invalid
        }
        // Reject a declared-expansion ZIP bomb before extracting anything.
        let total = archive.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
        guard total <= Int64(maxTotalBytes) else { throw Failure.payloadTooLarge }

        if let manifest = archive["contents.json"] {
            return try importManifest(
                try read(archive, manifest),
                archive: archive,
                sounds: readSoundManifest(archive)
            )
        }
        return [try importCommunity(archive)]
    }

    private static func importManifest(
        _ data: Data,
        archive: Archive,
        sounds: [String: SoundEntry]
    ) throws -> [StickerPack] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let packs = root["sticker_packs"] as? [[String: Any]],
              !packs.isEmpty else {
            throw Failure.invalid
        }
        return try packs.map { try importManifestPack($0, archive: archive, sounds: sounds) }
    }

    private static func importManifestPack(
        _ pack: [String: Any],
        archive: Archive,
        sounds: [String: SoundEntry]
    ) throws -> StickerPack {
        let name = (pack["name"] as? String) ?? "Imported Pack"
        let publisher = (pack["publisher"] as? String) ?? "Unknown"
        let tray = (pack["tray_image_file"] as? String)
            .flatMap { archive[$0] }
            .flatMap { try? read(archive, $0) }
            .flatMap(validTray)

        guard let entries = pack["stickers"] as? [[String: Any]], !entries.isEmpty else {
            throw Failure.invalid
        }
        guard entries.count <= Limits.maxStickers else { throw Failure.tooManyStickers }

        var stickers: [StickerItem] = []
        var kinds: Set<StickerKind> = []
        for entry in entries {
            guard let file = entry["image_file"] as? String,
                  let imageEntry = archive[file] else {
                throw Failure.invalid
            }
            let imageData = try read(archive, imageEntry)
            let kind = try validatedKind(of: imageData)
            kinds.insert(kind)
            let emojis = (entry["emojis"] as? [String]) ?? []
            stickers.append(
                StickerItem(
                    kind: kind,
                    emojis: Array(emojis.prefix(Limits.maxEmojisPerSticker)),
                    stickerData: imageData,
                    previewData: makePreview(imageData, fallback: tray),
                    source: nil,
                    sound: sound(for: file, archive: archive, sounds: sounds)
                )
            )
        }
        guard kinds.count <= 1 else { throw Failure.mixedKinds }
        return StickerPack(name: name, publisher: publisher, stickers: stickers)
    }

    /// Community layout: `title.txt` / `author.txt` plus image files. The kind
    /// comes from each WebP's own bytes.
    private static func importCommunity(_ archive: Archive) throws -> StickerPack {
        let name = string(in: archive, path: "title.txt") ?? "Imported Pack"
        let publisher = string(in: archive, path: "author.txt") ?? "Unknown"
        let tray = archive["cover.png"].flatMap { try? read(archive, $0) }.flatMap(validTray)
            ?? archive["cover.webp"].flatMap { try? read(archive, $0) }.flatMap(validTray)

        let metadata: Set<String> = ["contents.json", "title.txt", "author.txt", "cover.png", "cover.webp"]
        let images = archive
            .filter { entry in
                entry.type == .file
                    && !entry.path.hasPrefix("__MACOSX")
                    && !metadata.contains(entry.path.lowercased())
                    && isImagePath(entry.path)
            }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !images.isEmpty else { throw Failure.invalid }
        guard images.count <= Limits.maxStickers else { throw Failure.tooManyStickers }

        var stickers: [StickerItem] = []
        var kinds: Set<StickerKind> = []
        for entry in images {
            guard !isJPEGPath(entry.path) else { throw Failure.unsupportedFormat }
            let imageData = try read(archive, entry)
            let kind = try validatedKind(of: imageData)
            kinds.insert(kind)
            stickers.append(
                StickerItem(
                    kind: kind,
                    emojis: [],
                    stickerData: imageData,
                    previewData: makePreview(imageData, fallback: tray),
                    source: nil
                )
            )
        }
        guard kinds.count <= 1 else { throw Failure.mixedKinds }
        return StickerPack(name: name, publisher: publisher, stickers: stickers)
    }

    // MARK: - Import: companion sound

    /// Reads an optional sound for one image entry. A missing, oversized or
    /// corrupt sound is dropped; it never fails the whole pack import.
    private static func sound(
        for imageFile: String,
        archive: Archive,
        sounds: [String: SoundEntry]
    ) -> SoundClip? {
        guard let entry = sounds[imageFile],
              let archiveEntry = archive[entry.audioFile],
              let data = try? readSound(archive, archiveEntry),
              !data.isEmpty else {
            return nil
        }
        return SoundClip(
            duration: entry.duration,
            source: entry.source,
            container: entry.container,
            data: data
        )
    }

    private static func readSoundManifest(_ archive: Archive) -> [String: SoundEntry] {
        guard let manifestEntry = archive[soundManifestPath],
              let data = try? read(archive, manifestEntry),
              let manifest = try? JSONDecoder().decode(SoundManifest.self, from: data) else {
            return [:]
        }
        var map: [String: SoundEntry] = [:]
        for entry in manifest.sounds where map[entry.imageFile] == nil {
            map[entry.imageFile] = entry
        }
        return map
    }

    private static func soundPath(_ index: Int, _ container: SoundClip.Container) -> String {
        "sounds/\(index).\(container.fileExtension)"
    }

    /// Sound entries have their own 1 MB cap; the sticker cap is smaller.
    private static func readSound(_ archive: Archive, _ entry: Entry) throws -> Data {
        guard Int64(entry.uncompressedSize) <= Int64(maxSoundBytes) else {
            throw Failure.payloadTooLarge
        }
        var data = Data()
        _ = try archive.extract(entry, consumer: { chunk in
            data.append(chunk)
            if data.count > maxSoundBytes { throw Failure.payloadTooLarge }
        })
        guard data.count <= maxSoundBytes else { throw Failure.payloadTooLarge }
        return data
    }

    // MARK: - Import: legacy JSON

    private static func importLegacyJSON(_ data: Data) throws -> StickerPack {
        let archive: LegacyArchive
        do {
            archive = try JSONDecoder().decode(LegacyArchive.self, from: data)
        } catch {
            throw Failure.invalid
        }
        guard archive.format == legacyFormatIdentifier else { throw Failure.invalid }
        guard archive.version >= 1, archive.version <= legacyVersion else {
            throw Failure.unsupportedVersion
        }
        guard !archive.stickers.isEmpty else { throw Failure.invalid }
        guard archive.stickers.count <= Limits.maxStickers else { throw Failure.tooManyStickers }

        var stickers: [StickerItem] = []
        var kinds: Set<StickerKind> = []
        for archived in archive.stickers {
            guard let stickerData = Data(base64Encoded: archived.sticker) else { throw Failure.invalid }
            let kind = try validatedKind(of: stickerData)
            kinds.insert(kind)
            let preview = Data(base64Encoded: archived.preview).flatMap(validPreview)
                ?? makePreview(stickerData, fallback: nil)
            stickers.append(
                StickerItem(
                    kind: kind,
                    emojis: Array(archived.emojis.prefix(Limits.maxEmojisPerSticker)),
                    stickerData: stickerData,
                    previewData: preview,
                    source: nil
                )
            )
        }
        guard kinds.count <= 1 else { throw Failure.mixedKinds }
        return StickerPack(
            name: archive.name,
            publisher: archive.publisher,
            stickers: stickers,
            folder: normalizedFolder(archive.folder)
        )
    }

    private struct LegacyArchive: Codable {
        var format: String
        var version: Int
        var name: String
        var publisher: String
        var folder: String?
        var stickers: [LegacySticker]
    }

    private struct LegacySticker: Codable {
        var kind: StickerKind
        var emojis: [String]
        var sticker: String
        var preview: String
    }

    // MARK: - Validation helpers

    /// A WhatsApp sticker: WebP, exactly 512×512, within its kind's byte budget.
    /// The kind is read from the bytes, never from a manifest flag.
    private static func validatedKind(of data: Data) throws -> StickerKind {
        guard WebPFormat.isWebP(data) else { throw Failure.unsupportedFormat }
        guard let size = WebPFormat.dimensions(data) else { throw Failure.unsupportedFormat }
        guard size.width == Limits.canvas, size.height == Limits.canvas else {
            throw Failure.wrongDimensions(size.width, size.height)
        }
        let kind: StickerKind = WebPFormat.isAnimated(data) ? .animated : .static
        let limit = kind == .static ? Limits.maxStaticBytes : Limits.maxAnimatedBytes
        guard data.count <= limit else { throw Failure.payloadTooLarge }
        return kind
    }

    /// A tray must be a 96×96 PNG within the 50 KB budget.
    private static func validTray(_ data: Data) -> Data? {
        guard WebPFormat.isPNG(data),
              let size = WebPFormat.pixelSize(data),
              size.width == Limits.traySize,
              size.height == Limits.traySize,
              data.count <= Limits.maxTrayBytes else { return nil }
        return data
    }

    private static func validPreview(_ data: Data) -> Data? {
        data.isEmpty ? nil : data
    }

    // MARK: - ZIP helpers

    private static func add(_ archive: Archive, path: String, data: Data, compressed: Bool) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: compressed ? .deflate : .none,
            provider: { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                guard start < end else { return Data() }
                let lower = data.startIndex + start
                let upper = lower + (end - start)
                return Data(data[lower..<upper])
            }
        )
    }

    private static func read(_ archive: Archive, _ entry: Entry) throws -> Data {
        // Cap both the declared size and the bytes actually produced, so a
        // lying header can't slip a huge entry through.
        guard Int64(entry.uncompressedSize) <= Int64(maxEntryBytes) else { throw Failure.payloadTooLarge }
        var data = Data()
        _ = try archive.extract(entry, consumer: { chunk in
            data.append(chunk)
            if data.count > maxEntryBytes { throw Failure.payloadTooLarge }
        })
        guard data.count <= maxEntryBytes else { throw Failure.payloadTooLarge }
        return data
    }

    private static func string(in archive: Archive, path: String) -> String? {
        guard let entry = archive[path], let data = try? read(archive, entry) else { return nil }
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

    /// A square PNG preview for an imported sticker. Falls back to the pack tray
    /// (or the raw bytes) if decoding fails.
    private static func makePreview(_ stickerData: Data, fallback: Data?) -> Data {
        if let image = UIImage(data: stickerData),
           let png = StickerEncoder.previewPNG(from: image, size: CGFloat(Limits.canvas)) {
            return png
        }
        return fallback ?? stickerData
    }

    private static func isImagePath(_ path: String) -> Bool {
        ["webp", "png", "jpg", "jpeg", "gif"].contains((path as NSString).pathExtension.lowercased())
    }

    private static func isJPEGPath(_ path: String) -> Bool {
        ["jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
    }

    // MARK: - Helpers

    private static func normalizedFolder(_ folder: String?) -> String? {
        let trimmed = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    private static func sanitizedIdentifier(_ value: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_- .")
        let filtered = String(value.filter { allowed.contains($0) })
        return filtered.isEmpty ? UUID().uuidString : String(filtered.prefix(128))
    }

    /// Keeps the file name to a safe, readable subset of the pack name.
    private static func sanitizedFileName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_ .")
        let filtered = String(name.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return filtered.isEmpty ? "pack" : String(filtered.prefix(64))
    }
}
