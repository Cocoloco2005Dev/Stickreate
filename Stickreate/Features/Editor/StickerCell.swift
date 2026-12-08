import SwiftUI
import UIKit

/// Decodes a sticker payload off the main actor through the cached
/// `StickerFactory.previewImage(from:)` and shows it fitted. Shows a neutral
/// symbol until the image is ready (or when the data can't be decoded).
struct StickerThumbnail: View {
    let id: UUID
    let data: Data
    var maxPixelSize: CGFloat = 256

    @State private var image: UIImage?

    private struct Key: Hashable {
        let id: UUID
        let size: Int
        let pixels: Int
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .task(id: Key(id: id, size: data.count, pixels: Int(maxPixelSize))) {
            let decoded = await StickerFactory.previewImage(from: data, maxPixelSize: maxPixelSize)
            image = decoded
        }
    }
}

/// The actions one sticker tile offers. Shared by the context menu and the
/// VoiceOver actions so both always list the same things.
struct StickerCellActions {
    var open: () -> Void
    var edit: (() -> Void)?
    var emojis: () -> Void
    var addSound: (() -> Void)?
    /// Only offered when the sticker already carries a clip.
    var removeSound: (() -> Void)?
    var moveEarlier: (() -> Void)?
    var moveLater: (() -> Void)?
    var setCover: (() -> Void)?
    var duplicate: (() -> Void)?
    var delete: () -> Void
    var soundTitle: String = "Add Sound"
}

/// A numbered tile in the pack grid. Content layer: opaque, never glass. The
/// whole tile is one real `Button` (opens the preview); long-press shows the
/// context menu and VoiceOver gets the same actions by name.
struct StickerCell: View {
    let item: StickerItem
    let index: Int
    let total: Int
    let isCover: Bool
    let actions: StickerCellActions

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
    }

    var body: some View {
        Button(action: actions.open) {
            shape
                .fill(DS.ColorRole.contentSurface)
                .aspectRatio(1, contentMode: .fit)
                .overlay { CheckerboardView(cell: 8) }
                .overlay {
                    StickerThumbnail(id: item.id, data: item.previewData)
                        .padding(DS.Space.sm)
                }
                .overlay(alignment: .topLeading) { numberBadge }
                .overlay(alignment: .topTrailing) { trailingBadges }
                .overlay(alignment: .bottomLeading) { emojiBadge }
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contextMenu { menuItems }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens a large preview")
        .accessibilityAddTraits(.isButton)
        .accessibilityActions { actionButtons(includeMoves: true) }
        .accessibilityIdentifier("pack.tile.\(index)")
    }

    // MARK: - Badges

    private var numberBadge: some View {
        Text("\(index + 1)")
            .font(DS.TextRole.caption.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(DS.ColorRole.mediaScrim, in: Capsule())
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(DS.Space.sm)
            .accessibilityHidden(true)
    }

    private var trailingBadges: some View {
        VStack(alignment: .trailing, spacing: DS.Space.xs) {
            if isCover {
                Text("Cover")
                    .font(DS.TextRole.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(DS.ColorRole.accent, in: Capsule())
                    .accessibilityIdentifier("pack.coverBadge")
            }

            if item.kind == .animated {
                Image(systemName: "play.fill")
                    .font(DS.TextRole.badge)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(DS.ColorRole.mediaScrim, in: Circle())
            }

            if item.sound != nil {
                Image(systemName: "speaker.wave.2.fill")
                    .font(DS.TextRole.badge)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(DS.ColorRole.mediaScrim, in: Circle())
                    .accessibilityIdentifier("pack.soundBadge")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(DS.Space.sm)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emojiBadge: some View {
        if !item.emojis.isEmpty {
            Text(item.emojis.prefix(Limits.maxEmojisPerSticker).joined())
                .font(DS.TextRole.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(DS.ColorRole.contentSurfaceRaised.opacity(0.9), in: Capsule())
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(DS.Space.sm)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private var menuItems: some View {
        actionButtons(includeMoves: false)
    }

    @ViewBuilder
    private func actionButtons(includeMoves: Bool) -> some View {
        if let edit = actions.edit {
            Button("Edit", systemImage: "pencil", action: edit)
        }

        Button("Emojis", systemImage: "face.smiling", action: actions.emojis)

        if let addSound = actions.addSound {
            Button(actions.soundTitle, systemImage: "speaker.wave.2", action: addSound)
        }

        if let removeSound = actions.removeSound {
            Button("Remove Sound", systemImage: "speaker.slash", role: .destructive, action: removeSound)
        }

        if includeMoves {
            if let moveEarlier = actions.moveEarlier {
                Button("Move Earlier", systemImage: "arrow.left", action: moveEarlier)
            }
            if let moveLater = actions.moveLater {
                Button("Move Later", systemImage: "arrow.right", action: moveLater)
            }
        }

        if let setCover = actions.setCover {
            Button("Set Cover", systemImage: "star", action: setCover)
        }

        if let duplicate = actions.duplicate {
            Button("Duplicate", systemImage: "plus.square.on.square", action: duplicate)
        }

        Button("Delete", systemImage: "trash", role: .destructive, action: actions.delete)
    }

    private var accessibilityLabel: String {
        var parts = [
            "Sticker \(index + 1) of \(total)",
            item.kind == .animated ? "animated" : "static"
        ]
        if isCover { parts.append("pack icon") }
        if !item.emojis.isEmpty {
            parts.append("emojis \(item.emojis.joined(separator: " "))")
        }
        if item.sound != nil { parts.append("with sound") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Previews

private func previewAnimatedItem() -> StickerItem {
    StickerItem(kind: .animated, emojis: ["😺"], stickerData: Data(), previewData: Data())
}

private func previewActions() -> StickerCellActions {
    StickerCellActions(
        open: {},
        edit: {},
        emojis: {},
        addSound: {},
        moveEarlier: nil,
        moveLater: {},
        setCover: nil,
        duplicate: {},
        delete: {}
    )
}

#Preview("Light") {
    StickerCell(item: previewAnimatedItem(), index: 0, total: 3, isCover: true, actions: previewActions())
        .frame(width: 140)
        .padding()
}

#Preview("Dark") {
    StickerCell(item: previewAnimatedItem(), index: 0, total: 3, isCover: true, actions: previewActions())
        .frame(width: 140)
        .padding()
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    StickerCell(item: previewAnimatedItem(), index: 1, total: 3, isCover: false, actions: previewActions())
        .frame(width: 140)
        .padding()
        .dynamicTypeSize(.accessibility5)
}
