import SwiftUI
import UIKit
import AVFoundation

/// Edits a video source in three steps: Trim (with a real-thumbnail
/// filmstrip), Crop, and an explicit Original / Intelligent Cut choice.
///
/// One custom transport drives the preview: no native player controls, a tap
/// on the stage toggles play. The chrome follows the system appearance; only
/// the stage is black. The shared parts live in `Features/Trim`.
@MainActor
struct VideoTrimView: View {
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
    @State private var draft: VideoDraft?

    @State private var lower: TimeInterval = 0
    @State private var upper: TimeInterval = 0
    /// Starts on the default from Settings; Auto (0) is still one tap away.
    @State private var fps: Double = Double(SettingsDefaults.defaultFPS)

    @State private var cropRect = CropGeometry.fullRect
    @State private var cropRatio: CropRatio = .free
    @State private var mediaAspect: CGFloat = 16.0 / 9.0

    @State private var choice: StickerBackgroundChoice = .original
    @State private var backgroundFrame: UIImage?
    @State private var limitTick = 0

    @State private var player = TrimPlayer()
    @State private var filmstrip = FilmstripLoader()
    @State private var creation = TrimCreationModel()
    @State private var cutPreview = TrimCutPreviewModel()

    private var duration: TimeInterval { draft?.duration ?? 0 }
    private var clipLength: TimeInterval { max(0, upper - lower) }
    private var maxSpan: TimeInterval { min(Limits.maxAnimationDuration, duration) }
    private var hasCrop: Bool { !CropGeometry.isFull(cropRect) }

    /// At the limit only when the clip is longer than the limit allows.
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
            LoadingState(title: "Loading video…")

        case .failed(let message):
            EmptyState(
                symbol: "exclamationmark.triangle",
                title: "Can't Open This Video",
                message: message
            ) {
                Button("Try Again") { retry() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("video.retry")
                Button("Choose Another") { dismiss() }
                    .accessibilityIdentifier("video.chooseAnother")
            }

        case .ready:
            Group {
                switch step {
                case .trim: trimStep
                case .crop: cropStep
                case .background: backgroundStep
                }
            }
            .accessibilityIdentifier("video.step")
        }
    }

    private var stage: some View {
        ZStack {
            Color.black
            PlayerLayerView(player: player.player)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    // MARK: Trim

    private var trimStep: some View {
        VStack(spacing: 0) {
            stage
                .trimPlayToggle(isPlaying: player.isPlaying) { player.toggle() }
                .accessibilityIdentifier("trim.stage")

            VStack(spacing: DS.Space.md) {
                TrimInfoRow(length: clipLength, limit: maxSpan, atLimit: atLimit) {
                    fpsPicker
                }

                TrimTimeline(
                    thumbnails: filmstrip.thumbnails,
                    duration: duration,
                    clock: player.clock,
                    minSpan: min(0.5, duration),
                    maxSpan: maxSpan,
                    lower: $lower,
                    upper: $upper,
                    onBegin: { player.beginScrub() },
                    onScrub: { player.scrub(to: $0) },
                    onEnd: { player.commitSelection(lower: lower, upper: upper) },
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

    private var fpsPicker: some View {
        Picker("Frame rate", selection: $fps) {
            Text("Auto").tag(0.0)
            ForEach(SettingsStore.frameRateChoices, id: \.self) { rate in
                Text("\(rate) fps").tag(Double(rate))
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: DS.minTapTarget)
        .accessibilityIdentifier("trim.fps")
    }

    // MARK: Crop

    private var cropStep: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let frame = CropGeometry.mediaFrame(in: proxy.size, aspect: mediaAspect)
                ZStack {
                    Color.black
                    PlayerLayerView(player: player.player)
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

    /// Grabs the frame the user was looking at, with the crop applied, for the
    /// two background cards.
    private func prepareBackground() {
        guard let draft else { return }
        let time = min(max(player.clock.playhead, lower), upper)
        let crop = hasCrop ? cropRect : nil
        backgroundFrame = nil
        cutPreview.reset()

        Task {
            guard let image = try? await FrameExtractor.thumbnail(from: draft, at: time) else { return }
            let framed = crop.map { StickerFactory.crop(image, to: $0) } ?? image
            backgroundFrame = framed
            if choice == .aiCut { cutPreview.start(from: framed) }
        }
    }

    // MARK: - Loading

    private func load() async {
        guard !hasStartedLoading else { return }
        hasStartedLoading = true
        loadState = .loading

        do {
            let loaded = try await StickerFactory.loadVideoDraft(from: source)
            guard loaded.duration > 0 else {
                loadState = .failed("This video has no length. Choose a different one.")
                return
            }
            draft = loaded
            lower = 0
            upper = min(loaded.duration, Limits.maxAnimationDuration)

            if let first = try? await FrameExtractor.thumbnail(from: loaded, at: 0) {
                mediaAspect = first.size.width / max(first.size.height, 1)
            }

            try await player.load(
                asset: loaded.asset,
                lower: lower,
                upper: upper,
                autoplay: !reduceMotion
            )
            filmstrip.load(draft: loaded)
            loadState = .ready
        } catch {
            if Task.isCancelled { return }
            loadState = .failed(error.localizedDescription)
        }
    }

    private func retry() {
        hasStartedLoading = false
        loadState = .loading
        Task { await load() }
    }

    private func teardown() {
        player.teardown()
        filmstrip.cancel()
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
            if !reduceMotion { player.play() }
        }
    }

    private func advance() {
        switch step {
        case .trim:
            step = .crop
            if !reduceMotion { player.play() }
        case .crop:
            player.pause()
            prepareBackground()
            step = .background
        case .background:
            create()
        }
    }

    private func create() {
        guard let draft, clipLength > 0 else { return }
        player.pause()

        let range = lower...upper
        let removeBackground = choice == .aiCut
        let crop = hasCrop ? cropRect : nil
        let frameRate = fps
        let source = source

        creation.start(
            work: { onStage in
                try await StickerFactory.makeAnimatedSticker(
                    from: draft,
                    range: range,
                    fps: frameRate,
                    removeBackground: removeBackground,
                    cropRect: crop,
                    source: source,
                    onStage: onStage
                )
            },
            onSuccess: { sticker in
                onDone(sticker)
                dismiss()
            }
        )
    }

    /// Stops the encode right away and returns to the editor. Frame extraction
    /// and the Vision cut observe cancellation in the services; a WebP encode
    /// already in flight finishes in the background and its result is dropped.
    private func cancelCreation() {
        creation.cancel()
        if step != .background, !reduceMotion { player.play() }
    }
}

// MARK: - Previews

private func previewVideoSource() -> StickerSource {
    .video(fileName: "preview.mov")
}

#Preview("Light") {
    VideoTrimView(source: previewVideoSource()) { _ in }
}

#Preview("Dark") {
    VideoTrimView(source: previewVideoSource()) { _ in }
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    VideoTrimView(source: previewVideoSource()) { _ in }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Small iPhone (SE)") {
    VideoTrimView(source: previewVideoSource()) { _ in }
        .frame(width: 375, height: 667)
}

#Preview("Large iPhone (Pro Max)") {
    VideoTrimView(source: previewVideoSource()) { _ in }
        .frame(width: 430, height: 932)
}
