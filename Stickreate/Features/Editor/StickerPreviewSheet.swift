import SwiftUI
import UIKit
import SDWebImage

/// Large preview of one sticker. Animated stickers loop, static stickers show
/// their still. Callers present it as a sheet; it asks for medium and large
/// detents with a grabber itself. The action callbacks are optional: pass none
/// for a read-only preview (the Create queue and the export sheet do).
struct StickerPreviewSheet: View {
    let item: StickerItem
    var isCover: Bool = false
    var canDuplicate: Bool = false
    var onEdit: (() -> Void)? = nil
    var onEmojis: (() -> Void)? = nil
    var onSetCover: (() -> Void)? = nil
    var onDuplicate: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var isPlaying = true
    @State private var image: UIImage?
    @State private var didLoad = false

    private var isAnimated: Bool { item.kind == .animated }

    private var hasActions: Bool {
        onEdit != nil || onEmojis != nil || onSetCover != nil
            || onDuplicate != nil || onDelete != nil
    }

    private var byteLimit: Int {
        isAnimated ? Limits.maxAnimatedBytes : Limits.maxStaticBytes
    }

    private var isOverLimit: Bool { item.stickerData.count > byteLimit }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Space.xl) {
                    preview
                    details
                }
                .padding(.horizontal, DS.Space.xl)
                .padding(.vertical, DS.Space.lg)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("preview.done")
                }
            }
            .safeAreaBar(edge: .bottom) {
                if hasActions {
                    actionRow
                        .padding(.horizontal, DS.Space.lg)
                        .padding(.vertical, DS.Space.sm)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: item.id) { await load() }
        .onAppear {
            if reduceMotion { isPlaying = false }
        }
    }

    // MARK: - Loading

    /// Animated stickers decode the WebP payload (frames kept), static ones the
    /// PNG preview. Both go through the cached off-main decoder.
    private func load() async {
        let data = isAnimated ? item.stickerData : item.previewData
        image = await StickerFactory.previewImage(from: data, maxPixelSize: 512)
        didLoad = true
    }

    // MARK: - Preview

    private var preview: some View {
        ZStack {
            CheckerboardView(cell: 12)

            if let image {
                if isAnimated {
                    AnimatedStickerView(image: image, isPlaying: $isPlaying)
                        .padding(DS.Space.md)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(DS.Space.md)
                }
            } else if didLoad {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 360)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if isAnimated, image != nil {
                playPauseButton
                    .padding(DS.Space.md)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isAnimated ? "Animated sticker preview" : "Sticker preview")
        .accessibilityIdentifier("preview.image")
    }

    /// Small corner transport. Control layer, so glass is correct here.
    private var playPauseButton: some View {
        Button {
            isPlaying.toggle()
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.body.weight(.bold))
                .frame(width: DS.minTapTarget, height: DS.minTapTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
        .accessibilityHint("Stops or restarts the animation")
        .accessibilityIdentifier("preview.playPause")
    }

    // MARK: - Details

    private var details: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            detailRow(
                isAnimated ? "Animated sticker" : "Static sticker",
                symbol: isAnimated ? "play.rectangle" : "photo"
            )

            detailRow(sizeText, symbol: "internaldrive", monospaced: true)

            if isOverLimit {
                Label(
                    "Over the size limit. Re-edit to shrink it.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(DS.TextRole.supporting)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("preview.overLimit")
            }

            if isCover {
                detailRow("This is the pack icon", symbol: "star.fill")
            }

            if !item.emojis.isEmpty {
                detailRow(item.emojis.joined(separator: " "), symbol: "face.smiling")
                    .accessibilityLabel("Emojis \(item.emojis.joined(separator: " "))")
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    private var sizeText: String {
        let kilobytes = max(1, Int((Double(item.stickerData.count) / 1024).rounded()))
        return "\(kilobytes) KB of \(byteLimit / 1024) KB"
    }

    private func detailRow(_ text: String, symbol: String, monospaced: Bool = false) -> some View {
        Label {
            if monospaced {
                Text(text).monospacedDigit()
            } else {
                Text(text)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
        }
        .font(DS.TextRole.supporting)
    }

    // MARK: - Actions

    /// One row of labelled actions. At accessibility sizes the row would clip,
    /// so it collapses into a single "Actions" menu.
    @ViewBuilder
    private var actionRow: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                actionItems
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
                    .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .accessibilityIdentifier("preview.actions")
        } else {
            HStack(spacing: DS.Space.sm) {
                if let onEdit {
                    actionButton("Edit", symbol: "pencil", id: "edit", enabled: item.source != nil, action: onEdit)
                }
                if let onEmojis {
                    actionButton("Emojis", symbol: "face.smiling", id: "emojis", action: onEmojis)
                }
                if let onSetCover {
                    actionButton("Cover", symbol: "star", id: "cover", enabled: !isCover, action: onSetCover)
                }
                if let onDuplicate {
                    actionButton("Duplicate", symbol: "plus.square.on.square", id: "duplicate", enabled: canDuplicate, action: onDuplicate)
                }
                if let onDelete {
                    actionButton("Delete", symbol: "trash", id: "delete", destructive: true, action: onDelete)
                }
            }
        }
    }

    @ViewBuilder
    private var actionItems: some View {
        if let onEdit {
            Button("Edit", systemImage: "pencil") { run(onEdit) }
                .disabled(item.source == nil)
        }
        if let onEmojis {
            Button("Emojis", systemImage: "face.smiling") { run(onEmojis) }
        }
        if let onSetCover {
            Button("Set Cover", systemImage: "star") { run(onSetCover) }
                .disabled(isCover)
        }
        if let onDuplicate {
            Button("Duplicate", systemImage: "plus.square.on.square") { run(onDuplicate) }
                .disabled(!canDuplicate)
        }
        if let onDelete {
            Button("Delete", systemImage: "trash", role: .destructive) { run(onDelete) }
        }
    }

    private func actionButton(
        _ title: String,
        symbol: String,
        id: String,
        enabled: Bool = true,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: destructive ? .destructive : nil) {
            run(action)
        } label: {
            VStack(spacing: DS.Space.xs) {
                Image(systemName: symbol)
                    .font(.title3)
                Text(title)
                    .font(DS.TextRole.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glass)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier("preview.action.\(id)")
    }

    private func run(_ action: () -> Void) {
        action()
        dismiss()
    }
}

/// Plays a decoded animated image with SDWebImage's animated image view. The
/// image comes from `StickerFactory.previewImage`, so no decoding happens here.
private struct AnimatedStickerView: UIViewRepresentable {
    let image: UIImage
    @Binding var isPlaying: Bool

    func makeUIView(context: Context) -> SDAnimatedImageView {
        let view = PlaybackAnimatedImageView(frame: .zero)
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.autoPlayAnimatedImage = false   // playback is driven by `isPlaying`
        view.resetFrameIndexWhenStopped = true
        view.image = image
        context.coordinator.image = image
        context.coordinator.apply(isPlaying: isPlaying, to: view)
        return view
    }

    func updateUIView(_ uiView: SDAnimatedImageView, context: Context) {
        if context.coordinator.image !== image {
            context.coordinator.image = image
            uiView.image = image
        }
        context.coordinator.apply(isPlaying: isPlaying, to: uiView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var image: UIImage?

        /// One place that maps the SwiftUI toggle onto the animated view, so
        /// `makeUIView` and `updateUIView` can't disagree.
        func apply(isPlaying: Bool, to view: SDAnimatedImageView) {
            (view as? PlaybackAnimatedImageView)?.wantsPlayback = isPlaying
            view.playbackRate = isPlaying ? 1 : 0
            if isPlaying {
                view.startAnimating()
            } else {
                view.stopAnimating()
            }
        }
    }
}

/// Starts or stops its display link with the desired playback state, so the
/// animation reliably begins on screen and honors pause.
private final class PlaybackAnimatedImageView: SDAnimatedImageView {
    var wantsPlayback = true

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if wantsPlayback {
            startAnimating()
        } else {
            stopAnimating()
        }
    }
}

// MARK: - Previews

private func previewStickerItem() -> StickerItem {
    StickerItem(kind: .static, emojis: ["😺"], stickerData: Data(), previewData: Data())
}

private func previewAnimatedStickerItem() -> StickerItem {
    StickerItem(kind: .animated, emojis: ["😺"], stickerData: Data(), previewData: Data())
}

#Preview("Read only") {
    StickerPreviewSheet(item: previewStickerItem())
}

#Preview("Animated with actions") {
    StickerPreviewSheet(
        item: previewAnimatedStickerItem(),
        isCover: true,
        canDuplicate: true,
        onEdit: {},
        onEmojis: {},
        onSetCover: {},
        onDuplicate: {},
        onDelete: {}
    )
}

#Preview("Dark") {
    StickerPreviewSheet(item: previewStickerItem(), onEmojis: {}, onDelete: {})
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    StickerPreviewSheet(item: previewStickerItem(), onEmojis: {}, onDelete: {})
        .dynamicTypeSize(.accessibility5)
}
