import SwiftUI
import UIKit

// Shared pieces of the video and GIF editors: the step enum, the duration
// chip, the creation coordinator, and the background step with a real cut
// preview.

// MARK: - Steps

enum TrimStep: Int {
    case trim
    case crop
    case background

    static let count = 3

    var title: String {
        switch self {
        case .trim: "Trim"
        case .crop: "Crop"
        case .background: "Background"
        }
    }

    var subtitle: String {
        "Step \(rawValue + 1) of \(Self.count)"
    }
}

func trimSeconds(_ value: TimeInterval) -> String {
    String(format: "%.1f", value)
}

// MARK: - Duration chip row

/// "3.2 s of 10 s max", turning into a warning with a symbol at the limit,
/// plus an optional trailing control (the frame rate menu for video).
struct TrimInfoRow<Trailing: View>: View {
    let length: TimeInterval
    let limit: TimeInterval
    let atLimit: Bool
    let trailing: Trailing

    init(
        length: TimeInterval,
        limit: TimeInterval,
        atLimit: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.length = length
        self.limit = limit
        self.atLimit = atLimit
        self.trailing = trailing()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.md) {
                chip
                Spacer(minLength: DS.Space.sm)
                trailing
            }
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                chip
                trailing
            }
        }
    }

    private var chip: some View {
        Label {
            Text("\(trimSeconds(length)) s of \(trimSeconds(limit)) s max")
                .monospacedDigit()
        } icon: {
            Image(systemName: atLimit ? "exclamationmark.triangle.fill" : "clock")
        }
        .font(DS.TextRole.supporting.weight(.semibold))
        .foregroundStyle(atLimit ? Color.orange : Color.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("trim.duration")
        .accessibilityLabel("Selection length")
        .accessibilityValue(
            atLimit
                ? "\(trimSeconds(length)) seconds, the maximum"
                : "\(trimSeconds(length)) seconds of \(trimSeconds(limit)) maximum"
        )
    }
}

extension TrimInfoRow where Trailing == EmptyView {
    init(length: TimeInterval, limit: TimeInterval, atLimit: Bool) {
        self.init(length: length, limit: limit, atLimit: atLimit) { EmptyView() }
    }
}

// MARK: - Creation coordinator

typealias TrimStageSink = (StickerCreationStage) -> Void

/// Runs one sticker creation at a time. Stage updates come straight from the
/// service, which already coalesces them to about 12 per second on the main
/// thread, so there is no per-callback task here. Cancel works at once: the UI
/// returns immediately and a late result is dropped.
@MainActor
@Observable
final class TrimCreationModel {
    private(set) var isCreating = false
    private(set) var stage: StickerCreationStage?
    private(set) var successPulse = 0
    private(set) var errorPulse = 0
    var errorMessage: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = 0

