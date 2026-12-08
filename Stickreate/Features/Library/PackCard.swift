import SwiftUI
import UIKit

/// Where a pack stands for WhatsApp, shown as the card's status row.
enum PackStatus: Equatable {
    case ready
    /// Needs this many more stickers (single-kind pack).
    case short(Int)
    /// Mixed pack where both parts reach the minimum, so it exports as two packs.
    case exportsAsTwo
    /// Mixed pack where a part is still under the minimum.
    case mixedShort(Int)

    init(_ pack: StickerPack) {
        if pack.isMixed {
            let smaller = min(pack.staticStickers.count, pack.animatedStickers.count)
            self = smaller >= Limits.minStickers
                ? .exportsAsTwo
                : .mixedShort(Limits.minStickers - smaller)
        } else if pack.isReadyForWhatsApp {
            self = .ready
        } else {
            self = .short(max(1, Limits.minStickers - pack.stickers.count))
        }
    }

    /// True when at least one WhatsApp pack can be built from this pack.
    static func canAddToWhatsApp(_ pack: StickerPack) -> Bool {
        if pack.isMixed {
            return pack.staticStickers.count >= Limits.minStickers
                || pack.animatedStickers.count >= Limits.minStickers
        }
        return pack.isReadyForWhatsApp
    }

    var symbol: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .short, .mixedShort: "exclamationmark.circle"
        case .exportsAsTwo: "square.split.2x1"
        }
    }

    var text: String {
        switch self {
        case .ready:
            String(localized: "Ready for WhatsApp")
        case .short(let needed), .mixedShort(let needed):
            needed == 1
                ? String(localized: "Add 1 more to share")
                : String(localized: "Add \(needed) more to share")
        case .exportsAsTwo:
            String(localized: "Exports as 2 packs")
        }
    }

    var isReady: Bool {
        switch self {
        case .ready, .exportsAsTwo: true
        case .short, .mixedShort: false
        }
    }
}

/// Content-layer card for a sticker pack. Opaque on purpose: it sits inside the
/// grid and must not compete with the Liquid Glass navigation layer.
///
/// The card opens the pack (zoom source) and carries an always-visible
/// "Add to WhatsApp" button, so the main action never hides in a long-press.
struct PackCard: View {
    let pack: StickerPack
    let zoomNamespace: Namespace.ID
    var onAddToWhatsApp: (() -> Void)? = nil

    private var thumbnail: UIImage? {
        guard let data = pack.traySourcePreview else { return nil }
        return UIImage(data: data)
    }

    private var status: PackStatus { PackStatus(pack) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            NavigationLink(value: pack.id) {
                opener
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: pack.id, in: zoomNamespace)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
            .accessibilityHint("Opens the pack")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(AccessibilityID.Library.packCard(pack.id))

            footer
        }
        .padding(DS.Space.md)
        .background(
            DS.ColorRole.cardSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
    }

    // MARK: - Parts

    private var opener: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            preview

            Text(pack.name)
                .font(DS.TextRole.cardTitle)
                .lineLimit(1)
                .truncationMode(.tail)

            HStack(spacing: DS.Space.xs) {
                Label(kindText, systemImage: kindSymbol)
                    .labelStyle(.titleAndIcon)
                Text("·")
                    .accessibilityHidden(true)
                Text(countText)
                    .monospacedDigit()
            }
            .font(DS.TextRole.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)

            if let folder = pack.folder {
                Label(folder, systemImage: "folder")
                    .font(DS.TextRole.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var preview: some View {
        ZStack {
            CheckerboardView(cell: 8)

            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .padding(DS.Space.sm)
            } else {
                Image(systemName: "face.smiling")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: DS.Space.sm) {
            Label {
                Text(status.text)
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: status.symbol)
                    .foregroundStyle(status.isReady ? DS.ColorRole.accent : Color.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHidden(true)

            Spacer(minLength: 0)

            if let onAddToWhatsApp {
                Button(action: onAddToWhatsApp) {
                    Image(systemName: "plus.message")
                        .frame(width: DS.minTapTarget, height: DS.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(status.isReady ? DS.ColorRole.accent : Color.secondary)
                .accessibilityLabel("Add \(pack.name) to WhatsApp")
                .accessibilityHint(status.isReady ? "Opens the WhatsApp import" : status.text)
                .accessibilityIdentifier(AccessibilityID.Library.packAddToWhatsApp(pack.id))
            }
        }
        .frame(minHeight: DS.minTapTarget)
    }

    // MARK: - Text

    private var countText: String {
        let count = pack.stickers.count
        return count == 1 ? String(localized: "1 sticker") : String(localized: "\(count) stickers")
    }

    private var kindText: String {
        if pack.isMixed { return String(localized: "Mixed") }
        return pack.kind?.label ?? String(localized: "Empty")
    }

    private var kindSymbol: String {
        if pack.isMixed { return "square.on.square" }
        switch pack.kind {
        case .static: return "photo"
        case .animated: return "play.circle"
        case nil: return "tray"
        }
    }

    private var accessibilityDescription: String {
        let kind = pack.isMixed
            ? String(localized: "mixed")
            : (pack.kind?.label.lowercased() ?? String(localized: "empty"))
        return "\(pack.name), \(kind) pack, \(countText), \(status.text)"
    }
}

// MARK: - Previews

#Preview("Light") {
    @Previewable @Namespace var namespace
    NavigationStack {
        PackCard(pack: StickerPack(name: "Cats"), zoomNamespace: namespace, onAddToWhatsApp: {})
            .frame(width: 180)
            .padding()
    }
}

#Preview("Dark") {
    @Previewable @Namespace var namespace
    NavigationStack {
        PackCard(pack: StickerPack(name: "Cats"), zoomNamespace: namespace, onAddToWhatsApp: {})
            .frame(width: 180)
            .padding()
    }
    .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    @Previewable @Namespace var namespace
    NavigationStack {
        PackCard(pack: StickerPack(name: "Cats"), zoomNamespace: namespace, onAddToWhatsApp: {})
            .frame(width: 320)
            .padding()
    }
    .dynamicTypeSize(.accessibility5)
}
