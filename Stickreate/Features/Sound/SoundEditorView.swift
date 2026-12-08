import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

/// Attaches a sound to an animated sticker.
///
/// Four sources, one trimmer: record with the microphone, pick an audio file,
/// use the item's video audio, or remove the sound. The preview animation and
/// the audio play together; the waveform carries the trim window with the same
/// language as the video filmstrip.
///
/// Copy rule: the pack import cannot carry audio yet, so nothing here claims
/// WhatsApp will play the sound. It is stored as a companion file and plays
/// where supported.
///
/// Entry point: `SoundEditorView(source: SoundEditSource, onDone: (SoundClip?) -> Void)`.
@MainActor
struct SoundEditorView: View {
    let source: SoundEditSource
    let onDone: (SoundClip?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var settings = SettingsStore.shared
    @State private var player = SoundAudioPlayer()
    @State private var recorder = SoundRecorder()

    // Source selection
    @State private var mode: SourceMode = .none
    @State private var matchVideoTrim = true

    // Working audio
    @State private var workingURL: URL?
    @State private var takeKind: SoundClip.Source?
    @State private var pickedFileName: String?
    @State private var existingClip: SoundClip?
    @State private var tempFiles: [URL] = []

    // Waveform + trim
    @State private var waveform: [Float] = []
    @State private var availableDuration: TimeInterval = 0
    @State private var lower: TimeInterval = 0
    @State private var upper: TimeInterval = 0
    @State private var isPreviewAvailable = false
    @State private var loopToken = 0

    // Screen states
    @State private var didPrepare = false
    @State private var isLoadingSource = false
    @State private var isPreparing = false
    @State private var isImportingFile = false
    @State private var isPermissionDenied = false
    @State private var videoHasNoAudio = false
    @State private var videoStill: UIImage?
    @State private var videoStillData: Data?
    @State private var noteMessage: String?
    @State private var errorMessage: String?
    @State private var errorTitle = ""
    @State private var errorAction: String?

    // Suggestion
    @State private var suggestion: SoundLoudestWindow.Result?

    // Export
    @State private var exportDuration: TimeInterval = SoundMP4Policy.defaultDuration
    @State private var matteColor: Color = .white
    @State private var audioMode: SoundAudioMode = .original
    @State private var videoAudioURL: URL?
    @State private var videoAudioDuration: TimeInterval = 0
    @State private var audioOffsetMs = 0
    @State private var isExporting = false
    @State private var exportProgress: Double = 0
    @State private var exportTask: Task<Void, Never>?

    // Confirmations and share
    @State private var showDiscardConfirm = false
    @State private var showReplaceRecording = false
    @State private var isSharing = false
    @State private var shareURLs: [URL] = []

    // Haptics
    @State private var modePulse = 0
    @State private var successPulse = 0
    @State private var warningPulse = 0
    @State private var errorPulse = 0
    @State private var recordStartPulse = 0
    @State private var recordStopPulse = 0

    private enum SourceMode: String, Hashable {
        case record
        case file
        case video
        case none

        var label: String {
            switch self {
            case .record: "Record"
            case .file: "File"
            case .video: "Video"
            case .none: "None"
            }
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Space.section) {
                    previewCard
                    sourceSection
                    waveformSection
                    transportSection
                    sourceSpecificSection
                    summarySection
                    exportSection
                }
                .padding(.horizontal, DS.Space.lg)
                .padding(.vertical, DS.Space.lg)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Sound")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .interactiveDismissDisabled(hasUnsavedTake || recorder.isRecording)
            .task { await prepareInitial() }
            .onDisappear { cleanup() }
            .onChange(of: matchVideoTrim) { _, isOn in
                guard isOn, let range = source.videoRange else { return }
                applyVideoRange(range)
            }
            .onChange(of: audioMode) { _, newMode in
                applyAudioMode(newMode)
            }
            .onChange(of: upper - lower) { oldValue, newValue in
                if newValue >= maxLength - 0.001, oldValue < maxLength - 0.001 {
                    warningPulse += 1
                }
            }
            .fileImporter(
                isPresented: $isImportingFile,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .alert(
                errorTitle.isEmpty ? String(localized: "Couldn't Add Sound") : errorTitle,
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { clearError() } }
                )
            ) {
                Button("OK", role: .cancel) { clearError() }
            } message: {
                Text(errorDetail)
            }
            .confirmationDialog(
                "Discard this sound?",
                isPresented: $showDiscardConfirm,
                titleVisibility: .visible
            ) {
                Button("Discard Sound", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog(
                "Replace the sound?",
                isPresented: $showReplaceRecording,
                titleVisibility: .visible
            ) {
                Button("Record Again", role: .destructive) {
                    Task { await beginRecording() }
                }
                Button("Keep Current Sound", role: .cancel) {}
            }
            .sheet(isPresented: $isSharing) {
                SoundShareSheet(urls: shareURLs) {
                    isSharing = false
                    clearShareFiles()
                }
            }
            .sensoryFeedback(.start, trigger: recordStartPulse)
            .sensoryFeedback(.stop, trigger: recordStopPulse)
            .haptic(.selection, trigger: modePulse)
            .haptic(.success, trigger: successPulse)
            .haptic(.warning, trigger: warningPulse)
            .haptic(.error, trigger: errorPulse)
            .announceOnChange(of: recorder.isRecording) { isRecording in
                isRecording ? "Recording sound" : "Recording stopped"
            }
            .announceOnChange(of: player.isPlaying) { isPlaying in
                isPlaying ? "Playing sound" : "Sound paused"
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { cancelTapped() }
                .accessibilityIdentifier("sound.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { finish() }
                .disabled(!canFinish)
                .accessibilityIdentifier("sound.done")
        }
    }

    // MARK: - Preview

    private var previewCard: some View {
        ZStack {
            SoundCheckerboard()
            SoundAnimatedPreview(
                data: source.animatedData,
                fallback: stillImage,
                isAnimating: player.isPlaying && !reduceMotion,
                loopToken: loopToken
            )
            .padding(DS.Space.md)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 280)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("sound.preview")
        .accessibilityLabel("Animated sticker preview")
        .accessibilityHint("Plays with the sound")
    }

    private var stillImage: UIImage? {
        if let videoStill { return videoStill }
        guard let data = source.animatedData else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Source selector

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text("Sound Source")
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 0) {
                ForEach(availableModes, id: \.self) { item in
                    Button {
                        select(item)
                    } label: {
                        Text(item.label)
                            .font(DS.TextRole.supporting.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        mode == item ? DS.ColorRole.contentSurfaceRaised : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityIdentifier("sound.source.\(item.rawValue)")
                    .accessibilityAddTraits(mode == item ? [.isSelected] : [])
                }
            }
            .padding(3)
            .background(
                DS.ColorRole.contentSurface,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sound.source")
            .accessibilityLabel("Sound source")
        }
    }

    private var availableModes: [SourceMode] {
        var modes: [SourceMode] = [.record, .file]
        if source.videoURL != nil {
            modes.append(.video)
        }
        modes.append(.none)
        return modes
    }

    // MARK: - Waveform

    private var waveformSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            if isLoadingSource {
                HStack(spacing: DS.Space.sm) {
                    ProgressView()
                    Text("Reading audio…")
                        .font(DS.TextRole.supporting)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
            } else if !hasTake {
                VStack(spacing: DS.Space.sm) {
                    Image(systemName: "waveform.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No sound yet")
                        .font(DS.TextRole.supporting)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
                .accessibilityElement(children: .combine)
            } else {
                SoundWaveformView(
                    samples: waveform,
                    duration: availableDuration,
                    playhead: player.currentTime,
                    lower: $lower,
                    upper: $upper,
                    maxSpan: max(maxLength, SoundTrimMath.minSpan),
                    isEnabled: workingURL != nil && !(mode == .video && matchVideoTrim),
                    onScrub: handleScrub
                )
            }

            HStack(spacing: DS.Space.sm) {
                Text("\(seconds(lower))–\(seconds(upper)) s")
                    .font(DS.TextRole.footnote.monospacedDigit())
                Spacer(minLength: 0)
                Text("\(seconds(max(0, upper - lower))) s of \(Int(maxLength)) s")
                    .font(DS.TextRole.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sound length")
            .accessibilityValue("\(seconds(max(0, upper - lower))) seconds of \(Int(maxLength))")

            if let suggestion, hasTake {
                Divider()
                suggestionRow(suggestion)
            }
        }
        .padding(DS.Space.md)
        .background(
            DS.ColorRole.contentSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .accessibilityIdentifier("sound.waveform")
    }

    private func suggestionRow(_ suggestion: SoundLoudestWindow.Result) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack(spacing: DS.Space.sm) {
                Label(
                    "Loudest \(Int(maxLength)) s starts at \(seconds(suggestion.startSeconds)) s",
                    systemImage: "waveform.badge.magnifyingglass"
                )
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button("Use Suggested Trim") { applySuggestedTrim() }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("sound.suggestion.apply")
            }

            if suggestion.isSilent {
                Text("Mostly silence. Pick another part of the file or record a sound.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            } else if suggestion.leadingSilenceMs >= 300 {
                Button {
                    skipLeadingSilence()
                } label: {
                    Label(
                        "Skip \(seconds(suggestion.leadingSilence)) s of Silence",
                        systemImage: "forward.end"
                    )
                    .font(DS.TextRole.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.ColorRole.accent)
                .accessibilityIdentifier("sound.suggestion.skip")
            }
        }
    }

    // MARK: - Transport

    private var transportSection: some View {
        VStack(spacing: DS.Space.md) {
            HStack(spacing: DS.Space.md) {
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: DS.minTapTarget, height: DS.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .disabled(!isPreviewAvailable)
                .accessibilityIdentifier("sound.play")
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityHint("Plays the sound with the animation")

                Button {
                    restartPlayback()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: DS.minTapTarget, height: DS.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .disabled(!isPreviewAvailable)
                .accessibilityIdentifier("sound.restart")
                .accessibilityLabel("Restart")
                .accessibilityHint("Starts the sound again from the trim start")

                HStack(spacing: DS.Space.sm) {
                    Image(systemName: "speaker.wave.2")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: Binding(
                            get: { player.volume },
                            set: { player.volume = $0 }
                        ),
                        in: 0...1
                    )
                    .accessibilityIdentifier("sound.volume")
                    .accessibilityLabel("Volume")
                }
                .disabled(!isPreviewAvailable)
            }

            if !isPreviewAvailable, existingClip != nil, workingURL == nil {
                Label(
                    "This sound is saved. It can't be previewed here.",
                    systemImage: "speaker.slash"
                )
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
            }

            if let noteMessage {
                Label(noteMessage, systemImage: "info.circle")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Source-specific area

    @ViewBuilder
    private var sourceSpecificSection: some View {
        switch mode {
        case .record:
            recordSection
        case .file:
            fileSection
        case .video:
            videoSection
        case .none:
            Text("The sticker will be silent.")
                .font(DS.TextRole.supporting)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var recordSection: some View {
        VStack(spacing: DS.Space.md) {
            if isPermissionDenied {
                EmptyState(
                    symbol: "mic.slash",
                    title: "Microphone Access Is Off",
                    message: "File and video sources still work. Turn on microphone access in Settings."
                ) {
                    Button("Open Settings") { openSettings() }
                        .buttonStyle(.glass)
                    Button("Try Again") {
                        Task { await beginRecording() }
                    }
                }
                .frame(minHeight: 180)
                .accessibilityIdentifier("sound.permissionDenied")
            } else {
                if recorder.isRecording {
                    Text(timeText(recorder.elapsed))
                        .font(DS.TextRole.supporting.monospacedDigit())
                        .accessibilityLabel("Recording time")
                        .accessibilityValue(timeText(recorder.elapsed))
                    levelMeter
                }

                recordButton

                Text(recorder.isRecording
                    ? "Tap to stop. Up to \(Int(maxLength)) s."
                    : "Tap to record. Up to \(Int(maxLength)) s."
                )
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var recordButton: some View {
        Button {
            recordTapped()
        } label: {
            Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.red)
                .frame(width: 64, height: 64)
                .frame(width: 88, height: 88)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .overlay {
            if recorder.isRecording {
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, recorder.elapsed / max(maxLength, 0.01))))
                    .stroke(
                        DS.ColorRole.accent,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("sound.record")
        .accessibilityLabel(recorder.isRecording ? "Stop recording" : "Record")
        .accessibilityValue(recorder.isRecording ? timeText(recorder.elapsed) : "")
    }

    private var levelMeter: some View {
        HStack(spacing: 2) {
            ForEach(0..<24, id: \.self) { index in
                Capsule()
                    .fill(
                        Double(index) / 24.0 < recorder.level
                            ? DS.ColorRole.accent
                            : Color.secondary.opacity(0.25)
                    )
                    .frame(width: 3, height: 16)
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Button {
                isImportingFile = true
            } label: {
                Label("Choose Audio File…", systemImage: "folder")
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("sound.chooseFile")
            .accessibilityHint("Opens Files to pick an audio file")

            if let pickedFileName, let workingURL, takeKind == .file {
                HStack(spacing: DS.Space.sm) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(pickedFileName)
                        .font(DS.TextRole.supporting)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let size = fileSize(workingURL) {
                        Text(byteText(size))
                            .font(DS.TextRole.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Pick an audio file. Its length is trimmed below.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            if isLoadingSource {
                HStack(spacing: DS.Space.sm) {
                    ProgressView()
                    Text("Reading video audio…")
                        .font(DS.TextRole.supporting)
                        .foregroundStyle(.secondary)
                }
            } else if videoHasNoAudio {
                Label(
                    "This video has no audio. Record one or choose a file.",
                    systemImage: "speaker.slash"
                )
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
            } else {
                Toggle("Match Video Trim", isOn: $matchVideoTrim)
                    .accessibilityIdentifier("sound.matchVideoTrim")
                Text("Using audio from the video. Turn the switch off to trim it freely.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Summary

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            if let animated = source.animatedData {
                summaryRow(
                    symbol: "photo",
                    title: "Animated WebP",
                    value: "\(byteText(animated.count)) of \(byteText(Limits.maxAnimatedBytes))"
                )
            }
            summaryRow(
                symbol: "waveform",
                title: "Source audio",
                value: summaryAudioText
            )

            Text("Saved as a companion file: Ogg Opus when available, AAC otherwise, up to 1 MB.")
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)

            Text("Sticker pack files can't carry audio yet. The sound is saved beside the sticker and plays where supported; WhatsApp playback isn't confirmed.")
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("sound.feasibility")
        }
        .padding(DS.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DS.ColorRole.contentSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .accessibilityIdentifier("sound.summary")
    }

    // MARK: - Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            Text("Export")
                .font(DS.TextRole.section)

            if isExporting {
                VStack(alignment: .leading, spacing: DS.Space.sm) {
                    ProgressView(value: min(max(exportProgress, 0), 1))
                        .accessibilityIdentifier("sound.export.progress")
                    HStack {
                        Text("Creating MP4…")
                            .font(DS.TextRole.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Cancel", role: .cancel) {
                            exportTask?.cancel()
                        }
                        .accessibilityIdentifier("sound.export.cancel")
                    }
                }
            } else {
                exportOptions

                Button {
                    exportMP4()
                } label: {
                    Label("Export MP4 with Sound", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(!canExportMP4)
                .accessibilityIdentifier("sound.export.mp4")

                Text("For WhatsApp's own sticker creator (beta, rolling out per account). WhatsApp Web, Desktop and the stable iPhone app send it as a normal video.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sound.export.copy")

                Text("WhatsApp's video creator trims video-derived sound to 5 s; image-based stickers can use 10 s.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)

                Button("Export WebP + Opus Pair") { exportPair() }
                    .buttonStyle(.bordered)
                    .disabled(!canExportPair)
                    .accessibilityIdentifier("sound.export.pair")

                Button("Export Project Bundle") { exportBundle() }
                    .buttonStyle(.bordered)
                    .disabled(!canExportPair)
                    .accessibilityIdentifier("sound.export.bundle")
            }
        }
        .padding(DS.Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DS.ColorRole.contentSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .accessibilityIdentifier("sound.export")
    }

    private var exportOptions: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            Picker("Length", selection: $exportDuration) {
                Text("5 s").tag(TimeInterval(5))
                Text("10 s").tag(TimeInterval(10))
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("sound.export.duration")

            if videoAudioURL != nil {
                Picker("Audio", selection: $audioMode) {
                    ForEach(SoundAudioMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("sound.export.audioMode")
            }

            ColorPicker("Matte Color", selection: $matteColor, supportsOpacity: false)
                .accessibilityIdentifier("sound.export.matte")
        }
    }

    private func summaryRow(symbol: String, title: String, value: String) -> some View {
        HStack(spacing: DS.Space.sm) {
            Label(title, systemImage: symbol)
                .font(DS.TextRole.supporting)
            Spacer(minLength: 0)
            Text(value)
                .font(DS.TextRole.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }

    // MARK: - Derived state

    private var maxLength: TimeInterval {
        min(min(source.maxSoundDuration, settings.soundMaxDuration), SoundClip.maxDuration)
    }

    private var hasTake: Bool {
        workingURL != nil || existingClip != nil
    }

    private var hasUnsavedTake: Bool {
        mode != .none && hasTake
    }

    private var canFinish: Bool {
        guard !isPreparing, !isExporting, !isLoadingSource, !recorder.isRecording else { return false }
        return mode == .none || hasTake
    }

    private var webpData: Data? {
        guard let data = source.animatedData, WebPFormat.isWebP(data) else { return nil }
        return data
    }

    private var canExportPair: Bool {
        webpData != nil && canFinish && mode != .none && !isPreparing && !isExporting
    }

    private var exportMediaData: Data? {
        source.animatedData ?? videoStillData
    }

    private var canExportMP4: Bool {
        guard !isPreparing, !isExporting, !isLoadingSource, !recorder.isRecording else { return false }
        guard exportMediaData != nil else { return false }
        let audio = selectedAudio
        return audioMode == .mute || audio.url != nil
    }

    private var selectedAudio: (url: URL?, duration: TimeInterval) {
        switch audioMode {
        case .mute:
            return (nil, 0)
        case .original:
            if let videoAudioURL {
                return (videoAudioURL, videoAudioDuration)
            }
            return (workingURL, availableDuration)
        case .replace:
            return (workingURL, availableDuration)
        }
    }

    private var errorDetail: String {
        [errorMessage, errorAction]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private var summaryAudioText: String {
        if mode == .none { return "None" }
        if workingURL == nil, let existingClip {
            return "\(existingClip.source.label), \(byteText(existingClip.byteSize))"
        }
        if let workingURL {
            let size = fileSize(workingURL).map(byteText) ?? "—"
            return "\(takeKind?.label ?? "Audio"), \(size)"
        }
        return "None"
    }

    // MARK: - Preparation

    @MainActor
    private func prepareInitial() async {
        guard !didPrepare else { return }
        didPrepare = true

        recorder.maxDuration = maxLength
        player.onLoop = { loopToken += 1 }
        recorder.onAutoStop = { url in
            Task { @MainActor in
                await handleRecordedTake(url, interrupted: false)
            }
        }
        recorder.onInterruption = { url in
            Task { @MainActor in
                await handleRecordedTake(url, interrupted: true)
            }
        }

        switch source {
        case .video(_, _, _, _):
            await loadVideoAudio()
        case .animated(_, _):
            mode = .none
        case .attached(let clip, _, _):
            await openAttached(clip)
        }
    }

    @MainActor
    private func openAttached(_ clip: SoundClip) async {
        existingClip = clip
        takeKind = clip.source
        mode = sourceMode(for: clip.source)

        guard clip.isPlayableInApp else {
            isPreviewAvailable = false
            availableDuration = min(clip.duration, SoundClip.maxDuration)
            lower = 0
            upper = min(availableDuration, maxLength)
            return
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-attached-\(UUID().uuidString)")
            .appendingPathExtension(clip.fileExtension)
        do {
            try clip.data.write(to: url, options: .atomic)
        } catch {
            return
        }
        tempFiles.append(url)

        pausePlayback()
        workingURL = url
        waveform = []
        let loaded = player.load(url: url)
        isPreviewAvailable = loaded
        guard loaded else {
            workingURL = nil
            return
        }

        existingClip = nil
        availableDuration = min(max(player.duration, clip.duration), SoundClip.maxDuration)
        let range = SoundTrimMath.initialRange(available: availableDuration, maxDuration: maxLength)
        lower = range.start
        upper = range.end
        await loadWaveform(url: url)
        Task { await analyzeSuggestion(url: url) }
    }

    @MainActor
    private func loadVideoAudio() async {
        guard let videoURL = source.videoURL else {
            mode = .none
            return
        }
        mode = .video
        isLoadingSource = true
        videoHasNoAudio = false
        noteMessage = nil

        if source.animatedData == nil {
            let time = source.videoRange.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
            let still = try? await FrameExtractor.thumbnail(fromVideoAt: videoURL, at: time)
            videoStill = still
            videoStillData = still?.pngData()
        }

        do {
            let audio = try await SoundSourceLoader.audioFile(fromVideo: videoURL)
            tempFiles.append(audio)
            videoAudioURL = audio
            videoAudioDuration = (try? await SoundSourceLoader.duration(of: audio)) ?? 0
            audioMode = .original
            isLoadingSource = false
            await adoptSource(
                url: audio,
                kind: .video,
                targetRange: source.videoRange.map {
                    SoundRange(start: $0.lowerBound, end: $0.upperBound)
                }
            )
            matchVideoTrim = true
        } catch {
            isLoadingSource = false
            videoHasNoAudio = true
            mode = source.videoURL == nil ? .none : .video
        }
    }

    @MainActor
    private func adoptSource(
        url: URL,
        kind: SoundClip.Source,
        targetRange: SoundRange? = nil
    ) async {
        pausePlayback()
        workingURL = url
        takeKind = kind
        mode = sourceMode(for: kind)
        noteMessage = nil
        waveform = []
        suggestion = nil
        if kind != .video, videoAudioURL != nil {
            audioMode = .replace
        }

        let loaded = player.load(url: url)
        isPreviewAvailable = loaded
        guard loaded else {
            availableDuration = 0
            lower = 0
            upper = 0
            present(SoundExportError.unreadableAudio)
            return
        }

        availableDuration = min(player.duration, SoundClip.maxDuration)
        let desired = targetRange.map {
            SoundTrimMath.clamp($0, available: availableDuration, maxDuration: maxLength)
        } ?? SoundTrimMath.initialRange(available: availableDuration, maxDuration: maxLength)
        lower = desired.start
        upper = desired.end

        await loadWaveform(url: url)
        Task { await analyzeSuggestion(url: url) }
    }

    @MainActor
    private func loadWaveform(url: URL) async {
        let peaks = await Task.detached(priority: .userInitiated) { () -> [Float]? in
            try? SoundWaveform.peaks(from: url, count: 160)
        }.value
        waveform = peaks ?? []
    }

    @MainActor
    private func analyzeSuggestion(url: URL) async {
        let windowMs = Int((min(maxLength, SoundClip.maxDuration) * 1000).rounded())
        guard windowMs >= 100 else { return }
        let result = await Task.detached(priority: .utility) { () -> SoundLoudestWindow.Result? in
            try? SoundLoudestWindow.suggest(for: url, windowMs: windowMs)
        }.value
        guard workingURL == url, let result else { return }
        suggestion = result
    }

    private func applySuggestedTrim() {
        guard let suggestion else { return }
        matchVideoTrim = false
        let span = min(maxLength, availableDuration)
        guard span > 0 else { return }
        let start = min(suggestion.startSeconds, max(0, availableDuration - span))
        let range = SoundTrimMath.clamp(
            SoundRange(start: start, end: start + span),
            available: availableDuration,
            maxDuration: maxLength
        )
        lower = range.start
        upper = range.end
    }

    private func skipLeadingSilence() {
        guard let suggestion, suggestion.leadingSilenceMs > 0 else { return }
        matchVideoTrim = false
        let span = min(max(upper - lower, SoundTrimMath.minSpan), maxLength)
        guard span > 0 else { return }
        let start = min(suggestion.leadingSilence, max(0, availableDuration - span))
        let range = SoundTrimMath.clamp(
            SoundRange(start: start, end: start + span),
            available: availableDuration,
            maxDuration: maxLength
        )
        lower = range.start
        upper = range.end
    }

    private func applyAudioMode(_ newMode: SoundAudioMode) {
        switch newMode {
        case .original:
            if matchVideoTrim, let videoRange = source.videoRange {
                applyVideoRange(videoRange)
            } else if videoAudioDuration > 0 {
                let range = SoundTrimMath.initialRange(
                    available: videoAudioDuration,
                    maxDuration: maxLength
                )
                lower = range.start
                upper = range.end
            }
        case .replace:
            let range = SoundTrimMath.initialRange(
                available: availableDuration,
                maxDuration: maxLength
            )
            lower = range.start
            upper = range.end
        case .mute:
            break
        }
    }

    private func applyVideoRange(_ range: ClosedRange<TimeInterval>) {
        let clamped = SoundTrimMath.clamp(
            SoundRange(start: range.lowerBound, end: range.upperBound),
            available: availableDuration,
            maxDuration: maxLength
        )
        lower = clamped.start
        upper = clamped.end
    }

    private func sourceMode(for kind: SoundClip.Source) -> SourceMode {
        switch kind {
        case .recorded: .record
        case .file: .file
        case .video: source.videoURL != nil ? .video : .file
        }
    }

    // MARK: - Source changes

    private func select(_ newMode: SourceMode) {
        guard newMode != mode else { return }
        pausePlayback()
        modePulse += 1
        noteMessage = nil

        switch newMode {
        case .none:
            mode = .none

        case .video:
            mode = .video
            matchVideoTrim = true
            if takeKind != .video || workingURL == nil {
                Task { await loadVideoAudio() }
            } else if let range = source.videoRange {
                applyVideoRange(range)
            }

        case .record, .file:
            mode = newMode
        }
    }

    // MARK: - Recording

    private func recordTapped() {
        if recorder.isRecording {
            if let url = recorder.stop() {
                Task { await handleRecordedTake(url, interrupted: false) }
            }
            return
        }
        if hasTake {
            showReplaceRecording = true
        } else {
            Task { await beginRecording() }
        }
    }

    @MainActor
    private func beginRecording() async {
        mode = .record
        pausePlayback()
        let granted = await recorder.requestPermission()
        guard granted else {
            isPermissionDenied = true
            warningPulse += 1
            return
        }

        isPermissionDenied = false
        recorder.maxDuration = maxLength
        do {
            try recorder.start()
            recordStartPulse += 1
        } catch {
            present(error)
        }
    }

    @MainActor
    private func handleRecordedTake(_ url: URL, interrupted: Bool) async {
        recordStopPulse += 1
        tempFiles.append(url)
        if interrupted {
            noteMessage = String(localized: "Recording stopped by another app. The take so far was kept.")
        }
        pickedFileName = nil
        existingClip = nil
        await adoptSource(url: url, kind: .recorded)
    }

    // MARK: - File import

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let copy = try SoundSourceLoader.importFile(at: url)
                tempFiles.append(copy)
                pickedFileName = url.lastPathComponent
                existingClip = nil
                Task { await adoptSource(url: copy, kind: .file) }
            } catch {
                present(error)
            }
        case .failure(let error):
            present(error)
        }
    }

    // MARK: - Playback

    private func togglePlayback() {
        guard isPreviewAvailable else { return }
        if player.isPlaying {
            player.pause()
            return
        }
        let range = previewRange
        guard range.duration >= SoundTrimMath.minSpan else { return }
        player.play(range: range)
    }

    private func restartPlayback() {
        guard isPreviewAvailable else { return }
        player.pause()
        player.seek(to: previewRange.start)
        player.play(range: previewRange)
        loopToken += 1
    }

    /// Preview uses the same trim plan as the exporters, so the source
    /// boundaries cannot drift. The silence offset is an export timeline
    /// feature and is not previewed.
    private var previewRange: SoundRange {
        SoundTrimPlan.make(
            sourceDuration: availableDuration,
            trim: SoundRange(start: lower, end: upper),
            targetDuration: max(upper - lower, SoundTrimMath.minSpan),
            maxDuration: maxLength
        ).sourceRange
    }

    private func handleScrub(_ time: TimeInterval) {
        if player.isPlaying {
            player.pause()
        }
        player.seek(to: time)
    }

    private func pausePlayback() {
        if player.isPlaying {
            player.pause()
        }
    }

    // MARK: - Finish / export

    private func finish() {
        guard canFinish else { return }
        isPreparing = true
        pausePlayback()

        Task {
            do {
                let clip = try await encodeCurrent()
                isPreparing = false
                if clip != nil { successPulse += 1 }
                onDone(clip)
                dismiss()
            } catch {
                isPreparing = false
                present(error)
            }
        }
    }

    private func exportMP4() {
        guard canExportMP4, let media = exportMediaData else { return }
        let audio = selectedAudio
        let request = SoundMP4Request(
            imageData: media,
            audioURL: audioMode == .mute ? nil : audio.url,
            audioDuration: audio.duration,
            audioTrim: SoundRange(start: lower, end: upper),
            audioOffsetMs: audioOffsetMs,
            duration: exportDuration,
            matte: SoundMatte(color: matteColor),
            isMuted: audioMode == .mute
        )

        isExporting = true
        exportProgress = 0
        pausePlayback()

        exportTask = Task {
            do {
                let url = try await SoundMP4Exporter.export(request) { value in
                    Task { @MainActor in
                        exportProgress = value
                    }
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: url)
                    isExporting = false
                    return
                }
                isExporting = false
                shareURLs = [url]
                isSharing = true
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                present(error)
            }
        }
    }

    private func exportPair() {
        guard canExportPair, let webp = webpData else { return }
        isPreparing = true
        pausePlayback()

        Task {
            do {
                guard let clip = try await encodeCurrent() else {
                    throw SoundExportError.emptyOutput
                }
                let urls = try SoundExporter.pairFiles(
                    stickerWebP: webp,
                    clip: clip,
                    baseName: "sticker"
                )
                isPreparing = false
                shareURLs = urls
                isSharing = true
            } catch {
                isPreparing = false
                present(error)
            }
        }
    }

    private func exportBundle() {
        guard canExportPair, let webp = webpData else { return }
        isPreparing = true
        pausePlayback()

        Task {
            do {
                guard let clip = try await encodeCurrent() else {
                    throw SoundExportError.emptyOutput
                }
                let url = try SoundExporter.pairBundle(
                    stickerWebP: webp,
                    clip: clip,
                    baseName: "sticker"
                )
                isPreparing = false
                shareURLs = [url]
                isSharing = true
            } catch {
                isPreparing = false
                present(error)
            }
        }
    }

    /// The clip Done/Export commits. `nil` means "remove the sound".
    private func encodeCurrent() async throws -> SoundClip? {
        guard mode != .none else { return nil }
        if let workingURL, let kind = takeKind {
            return try await SoundExporter.makeClip(
                from: workingURL,
                source: kind,
                range: SoundRange(start: lower, end: upper),
                maxDuration: maxLength
            )
        }
        return existingClip
    }

    private func cancelTapped() {
        if hasUnsavedTake {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    // MARK: - Errors

    private func present(_ error: Error) {
        if let soundError = error as? SoundExportError {
            errorTitle = soundError.title
            errorMessage = soundError.errorDescription
            errorAction = soundError.action
        } else {
            errorTitle = String(localized: "Couldn't Finish the Export")
            errorMessage = error.localizedDescription
            errorAction = String(localized: "Try again.")
        }
        errorPulse += 1
    }

    private func clearError() {
        errorMessage = nil
        errorTitle = ""
        errorAction = nil
    }

    // MARK: - Cleanup

    private func cleanup() {
        exportTask?.cancel()
        exportTask = nil
        player.stop()
        if recorder.isRecording {
            recorder.cancel()
        }
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempFiles.removeAll()
        if !isSharing {
            clearShareFiles()
        }
    }

    private func clearShareFiles() {
        if let directory = shareURLs.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: directory)
        }
        shareURLs.removeAll()
    }

    // MARK: - Formatting

    private func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f", max(0, value))
    }

    private func timeText(_ value: TimeInterval) -> String {
        String(format: "%.1f s", max(0, value))
    }

    private func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func fileSize(_ url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Content-layer decorations

/// Opaque transparency checkerboard for the preview. Content layer, never glass.
private struct SoundCheckerboard: View {
    private let cell: CGFloat = 12

    var body: some View {
        Canvas { context, size in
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
                    let color = (row + column).isMultiple(of: 2)
                        ? Color(uiColor: .systemBackground)
                        : Color(uiColor: .systemGray5)
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
    }
}
