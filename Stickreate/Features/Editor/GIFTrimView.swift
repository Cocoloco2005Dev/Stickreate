import SwiftUI
import UIKit

/// Edits a stored GIF in three steps: Trim, Crop, and an explicit Original /
/// Intelligent Cut choice. The GIF counterpart of `VideoTrimView`, built on the
/// same `Features/Trim` components.
///
/// AVFoundation can't play a GIF, so the preview cycles frames decoded once by
/// `FrameExtractor.framesAsync(fromGIF:)`. Those same frames go to the sticker
/// factory, so the GIF is never decoded twice. The playback task only exists
/// while playing, and Reduce Motion starts paused.
@MainActor
struct GIFTrimView: View {
    let source: StickerSource
    let onDone: (StickerItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum LoadState: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @State private var step: TrimStep = .trim
    @State private var loadState: LoadState = .loading
    @State private var hasStartedLoading = false

    @State private var lower: TimeInterval = 0
    @State private var upper: TimeInterval = 0

    @State private var cropRect = CropGeometry.fullRect
    @State private var cropRatio: CropRatio = .free
    @State private var mediaAspect: CGFloat = 1
    @State private var thumbnails: [UIImage?] = []

    @State private var choice: StickerBackgroundChoice = .original
    @State private var backgroundFrame: UIImage?
    @State private var limitTick = 0

    @State private var playback = GIFPlayback()
    @State private var creation = TrimCreationModel()
    @State private var cutPreview = TrimCutPreviewModel()

    private var duration: TimeInterval { playback.duration }
    private var clipLength: TimeInterval { max(0, upper - lower) }
    private var maxSpan: TimeInterval { min(Limits.maxAnimationDuration, duration) }
    private var hasCrop: Bool { !CropGeometry.isFull(cropRect) }

    private var atLimit: Bool {
        duration > Limits.maxAnimationDuration && clipLength >= Limits.maxAnimationDuration - 0.05
    }

    private var primaryTitle: String {
        step == .background ? "Create" : "Next"
    }

    private var primaryIdentifier: String {
        switch step {
        case .trim: "trim.next"
        case .crop: "crop.next"
        case .background: "background.continue"
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(step.title)
                .navigationBarTitleDisplayMode(.inline)
                .navigationSubtitle(step.subtitle)
                .toolbar { toolbarContent }
        }
        .task { await load() }
        .onDisappear { teardown() }
        .onChange(of: choice) { _, newValue in choiceChanged(newValue) }
        .onChange(of: cropRatio) { _, newValue in ratioChanged(newValue) }
        .interactiveDismissDisabled(creation.isCreating)
        .creationProgressOverlay(creation.isCreating, stage: creation.stage, onCancel: cancelCreation)
        .haptic(.success, trigger: creation.successPulse)
        .haptic(.error, trigger: creation.errorPulse)
        .haptic(.warning, trigger: limitTick)
        .announceOnChange(of: creation.stage.announcementPhase) { $0 }
        .alert(
            "Couldn't Create Sticker",
            isPresented: Binding(
                get: { creation.errorMessage != nil },
                set: { if !$0 { creation.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { creation.errorMessage = nil }
        } message: {
            Text(creation.errorMessage ?? "")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if step == .trim {
                Button("Cancel") { dismiss() }
                    .disabled(creation.isCreating)
                    .accessibilityIdentifier("trim.cancel")
            } else {
                Button {
                    goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .fontWeight(.semibold)
                }
                .disabled(creation.isCreating)
                .accessibilityLabel(step == .crop ? "Back to Trim" : "Back to Crop")
                .accessibilityIdentifier("trim.back")
            }
        }

        ToolbarItem(placement: .confirmationAction) {
            Button(primaryTitle) { advance() }
                .buttonStyle(.glassProminent)
                .disabled(loadState != .ready || creation.isCreating || (step == .trim && clipLength <= 0.01))
                .accessibilityIdentifier(primaryIdentifier)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch loadState {
        case .loading:
            LoadingState(title: "Loading GIF…")

        case .failed(let message):
            EmptyState(
                symbol: "exclamationmark.triangle",
                title: "Can't Open This GIF",
                message: message
            ) {
                Button("Try Again") { retry() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("gif.retry")
                Button("Choose Another") { dismiss() }
                    .accessibilityIdentifier("gif.chooseAnother")
            }

        case .ready:
            Group {
                switch step {
                case .trim: trimStep
                case .crop: cropStep
                case .background: backgroundStep
                }
            }
            .accessibilityIdentifier("gif.step")
        }
    }

    // MARK: Trim

    private var trimStep: some View {
        VStack(spacing: 0) {
            GIFStage(playback: playback)
                .trimPlayToggle(isPlaying: playback.isPlaying) { playback.toggle() }
                .accessibilityIdentifier("trim.stage")

            VStack(spacing: DS.Space.md) {
                TrimInfoRow(length: clipLength, limit: maxSpan, atLimit: atLimit)

                TrimTimeline(
                    thumbnails: thumbnails,
                    duration: duration,
                    clock: playback.clock,
                    minSpan: min(0.5, duration),
                    maxSpan: maxSpan,
                    lower: $lower,
                    upper: $upper,
                    onBegin: { playback.beginScrub() },
                    onScrub: { playback.scrub(to: $0) },
                    onEnd: { playback.commitSelection(lower: lower, upper: upper) },
                    onLimit: { limitTick += 1 }
                )

                Text("Drag the white handles to choose up to \(Int(Limits.maxAnimationDuration)) seconds.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.top, DS.Space.md)
            .padding(.bottom, DS.Space.sm)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: .bottom))
        }
    }

    // MARK: Crop

    private var cropStep: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let frame = CropGeometry.mediaFrame(in: proxy.size, aspect: mediaAspect)
                ZStack {
                    GIFStage(playback: playback)
                    if frame.width > 0 {
                        CropOverlay(
                            cropRect: $cropRect,
                            frameRect: frame,
                            lockedRatio: cropRatio.ratio,
                            mediaAspect: mediaAspect
                        )
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .clipped()

            VStack(spacing: DS.Space.md) {
                Picker("Aspect ratio", selection: $cropRatio) {
                    ForEach(CropRatio.allCases) { ratio in
                        Text(ratio.title).tag(ratio)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("crop.ratio")

                HStack(spacing: DS.Space.md) {
                    Text("Drag to frame the crop. It applies to every frame.")
                        .font(DS.TextRole.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Reset") { resetCrop() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .frame(minHeight: DS.minTapTarget)
                        .disabled(!hasCrop && cropRatio == .free)
                        .accessibilityLabel("Reset crop")
                        .accessibilityIdentifier("crop.reset")
                }
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.top, DS.Space.md)
            .padding(.bottom, DS.Space.sm)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: .bottom))
        }
    }

    private func resetCrop() {
        cropRatio = .free
        cropRect = CropGeometry.fullRect
    }

    private func ratioChanged(_ newValue: CropRatio) {
        guard let ratio = newValue.ratio else { return }
        cropRect = CropGeometry.fittedRect(ratio: ratio, mediaAspect: mediaAspect)
    }

    // MARK: Background

    private var backgroundStep: some View {
        TrimBackgroundStep(
            original: backgroundFrame,
            cut: cutPreview.state,
            choice: $choice,
            footnote: "Applies one mask to every frame. Slower for longer clips.",
            onTryAgain: { startCutPreview() }
        )
    }

    private func choiceChanged(_ newValue: StickerBackgroundChoice) {
        guard step == .background else { return }
        if newValue == .aiCut {
            startCutPreview()
        } else {
            cutPreview.cancel()
        }
    }

    private func startCutPreview() {
        guard let backgroundFrame else { return }
        cutPreview.start(from: backgroundFrame)
    }

    /// The frame the user was looking at, with the crop applied.
    private func prepareBackground() {
        cutPreview.reset()
        guard let image = playback.currentImage else {
            backgroundFrame = nil
            return
        }
        let framed = hasCrop ? StickerFactory.crop(image, to: cropRect) : image
        backgroundFrame = framed
        if choice == .aiCut { cutPreview.start(from: framed) }
    }

    // MARK: - Loading

    private func load() async {
        guard !hasStartedLoading else { return }
        hasStartedLoading = true
        loadState = .loading

        do {
            guard case .gif = source else { throw StickerFactory.Failure.unsupported }
            let url = StickerSourceStore.url(for: source)
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url)
            }.value
            let decoded = try await FrameExtractor.framesAsync(fromGIF: data, maxFrames: 80)
            guard let first = decoded.first else { throw FrameExtractor.Failure.empty }

            let total = decoded.reduce(0) { $0 + max($1.duration, 0) }
            lower = 0
            upper = min(total, Limits.maxAnimationDuration)
            mediaAspect = first.image.size.width / max(first.image.size.height, 1)
            thumbnails = Self.sampleThumbnails(from: decoded, count: 12)
            playback.load(decoded, lower: lower, upper: upper)
            loadState = .ready
            if !reduceMotion { playback.play() }
        } catch {
            if Task.isCancelled { return }
            loadState = .failed(error.localizedDescription)
        }
    }

    private static func sampleThumbnails(from frames: [Frame], count: Int) -> [UIImage?] {
        guard !frames.isEmpty else { return [] }
        return (0..<count).map { index in
            let sample = Int(Double(index) * Double(frames.count) / Double(count))
            return frames[min(sample, frames.count - 1)].image
        }
    }

    private func retry() {
        hasStartedLoading = false
        loadState = .loading
        Task { await load() }
    }

    private func teardown() {
        playback.pause()
        cutPreview.reset()
        creation.cancel()
    }

    // MARK: - Actions

    private func goBack() {
        switch step {
        case .trim:
            dismiss()
        case .crop:
            step = .trim
        case .background:
            cutPreview.reset()
            step = .crop
            if !reduceMotion { playback.play() }
        }
    }

    private func advance() {
        switch step {
        case .trim:
            step = .crop
            if !reduceMotion { playback.play() }
        case .crop:
            playback.pause()
            prepareBackground()
            step = .background
        case .background:
            create()
        }
    }

    private func create() {
        guard clipLength > 0 else { return }
        playback.pause()

        let range = lower...upper
        let removeBackground = choice == .aiCut
        let crop = hasCrop ? cropRect : nil
        let frames = playback.frames
        let source = source

        creation.start(
            work: { onStage in
                try await StickerFactory.makeAnimatedSticker(
                    fromGIF: source,
                    frames: frames,
                    range: range,
                    cropRect: crop,
                    removeBackground: removeBackground,
                    onStage: onStage
                )
            },
            onSuccess: { sticker in
                onDone(sticker)
                dismiss()
            }
        )
    }

    private func cancelCreation() {
        creation.cancel()
        if step != .background, !reduceMotion { playback.play() }
    }
}

/// The GIF preview: the current frame, aspect-fit on the black stage. Reads
/// the playback model itself so only this view redraws on each frame.
private struct GIFStage: View {
    let playback: GIFPlayback

    var body: some View {
        ZStack {
            Color.black
            if let image = playback.currentImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - Previews

private func previewGIFSource() -> StickerSource {
    .gif(fileName: "preview.gif")
}

#Preview("Light") {
    GIFTrimView(source: previewGIFSource()) { _ in }
}

#Preview("Dark") {
    GIFTrimView(source: previewGIFSource()) { _ in }
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    GIFTrimView(source: previewGIFSource()) { _ in }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Small iPhone (SE)") {
    GIFTrimView(source: previewGIFSource()) { _ in }
        .frame(width: 375, height: 667)
}

#Preview("Large iPhone (Pro Max)") {
    GIFTrimView(source: previewGIFSource()) { _ in }
        .frame(width: 430, height: 932)
}
