import SwiftUI
import UIKit

/// The two explicit background options for a photo, video or GIF.
enum StickerBackgroundChoice: Hashable {
    case original
    case aiCut
}

/// What the Intelligent Cut card shows. Photos fill it in from a real
/// analysis; video and GIF steps leave it at the default (`idle`), which shows
/// the plain placeholder.
struct BackgroundCutState: Equatable {
    enum Phase: Equatable {
        case idle
        case finding
        case found(count: Int)
        case none
        case failed
    }

    var phase: Phase = .idle
    /// The cut-out preview, shown on a checkerboard once found.
    var cutoutImage: UIImage?
}

/// Two selectable cards: keep the whole picture (default) or cut the subject
/// out with Apple Vision. Content layer: the cards are opaque, never glass.
/// The caller owns the Continue / Next button.
struct BackgroundChoiceView: View {
    let previewImage: UIImage?
    @Binding var choice: StickerBackgroundChoice
    var cut = BackgroundCutState()
    var onRetry: (() -> Void)? = nil
    /// Replaces the default footnote (the video step explains the per-frame cost).
    var footnote: String? = nil

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stacked: Bool {
        sizeClass == .compact || typeSize.isAccessibilitySize
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.lg) {
                Text("Keep the whole photo or cut the subject out. Nothing is removed unless you choose it.")
                    .font(DS.TextRole.supporting)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)

                let layout = stacked
                    ? AnyLayout(VStackLayout(alignment: .center, spacing: DS.Space.lg))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: DS.Space.lg))
                layout {
                    originalCard
                    cutColumn
                }

                Text(footnote ?? String(localized: "Intelligent Cut runs on this iPhone with Apple Vision. Your photo never leaves the device."))
                    .font(DS.TextRole.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.lg)
        }
        .animation(reduceMotion ? nil : DS.Motion.quick, value: choice)
        .haptic(.selection, trigger: choice)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Background"))
    }

    // MARK: - Cards

    private var originalCard: some View {
        card(
            option: .original,
            title: String(localized: "Original"),
            subtitle: String(localized: "Keep the Whole Photo"),
            hint: String(localized: "Keeps the photo background"),
            identifier: "background.originalCard"
        ) {
            ZStack {
                Color(uiColor: .tertiarySystemBackground)
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var cutColumn: some View {
        VStack(spacing: DS.Space.sm) {
            card(
                option: .aiCut,
                title: String(localized: "Intelligent Cut"),
                subtitle: String(localized: "Separates the subject from the background using Apple Vision, on this iPhone."),
                hint: String(localized: "Cuts out the subject"),
                identifier: "background.cutCard"
            ) {
                cutSwatch
            }

            if choice == .aiCut {
                cutStatus
            }
        }
    }

    @ViewBuilder
    private var cutSwatch: some View {
        ZStack {
            CheckerboardView()
            switch cut.phase {
            case .idle:
                Image(systemName: "person.crop.rectangle")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(DS.ColorRole.accent)
                    .accessibilityHidden(true)
            case .finding:
                ProgressView()
                    .controlSize(.large)
            case .found:
                if let image = cut.cutoutImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "person.crop.rectangle")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(DS.ColorRole.accent)
                        .accessibilityHidden(true)
                }
            case .none:
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var cutStatus: some View {
        switch cut.phase {
        case .idle:
            EmptyView()
        case .finding:
            statusRow(symbol: nil, text: String(localized: "Finding subjects…"))
        case .found(let count):
            statusRow(
                symbol: "checkmark.circle.fill",
                text: count == 1
                    ? String(localized: "1 subject found")
                    : String(localized: "\(count) subjects found")
            )
        case .none:
            statusRow(
                symbol: "person.crop.circle.badge.questionmark",
                text: String(localized: "No subject found. Try Adjust to mark one.")
            )
        case .failed:
            VStack(spacing: DS.Space.xs) {
                statusRow(
                    symbol: "exclamationmark.triangle",
                    text: String(localized: "Couldn't find a subject")
                )
                if let onRetry {
                    Button("Try Again", action: onRetry)
                        .frame(minHeight: DS.minTapTarget)
                        .accessibilityIdentifier("background.cutRetry")
                }
            }
        }
    }

    private func statusRow(symbol: String?, text: String) -> some View {
        HStack(spacing: DS.Space.sm) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(DS.ColorRole.accent)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(text)
                .font(DS.TextRole.supporting)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("background.cutStatus")
    }

    private func card<Swatch: View>(
        option: StickerBackgroundChoice,
        title: String,
        subtitle: String,
        hint: String,
        identifier: String,
        @ViewBuilder swatch: () -> Swatch
    ) -> some View {
        let isSelected = choice == option
        let shape = RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)

        return Button {
            choice = option
        } label: {
            VStack(spacing: DS.Space.sm) {
                swatch()
                    .frame(maxWidth: .infinity)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, DS.ColorRole.accent)
                                .padding(DS.Space.sm)
                                .accessibilityHidden(true)
                        }
                    }

                Text(title)
                    .font(DS.TextRole.cardTitle)
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(DS.TextRole.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Space.md)
            .frame(maxWidth: .infinity)
            .background(DS.ColorRole.contentSurface, in: shape)
            .overlay {
                shape.strokeBorder(
                    isSelected ? DS.ColorRole.accent : Color.clear,
                    lineWidth: contrast == .increased ? 3 : 2
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(isSelected ? String(localized: "Selected") : ""))
        .accessibilityHint(Text(hint))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Previews

#Preview("Light") {
    BackgroundChoiceView(previewImage: nil, choice: .constant(.original))
}

#Preview("Dark, cut selected") {
    BackgroundChoiceView(
        previewImage: nil,
        choice: .constant(.aiCut),
        cut: BackgroundCutState(phase: .found(count: 2))
    )
    .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    BackgroundChoiceView(previewImage: nil, choice: .constant(.original))
        .dynamicTypeSize(.accessibility5)
}
