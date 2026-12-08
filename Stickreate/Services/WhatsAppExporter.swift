import UIKit

/// Imports a finished pack into WhatsApp.
///
/// Mechanism (official): write the pack JSON to `UIPasteboard.general` under the
/// type `net.whatsapp.third-party.sticker-pack`, then open `whatsapp://stickerPack`.
/// Source: https://github.com/WhatsApp/stickers (iOS).
///
/// Every sticker is validated against WhatsApp's real contract before anything
/// touches the pasteboard, including stickers that came from an imported pack:
/// WebP bytes, 512×512, byte budget, animation timing, single kind, 3…30 count.
@MainActor
enum WhatsAppExporter {
    enum Failure: LocalizedError {
        case notInstalled
        case invalid(String)
        case tooFewStickers(Int)
        case tooManyStickers(Int)
        case invalidIdentifier
        case unsupportedFormat
        case wrongDimensions(Int, Int)
        case stickerTooLarge(Int, Int)
        case kindMismatch
        case frameTooShort(Int)
        case animationTooLong(Int)

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                String(localized: "WhatsApp isn't installed on this iPhone.")
            case .invalid(let message):
                message
            case .tooFewStickers(let minimum):
                String(localized: "A pack needs at least \(minimum) stickers.")
            case .tooManyStickers(let maximum):
                String(localized: "A pack can hold at most \(maximum) stickers.")
            case .invalidIdentifier:
                String(localized: "This pack has no usable identifier.")
            case .unsupportedFormat:
                String(localized: "This pack contains a sticker that isn't a WebP file.")
            case .wrongDimensions(let width, let height):
                String(localized: "This pack contains a \(width) × \(height) sticker. WhatsApp stickers are 512 × 512.")
            case .stickerTooLarge(let bytes, let maximum):
                String(localized: "This sticker is \(bytes) bytes, over WhatsApp's \(maximum)-byte limit.")
            case .kindMismatch:
                String(localized: "This sticker doesn't match the pack's static or animated type.")
            case .frameTooShort(let milliseconds):
                String(localized: "This animated sticker has a \(milliseconds) ms frame. WhatsApp needs at least 8 ms.")
            case .animationTooLong(let milliseconds):
                String(localized: "This animated sticker lasts \(milliseconds) ms. WhatsApp allows up to 10 seconds.")
            }
        }
    }

    /// Pasteboard type WhatsApp reads third-party packs from.
    static let pasteboardType = "net.whatsapp.third-party.sticker-pack"

    static var isWhatsAppInstalled: Bool {
        guard let url = URL(string: "whatsapp://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Validates a single-kind pack and exports it.
    ///
    /// Mixed packs can't be imported by WhatsApp in one go; callers should export
    /// `pack.staticStickers` and `pack.animatedStickers` separately through
    /// `export(stickers:kind:name:publisher:identifier:)`.
    ///
    /// The identifier is derived from the pack's stable `id` (never a fresh UUID
    /// per call) and `name`/`publisher` come straight from the pack, so
    /// re-exporting the same pack reuses the same identifier and updates the
    /// existing WhatsApp pack instead of creating a new one. WhatsApp has a known
    /// bug where it can still show a duplicate entry even when the identifier is
    /// unchanged.
    static func export(_ pack: StickerPack) throws {
        try pack.validate()
        Log.info(
            .export,
            "validation passed stickers=\(pack.stickers.count) mixed=\(pack.isMixed)"
        )
        guard !pack.isMixed else {
            throw Failure.invalid(
                String(localized: "This pack mixes static and animated stickers. Export each kind separately.")
            )
        }
        guard let kind = pack.kind else {
            throw Failure.invalid(String(localized: "This pack has no stickers."))
        }
        try export(
            stickers: pack.stickers,
            kind: kind,
            name: pack.name,
            publisher: pack.publisher,
            identifier: pack.id.uuidString
        )
    }

    /// Builds and imports a single-kind WhatsApp pack from `stickers`.
    ///
    /// `identifier` is sanitized to WhatsApp's accepted charset and
    /// `animated_sticker_pack` is set only for `kind == .animated`. The tray icon
    /// comes from the first sticker's `previewData`. Callers must pass a stable
    /// `identifier` for a given pack (and a distinct suffix per kind for a split
    /// mixed pack) so re-exports update the existing pack.
    static func export(
        stickers: [StickerItem],
        kind: StickerKind,
        name: String,
        publisher: String,
        identifier: String
    ) throws {
        let payload = try payload(
            stickers: stickers,
            kind: kind,
            name: name,
            publisher: publisher,
            identifier: identifier
        )
        stage(payload)
    }

    /// Builds the JSON WhatsApp reads, without writing the pasteboard or opening
    /// anything. Nonisolated so debug self-tests can call it off the main actor.
    nonisolated static func payload(
        stickers: [StickerItem],
        kind: StickerKind,
        name: String,
        publisher: String,
        identifier: String
    ) throws -> Data {
        guard stickers.count >= Limits.minStickers else {
            throw Failure.tooFewStickers(Limits.minStickers)
        }
        guard stickers.count <= Limits.maxStickers else {
            throw Failure.tooManyStickers(Limits.maxStickers)
        }
        guard let first = stickers.first else { throw Failure.invalid(String(localized: "This pack has no stickers.")) }

        let packIdentifier = sanitized(identifier, max: 128)
        guard !packIdentifier.isEmpty else { throw Failure.invalidIdentifier }

        let trayPNG = try trayPNG(from: first.previewData)
        let isAnimated = kind == .animated
        let stickerJSON: [[String: Any]] = try stickers.map { sticker in
            try validate(sticker, kind: kind)
            return [
                "image_data": sticker.stickerData.base64EncodedString(),
                "emojis": Array(sticker.emojis.prefix(Limits.maxEmojisPerSticker)),
                "accessibility_text": accessibilityText(for: sticker, name: name, isAnimated: isAnimated)
            ]
        }

        var payload: [String: Any] = [
            "identifier": packIdentifier,
            "name": String(name.prefix(128)),
            "publisher": String(publisher.prefix(128)),
            "tray_image": trayPNG.base64EncodedString(),
            "stickers": stickerJSON
        ]
        if isAnimated {
            payload["animated_sticker_pack"] = true
        }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload) else {
            throw Failure.invalid(String(localized: "Couldn't build the pack data."))
        }
        Log.info(.export, "payload bytes=\(data.count) stickers=\(stickers.count)")
        return data
    }

    /// Writes the pasteboard exactly once, then opens WhatsApp after a
    /// size-adaptive beat. No cancellation: if a second export starts while the
    /// first open is in flight, the second waits instead of killing the first
    /// (a killed open is the known source of WhatsApp error 1000).
    private static func stage(_ payload: Data) {
        let earlier = openTask
        openTask = Task { @MainActor in
            if let earlier {
                await earlier.value
            }
            await runOpenSequence(payload: payload)
        }
    }

    /// Latest write+open sequence. Chained, never cancelled.
    private static var openTask: Task<Void, Never>?

    /// Writes the pasteboard and opens WhatsApp after an adaptive delay, retrying
    /// the whole write+open once if the open completion reports failure.
    private static func runOpenSequence(payload: Data, isRetry: Bool = false) async {
        writePasteboard(payload)
        let delay = openDelay(forByteCount: payload.count)
        Log.info(.export, "open scheduled delay=\(delay)s retry=\(isRetry)")
        try? await Task.sleep(for: .seconds(delay))
        guard let url = URL(string: "whatsapp://stickerPack") else { return }

        let opened = await open(url)
        Log.info(.export, "open result success=\(opened) retry=\(isRetry)")
        if !opened, !isRetry {
            await runOpenSequence(payload: payload, isRetry: true)
        }
    }

    /// Single pasteboard transaction: one write, `.localOnly` so it never syncs,
    /// and a 120 s expiration so a late WhatsApp read doesn't hit an expired entry.
    static func writePasteboard(_ payload: Data) {
        UIPasteboard.general.setItems(
            [[pasteboardType: payload]],
            options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 120)]
        )
        Log.info(.export, "pasteboard write done bytes=\(payload.count)")
    }

    /// Size-adaptive pre-open delay, bounded to 0.4–1.0 s: small packs open
    /// sooner, multi-MB packs get longer for WhatsApp to read the pasteboard.
    /// Capped at 1.0 s — the community-tested open window is ~0.5–1.0 s.
    private static func openDelay(forByteCount bytes: Int) -> TimeInterval {
        let scaled = 0.4 + Double(bytes) / 4_000_000 * 0.6
        return min(max(scaled, 0.4), 1.0)
    }

    /// Opens WhatsApp's sticker importer and reports whether the system accepted it.
    private static func open(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { success in
                continuation.resume(returning: success)
            }
        }
    }

    /// Identifier charset WhatsApp accepts: a-z A-Z 0-9 _ - . and space, ≤ 128.
    nonisolated private static func sanitized(_ value: String, max: Int) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_- .")
        return String(value.filter { allowed.contains($0) }.prefix(max))
    }

    // MARK: - Validation

    private nonisolated static func validate(_ sticker: StickerItem, kind: StickerKind) throws {
        let data = sticker.stickerData
        guard WebPFormat.isWebP(data) else { throw Failure.unsupportedFormat }
        guard let size = WebPFormat.dimensions(data) else { throw Failure.unsupportedFormat }
        guard size.width == Limits.canvas, size.height == Limits.canvas else {
            throw Failure.wrongDimensions(size.width, size.height)
        }

        let limit = kind == .static ? Limits.maxStaticBytes : Limits.maxAnimatedBytes
        guard data.count <= limit else { throw Failure.stickerTooLarge(data.count, limit) }

        let isAnimated = WebPFormat.isAnimated(data)
        guard isAnimated == (kind == .animated) else { throw Failure.kindMismatch }
        guard isAnimated, let animation = WebPFormat.animation(in: data) else { return }

        let minimumFrameMS = Int((Limits.minFrameDuration * 1000).rounded())
        guard animation.shortestFrameMS >= minimumFrameMS else {
            throw Failure.frameTooShort(animation.shortestFrameMS)
        }
        let maximumMS = Int((Limits.maxAnimationDuration * 1000).rounded())
        guard animation.totalDurationMS <= maximumMS else {
            throw Failure.animationTooLong(animation.totalDurationMS)
        }
    }

    /// Per-sticker screen-reader text: its emojis, with the pack name as context.
    private nonisolated static func accessibilityText(
        for sticker: StickerItem,
        name: String,
        isAnimated: Bool
    ) -> String {
        let emojis = sticker.emojis.prefix(Limits.maxEmojisPerSticker).joined(separator: " ")
        let base = name.isEmpty ? String(localized: "Sticker") : name
        let text = emojis.isEmpty ? base : "\(base) \(emojis)"
        return String(text.prefix(isAnimated ? 255 : 125))
    }

    /// 96×96 PNG tray within the 50 KB budget, with a downscaled fallback that
    /// flattens transparency onto white when the first encode is rejected.
    private nonisolated static func trayPNG(from previewData: Data) throws -> Data {
        guard let preview = UIImage(data: previewData) else {
            throw Failure.invalid(String(localized: "This pack's preview image is missing."))
        }
        if let tray = StickerEncoder.trayIcon(from: preview), isValidTray(tray) {
            return tray
        }
        guard let fallback = flattenedTray(from: preview), isValidTray(fallback) else {
            throw Failure.invalid(String(localized: "Couldn't build this pack's tray icon."))
        }
        return fallback
    }

    private nonisolated static func isValidTray(_ data: Data) -> Bool {
        guard WebPFormat.isPNG(data),
              let size = WebPFormat.pixelSize(data),
              size.width == Limits.traySize,
              size.height == Limits.traySize else { return false }
        return data.count <= Limits.maxTrayBytes
    }

    private nonisolated static func flattenedTray(from image: UIImage) -> Data? {
        let side = CGFloat(Limits.traySize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let tray = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let size = image.size
            guard size.width > 0, size.height > 0 else { return }
            let scale = min(side / size.width, side / size.height)
            let width = size.width * scale
            let height = size.height * scale
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        return tray.pngData()
    }
}