    func start(
        work: @escaping (@escaping TrimStageSink) async throws -> StickerItem,
        onSuccess: @escaping (StickerItem) -> Void
    ) {
        guard !isCreating else { return }
        runID += 1
        let id = runID
        isCreating = true
        stage = .loading

        task = Task { [weak self] in
            do {
                let item = try await work { stage in
                    MainActor.assumeIsolated { self?.receive(stage, runID: id) }
                }
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.finish()
                self.successPulse += 1
                onSuccess(item)
            } catch {
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.finish()
                self.errorPulse += 1
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        guard isCreating else { return }
        runID += 1
        task?.cancel()
        task = nil
        finish()
    }

    private func receive(_ newStage: StickerCreationStage, runID id: Int) {
        guard isCreating, id == runID, stage != newStage else { return }
        stage = newStage
    }

    private func finish() {
        isCreating = false
        stage = nil
        task = nil
    }
}

// MARK: - Cut preview

enum TrimCutPreview {
    case idle
    case working
    case ready(UIImage)
    case noSubject
    case failed(String)
}

/// Runs Apple Vision on one frame so the Background step can show what
/// Intelligent Cut will do. Only runs when the user picks Intelligent Cut.
@MainActor
@Observable
final class TrimCutPreviewModel {
    private(set) var state: TrimCutPreview = .idle

    @ObservationIgnored private var task: Task<Void, Never>?

    func start(from image: UIImage) {
        task?.cancel()
        state = .working
        task = Task { [weak self] in
            do {
                let model = try await SubjectSegmenter.analyze(image, maxDimension: 512)
                if Task.isCancelled { return }
                if model.outcome == .noSubjects {
                    self?.state = .noSubject
                    return
                }
                guard let cutout = model.render(size: 384) else {
                    self?.state = .failed("Couldn't draw the preview.")
                    return
                }
                self?.state = .ready(UIImage(cgImage: cutout))
            } catch {
                if Task.isCancelled { return }
                self?.state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if case .working = state { state = .idle }
    }

    func reset() {
        task?.cancel()
        task = nil
        state = .idle
    }
}

// MARK: - Background step

/// Original or Intelligent Cut, with a real preview of the cut on the frame
/// the user was looking at. Cards are opaque content; nothing here is glass.
struct TrimBackgroundStep: View {
    let original: UIImage?
    let cut: TrimCutPreview
    @Binding var choice: StickerBackgroundChoice
    let footnote: String
    let onTryAgain: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var swatchHeight: CGFloat = 170

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.lg) {
                Text("Keep the whole frame or lift the subject. You choose.")
                    .font(DS.TextRole.supporting)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: DS.Space.md) {
                    originalCard
                    cutCard
                }
                .accessibilityElement(children: .contain)

                cutStatus

                Text(footnote)
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(DS.Space.lg)
        }
        .background(Color(uiColor: .systemBackground))
        .haptic(.selection, trigger: choice)
    }

    // MARK: Cards

    private var originalCard: some View {
        card(
            .original,
            title: "Original",
            subtitle: "Keeps the background",
            identifier: "background.originalCard"
        ) {
            ZStack {
                Color(uiColor: .tertiarySystemBackground)
                if let original {
                    Image(uiImage: original)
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

    private var cutCard: some View {
        card(
            .aiCut,
            title: "Intelligent Cut",
            subtitle: "Apple Vision, on this iPhone",
            identifier: "background.cutCard"
        ) {
            ZStack {
                TrimChecker()
                switch cut {
                case .idle:
                    Image(systemName: "person.crop.rectangle")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(DS.ColorRole.accent)
                        .accessibilityHidden(true)
                case .working:
                    ProgressView()
                        .controlSize(.large)
                case .ready(let image):
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                case .noSubject:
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
    }

    private func card<Swatch: View>(
        _ option: StickerBackgroundChoice,
        title: String,
        subtitle: String,
        identifier: String,
        @ViewBuilder swatch: () -> Swatch
    ) -> some View {
        let isSelected = choice == option
        let swatchView = swatch()

        return Button {
            withAnimation(reduceMotion ? nil : DS.Motion.quick) {
                choice = option
            }
        } label: {
            VStack(spacing: DS.Space.sm) {
                swatchView
                    .frame(maxWidth: .infinity)
                    .frame(height: swatchHeight)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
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
            }
            .padding(DS.Space.md)
            .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
            .background(
                DS.ColorRole.contentSurface,
                in: RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)
                    .strokeBorder(isSelected ? DS.ColorRole.accent : Color.clear, lineWidth: 3)
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(isSelected ? "\(title), selected" : title)
        .accessibilityValue(isSelected ? "selected" : "")
        .accessibilityHint(subtitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    // MARK: Status

    @ViewBuilder
    private var cutStatus: some View {
        switch cut {
        case .idle:
            EmptyView()
        case .working:
            statusLabel("Finding subjects…", symbol: "magnifyingglass")
        case .ready:
            statusLabel("Subject found. This is the cut for this frame.", symbol: "checkmark.circle")
        case .noSubject:
            statusLabel("No subject found in this frame.", symbol: "person.crop.circle.badge.questionmark")
        case .failed(let message):
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                statusLabel("Couldn't find a subject. \(message)", symbol: "exclamationmark.triangle")
                Button("Try Again", action: onTryAgain)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("background.cutRetry")
            }
        }
    }

    private func statusLabel(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(DS.TextRole.supporting)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("background.cutStatus")
    }
}

/// Transparency checkerboard behind a cut-out. Semantic colors, so it follows
/// light and dark. Content layer.
struct TrimChecker: View {
    private let cell: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            let light = Color(uiColor: .systemBackground)
            let dark = Color(uiColor: .systemGray5)
            let columns = max(1, Int(ceil(size.width / cell)))
            let rows = max(1, Int(ceil(size.height / cell)))

            for row in 0..<rows {
                for column in 0..<columns {
                    let rect = CGRect(
                        x: CGFloat(column) * cell,
                        y: CGFloat(row) * cell,
                        width: cell,
                        height: cell
                    )
                    let color = (row + column).isMultiple(of: 2) ? light : dark
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
