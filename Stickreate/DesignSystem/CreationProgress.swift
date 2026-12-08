import SwiftUI

/// Non-blocking creation progress shared by every screen that encodes a sticker.
///
/// It is a compact, opaque content-layer card pinned above the bottom edge. It
/// never dims or covers the screen, so the user can keep reading or leave. The
/// bar is **real**: it follows `StickerCreationStage.fraction` (never a computed
/// percentage). When the stage has no fraction the bar is indeterminate and the
/// stage name carries the meaning. Cancel is a plain bordered button, so there is
/// no glass on top of glass.
struct CreationProgressCard: View {
    let stage: StickerCreationStage?
    let onCancel: () -> Void
    var title: String = "Creating sticker"
    var detail: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stageLabel: String {
        guard let stage else { return "Preparing…" }
        if case .loading = stage { return "Preparing…" }
        return stage.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.md) {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(title)
                        .font(DS.TextRole.cardTitle)

                    Text(stageLabel)
                        .font(DS.TextRole.supporting.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : DS.Motion.quick, value: stageLabel)

                    if let detail {
                        Text(detail)
                            .font(DS.TextRole.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: DS.Space.sm)

                Button("Cancel", role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                    .frame(minHeight: DS.minTapTarget)
                    .accessibilityHint("Stops creating this sticker")
                    .accessibilityIdentifier("creation.cancel")
            }

            progressBar
        }
        .padding(DS.Space.lg)
        .background(
            DS.ColorRole.cardSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("creation.progress")
    }

    @ViewBuilder
    private var progressBar: some View {
        if let fraction = stage?.fraction {
            ProgressView(value: min(max(fraction, 0), 1))
                .progressViewStyle(.linear)
                .animation(reduceMotion ? nil : .linear(duration: 0.2), value: fraction)
        } else {
            ProgressView()
                .progressViewStyle(.linear)
        }
    }
}

private struct CreationProgressOverlayModifier: ViewModifier {
    let isPresented: Bool
    let stage: StickerCreationStage?
    let title: String
    let detail: String?
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isPresented {
                    CreationProgressCard(
                        stage: stage,
                        onCancel: onCancel,
                        title: title,
                        detail: detail
                    )
                    .padding(.horizontal, DS.Space.lg)
                    .padding(.bottom, DS.Space.sm)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : DS.Motion.standard, value: isPresented)
    }
}

extension View {
    /// Shows the shared creation-progress card (with Cancel) pinned to the
    /// bottom edge. The rest of the screen stays visible and usable.
    func creationProgressOverlay(
        _ isPresented: Bool,
        stage: StickerCreationStage?,
        title: String = "Creating sticker",
        detail: String? = nil,
        onCancel: @escaping () -> Void
    ) -> some View {
        modifier(
            CreationProgressOverlayModifier(
                isPresented: isPresented,
                stage: stage,
                title: title,
                detail: detail,
                onCancel: onCancel
            )
        )
    }
}

#Preview("Creation progress") {
    CreationProgressCard(stage: .compressing(0.42), onCancel: {}, detail: "Item 2 of 5")
        .padding()
}
