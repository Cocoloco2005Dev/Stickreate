import SwiftUI
import UIKit
import ImageIO

/// Whether to ask Original vs Intelligent Cut for each photo. Mirrors the
/// Settings toggle "Ask About Background" (default on). One place to change if
/// the settings store gets a typed property for it.
enum CreateSettings {
    static let askAboutBackgroundKey = "stickreate.askAboutBackground"

    static var askAboutBackground: Bool {
        UserDefaults.standard.object(forKey: askAboutBackgroundKey) as? Bool ?? true
    }
}

/// Image helpers for the Create screens.
enum CreateImageLoader {
    /// Downsampled still from an image or GIF file, or a poster frame for video.
    static func thumbnail(for source: StickerSource, maxPixel: Int) async -> UIImage? {
        switch source {
        case .image, .gif:
            let url = StickerSourceStore.url(for: source)
            return await Task.detached(priority: .utility) {
                downsample(url: url, maxPixel: maxPixel)
            }.value
        case .video:
            return try? await FrameExtractor.thumbnail(
                fromVideoAt: StickerSourceStore.url(for: source),
                at: 0
            )
        }
    }

    nonisolated static func downsample(url: URL, maxPixel: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// The photo path of the item editor, presented inside the Create tab's
/// full-screen cover:
///
/// 1. Background (only when "Ask About Background" is on): Original is the
///    default, Intelligent Cut runs Apple Vision on the device and shows the
///    result before anything is applied.
/// 2. Adjust (`StickerEditorView`): subject select, manual tools, crop, Apply.
struct PhotoEditFlow: View {
    let source: StickerSource
    /// The finished sticker and a short description of the edit.
    let onDone: (StickerItem, String) -> Void

    @Environment(\.dismiss) private var dismiss

    private enum Step {
        case background
        case adjust
    }

    @State private var step: Step
    @State private var choice: StickerBackgroundChoice = .original
    @State private var previewImage: UIImage?
    @State private var cut = BackgroundCutState()
    @State private var analyzed: SubjectMaskModel?
    @State private var analysisTask: Task<Void, Never>?
    @State private var report = AdjustReport()

    init(source: StickerSource, onDone: @escaping (StickerItem, String) -> Void) {
        self.source = source
        self.onDone = onDone
        _step = State(initialValue: CreateSettings.askAboutBackground ? .background : .adjust)
    }

    var body: some View {
        switch step {
        case .background:
            backgroundStep
        case .adjust:
            StickerEditorView(
                source: source,
                initialBackground: choice,
                preAnalyzed: analyzed,
                report: report
            ) { sticker in
                onDone(sticker, report.note)
            }
        }
    }

    // MARK: - Background step

    private var backgroundStep: some View {
        NavigationStack {
            BackgroundChoiceView(
                previewImage: previewImage,
                choice: $choice,
                cut: cut,
                onRetry: { startAnalysis() }
            )
            .navigationTitle("Background")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        analysisTask?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("background.cancel")
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button {
                    proceed()
                } label: {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .padding(.horizontal, DS.Space.lg)
                .accessibilityIdentifier("background.continue")
            }
        }
        .task { await loadPreview() }
        .onChange(of: choice) { _, newChoice in
            if newChoice == .aiCut {
                if cut.phase == .idle || cut.phase == .failed { startAnalysis() }
            } else {
                // Switching back cancels a running analysis.
                analysisTask?.cancel()
                analysisTask = nil
                if cut.phase == .finding { cut.phase = .idle }
            }
        }
    }

    private func loadPreview() async {
        guard previewImage == nil else { return }
        previewImage = await CreateImageLoader.thumbnail(for: source, maxPixel: 900)
    }

    private func startAnalysis() {
        analysisTask?.cancel()
        cut = BackgroundCutState(phase: .finding, cutoutImage: nil)
        let source = self.source
        analysisTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                StickerSourceStore.image(for: source)
            }.value
            guard let loaded else {
                if !Task.isCancelled { cut.phase = .failed }
                return
            }
            do {
                let model = try await SubjectSegmenter.analyze(loaded)
                if Task.isCancelled { return }
                analyzed = model
                if model.outcome == .subjects {
                    let cutout = model.render(size: CGSize(width: 480, height: 480))
                        .map { UIImage(cgImage: $0) }
                    cut = BackgroundCutState(
                        phase: .found(count: max(1, model.instanceIDs.count)),
                        cutoutImage: cutout
                    )
                } else {
                    cut = BackgroundCutState(phase: .none, cutoutImage: nil)
                }
            } catch {
                if Task.isCancelled { return }
                analyzed = nil
                cut = BackgroundCutState(phase: .failed, cutoutImage: nil)
            }
        }
    }

    private func proceed() {
        analysisTask?.cancel()
        analysisTask = nil
        // Only hand the analysis on when Intelligent Cut is the choice and it finished.
        if choice != .aiCut { analyzed = nil }
        step = .adjust
    }
}
