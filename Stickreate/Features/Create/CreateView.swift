import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

/// The Create tab: a work list of picked photos, videos and GIFs. Each row
/// imports, builds and fails on its own, so one bad item never loses the
/// rest. "Add N to Pack…" asks for a destination pack explicitly.
@MainActor
struct CreateView: View {
    /// Called when the user taps "View Pack" in the confirmation banner.
    var onViewPack: ((UUID) -> Void)?

    init(onViewPack: ((UUID) -> Void)? = nil) {
        self.onViewPack = onViewPack
    }

    private let queue = CreateQueue.shared
    private let store = PackStore.shared

    @State private var pickerSelection: [PhotosPickerItem] = []
    @State private var cover: Cover?
    @State private var sheet: SheetKind?
    @State private var showFileImporter = false
    @State private var showRemoveAll = false
    @State private var banner: BannerState?
    @State private var successPulse = 0
    @State private var errorPulse = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let pickerFilter: PHPickerFilter = .any(of: [.images, .videos])

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    // MARK: - Presentation state

    private enum Cover: Identifiable {
        case camera
        case photo(UUID)
        case video(UUID)
        case gif(UUID)

        var id: String {
            switch self {
            case .camera: "camera"
            case .photo(let id): "photo-\(id.uuidString)"
            case .video(let id): "video-\(id.uuidString)"
            case .gif(let id): "gif-\(id.uuidString)"
            }
        }
    }

    private enum SheetKind: Identifiable {
        case destination
        case preview(StickerItem)

        var id: String {
            switch self {
            case .destination: "destination"
            case .preview(let sticker): "preview-\(sticker.id.uuidString)"
            }
        }
    }

    private struct BannerState: Equatable {
        let id = UUID()
        var message: String
        var symbol: String
        var packID: UUID?
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            content
                .background(DS.ColorRole.canvasBackground)
                .navigationTitle("Create")
                .toolbar { toolbarContent }
                .safeAreaBar(edge: .bottom) { bottomBar }
                .overlay(alignment: .top) { bannerOverlay }
                .stickerDrop { sources in
                    queue.addDropped(sources)
                } onError: { message in
                    show(BannerState(message: message, symbol: "exclamationmark.triangle.fill"), isError: true)
                }
        }
        .fullScreenCover(item: $cover) { target in
            coverContent(target)
        }
        .sheet(item: $sheet) { kind in
            sheetContent(kind)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image, .movie, .gif],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .alert("Remove All Items?", isPresented: $showRemoveAll) {
            Button("Remove All", role: .destructive) { queue.removeAll() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This discards the items in the queue and any edits you made to them.")
        }
        .onChange(of: pickerSelection) { _, picks in
            guard !picks.isEmpty else { return }
            queue.addPicked(picks)
            pickerSelection = []
        }
        .onChange(of: queue.notice) { _, notice in
            guard let notice else { return }
            show(
                BannerState(
                    message: notice.message,
                    symbol: notice.isError ? "exclamationmark.triangle.fill" : "info.circle.fill"
                ),
                isError: notice.isError
            )
            queue.notice = nil
        }
        .haptic(.success, trigger: successPulse)
        .haptic(.error, trigger: errorPulse)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if queue.items.isEmpty {
            emptyState
        } else {
            list
        }
    }

    private var emptyState: some View {
        EmptyState(
            symbol: "photo.on.rectangle.angled",
            title: String(localized: "Nothing to Make Yet"),
            message: String(localized: "Pick photos, videos or GIFs. Everything stays on this iPhone."),
            identifier: "create.emptyState"
        ) {
            VStack(spacing: DS.Space.md) {
                mediaPicker {
                    Label("Choose Photos and Videos", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("create.emptyState.primaryAction")

                if cameraAvailable {
                    Button("Take Photo", systemImage: "camera") { requestCamera() }
                        .frame(minHeight: DS.minTapTarget)
                        .accessibilityIdentifier("create.emptyState.camera")
                }

                Button("From Files", systemImage: "folder") { showFileImporter = true }
                    .frame(minHeight: DS.minTapTarget)
                    .accessibilityIdentifier("create.emptyState.files")
            }
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
                    row(index: index, item: item)
                }
            } header: {
                Text(summaryText)
                    .font(.footnote.monospacedDigit())
                    .textCase(nil)
                    .accessibilityIdentifier("create.summary")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("create.list")
    }

    private func row(index: Int, item: CreateQueue.Item) -> some View {
        CreateRow(
            index: index,
            item: item,
            title: queue.title(for: item),
            onEdit: { edit(item) },
            onPreview: { if let sticker = item.sticker { sheet = .preview(sticker) } },
            onCreate: { queue.retry(item.id) },
            onCancelCreate: { queue.cancelCreate(item.id) },
            onRemove: { queue.remove(item.id) }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                queue.remove(item.id)
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            if case .failed = item.phase {
                Button {
                    queue.retry(item.id)
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .tint(DS.ColorRole.accent)
            }
        }
    }

    private var summaryText: String {
        var parts: [String] = []
        if queue.readyCount > 0 { parts.append(String(localized: "\(queue.readyCount) ready")) }
        if queue.busyCount > 0 { parts.append(String(localized: "\(queue.busyCount) creating")) }
        if queue.failedCount > 0 { parts.append(String(localized: "\(queue.failedCount) failed")) }
        if queue.needsEditCount > 0 { parts.append(String(localized: "\(queue.needsEditCount) to edit")) }
        return parts.isEmpty ? String(localized: "Getting ready") : parts.joined(separator: ", ")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            mediaPicker {
                Label("Add Media", systemImage: "plus")
            }
            .accessibilityIdentifier("create.addMedia")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Menu {
                if cameraAvailable {
                    Button("Take Photo", systemImage: "camera") { requestCamera() }
                }
                Button("From Files", systemImage: "folder") { showFileImporter = true }
                Divider()
                Button("Remove All", systemImage: "trash", role: .destructive) {
                    showRemoveAll = true
                }
                .disabled(queue.items.isEmpty)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .accessibilityIdentifier("create.moreMenu")
        }
    }

    private func mediaPicker<PickerLabel: View>(
        @ViewBuilder label: @escaping () -> PickerLabel
    ) -> some View {
        PhotosPicker(
            selection: $pickerSelection,
            maxSelectionCount: max(1, queue.capacityLeft),
            selectionBehavior: .ordered,
            matching: Self.pickerFilter
        ) {
            label()
        }
        .disabled(queue.capacityLeft == 0)
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if !queue.items.isEmpty {
            if queue.readyCount > 0 {
                Button {
                    sheet = .destination
                } label: {
                    Text("Add \(queue.readyCount) to Pack…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .padding(.horizontal, DS.Space.lg)
                .accessibilityIdentifier("create.addToPack")
            } else {
                Text(bottomHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                    .padding(.horizontal, DS.Space.lg)
            }
        }
    }

    private var bottomHint: String {
        if queue.needsEditCount > 0 {
            return String(localized: "Edit the first item to continue")
        }
        if queue.failedCount > 0 && queue.busyCount == 0 {
            return String(localized: "Retry or remove the failed items")
        }
        return String(localized: "Creating stickers…")
    }

    // MARK: - Banner

    @ViewBuilder
    private var bannerOverlay: some View {
        if let banner {
            HStack(spacing: DS.Space.sm) {
                Image(systemName: banner.symbol)
                    .foregroundStyle(DS.ColorRole.accent)
                    .accessibilityHidden(true)
                Text(banner.message)
                    .font(DS.TextRole.supporting.weight(.semibold))
                    .multilineTextAlignment(.leading)
                if let packID = banner.packID, let onViewPack {
                    Button("View Pack") {
                        self.banner = nil
                        onViewPack(packID)
                    }
                    .font(DS.TextRole.supporting.weight(.semibold))
                    .frame(minHeight: DS.minTapTarget)
                    .accessibilityIdentifier("create.banner.viewPack")
                }
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.vertical, DS.Space.xs)
            .background(DS.ColorRole.contentSurface, in: Capsule())
            .overlay(Capsule().stroke(.quaternary, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            .padding(.top, DS.Space.sm)
            .padding(.horizontal, DS.Space.lg)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("create.banner")
            .task(id: banner.id) {
                try? await Task.sleep(for: .seconds(banner.packID == nil ? 3 : 5))
                guard !Task.isCancelled else { return }
                self.banner = nil
            }
        }
    }

    private func show(_ state: BannerState, isError: Bool = false) {
        withAnimation(reduceMotion ? nil : DS.Motion.standard) {
            banner = state
        }
        if isError { errorPulse += 1 }
        UIAccessibility.post(notification: .announcement, argument: state.message)
    }

    // MARK: - Covers and sheets

    @ViewBuilder
    private func coverContent(_ target: Cover) -> some View {
        switch target {
        case .camera:
            CameraPicker(
                onCapture: { image in
                    cover = nil
                    queue.addCaptured(image)
                },
                onCancel: { cover = nil }
            )
            .ignoresSafeArea()

        case .photo(let id):
            if let source = queue.source(for: id) {
                PhotoEditFlow(source: source) { sticker, note in
                    queue.applyEdit(id, sticker: sticker, note: note)
                    successPulse += 1
                }
            } else {
                missingOriginal
            }

        case .video(let id):
            if let source = queue.source(for: id) {
                VideoTrimView(source: source) { sticker in
                    queue.applyEdit(id, sticker: sticker, note: String(localized: "Trimmed"))
                    successPulse += 1
                }
            } else {
                missingOriginal
            }

        case .gif(let id):
            if let source = queue.source(for: id) {
                GIFTrimView(source: source) { sticker in
                    queue.applyEdit(id, sticker: sticker, note: String(localized: "Edited"))
                    successPulse += 1
                }
            } else {
                missingOriginal
            }
        }
    }

    private var missingOriginal: some View {
        EmptyState(
            symbol: "exclamationmark.triangle",
            title: String(localized: "Original Not Available"),
            message: String(localized: "This item was removed from the queue.")
        ) {
            Button("Close") { cover = nil }
                .buttonStyle(.glassProminent)
        }
    }

    @ViewBuilder
    private func sheetContent(_ kind: SheetKind) -> some View {
        switch kind {
        case .destination:
            CreateDestinationSheet(
                store: store,
                kind: queue.lockedKind,
                count: queue.readyCount
            ) { packID in
                addToPack(packID)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)

        case .preview(let sticker):
            StickerPreviewSheet(item: sticker)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Actions

    private func edit(_ item: CreateQueue.Item) {
        guard let media = item.media, item.source != nil else { return }
        switch item.phase {
        case .importing, .processing:
            return
        default:
            break
        }
        switch media {
        case .photo: cover = .photo(item.id)
        case .video: cover = .video(item.id)
        case .gif: cover = .gif(item.id)
        }
    }

    private func addToPack(_ packID: UUID) {
        sheet = nil
        guard let summary = queue.commit(to: packID, store: store) else {
            show(
                BannerState(
                    message: String(localized: "That pack is no longer available."),
                    symbol: "exclamationmark.triangle.fill"
                ),
                isError: true
            )
            return
        }
        SettingsStore.shared.refreshStorageSummary()

        if summary.added > 0 {
            successPulse += 1
            var message = String(localized: "Added \(summary.added) to \(summary.packName)")
            if summary.failed > 0 {
                message += ". " + String(localized: "\(summary.failed) couldn't be added.")
            }
            show(
                BannerState(message: message, symbol: "checkmark.circle.fill", packID: summary.packID)
            )
        } else if summary.failed > 0 {
            show(
                BannerState(
                    message: String(localized: "Couldn't add \(summary.failed) items. Check the failed rows."),
                    symbol: "exclamationmark.triangle.fill"
                ),
                isError: true
            )
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            queue.addFiles(urls)
        case .failure(let error):
            show(
                BannerState(message: error.localizedDescription, symbol: "exclamationmark.triangle.fill"),
                isError: true
            )
        }
    }

    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cover = .camera
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        cover = .camera
                    } else {
                        cameraOff()
                    }
                }
            }
        default:
            cameraOff()
        }
    }

    private func cameraOff() {
        show(
            BannerState(
                message: String(localized: "Camera access is off. Turn it on in Settings to take a photo."),
                symbol: "exclamationmark.triangle.fill"
            ),
            isError: true
        )
    }
}

// MARK: - Row

private struct CreateRow: View {
    let index: Int
    let item: CreateQueue.Item
    let title: String
    let onEdit: () -> Void
    let onPreview: () -> Void
    /// Retry a failed item, or create a waiting video with defaults.
    let onCreate: () -> Void
    let onCancelCreate: () -> Void
    let onRemove: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var canEdit: Bool {
        guard item.source != nil, item.media != nil else { return false }
        switch item.phase {
        case .importing, .processing: return false
        default: return true
        }
    }

    private var isFailed: Bool {
        if case .failed = item.phase { return true }
        return false
    }

    private var isProcessing: Bool {
        if case .processing = item.phase { return true }
        return false
    }

    private var waitsForUser: Bool {
        item.phase == .queued && !item.autoCreate && item.source != nil
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.md))

        layout {
            Button(action: onEdit) {
                HStack(spacing: DS.Space.md) {
                    CreateThumbnail(item: item)
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(title)
                            .font(DS.TextRole.cardTitle)
                            .foregroundStyle(.primary)
                        statusView
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 72)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canEdit)
            .accessibilityLabel(Text("\(title), \(statusText)"))
            .accessibilityHint(Text(canEdit ? "Opens the editor" : ""))
            .accessibilityIdentifier("create.row.\(index)")

            HStack(spacing: DS.Space.xs) {
                trailingAction
                menu
            }
        }
    }

    // MARK: Status

    @ViewBuilder
    private var statusView: some View {
        switch item.phase {
        case .importing:
            HStack(spacing: DS.Space.sm) {
                ProgressView().controlSize(.small)
                Text("Importing…")
            }
            .font(DS.TextRole.supporting)
            .foregroundStyle(.secondary)

        case .processing(let stage, let fraction):
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                if let fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(processingText(stage: stage, fraction: fraction))
                    .font(DS.TextRole.supporting.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

        case .queued:
            statusLabel(statusText, symbol: waitsForUser ? "scissors" : "clock", tint: .secondary)

        case .ready:
            statusLabel(statusText, symbol: "checkmark.circle.fill", tint: DS.ColorRole.accent)

        case .failed:
            statusLabel(statusText, symbol: "exclamationmark.triangle.fill", tint: .red)
        }
    }

    private func statusLabel(_ text: String, symbol: String, tint: Color) -> some View {
        Label {
            Text(text)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
        .font(DS.TextRole.supporting)
        .lineLimit(3)
    }

    private func processingText(stage: String, fraction: Double?) -> String {
        if let fraction {
            return "\(stage) \(Int((fraction * 100).rounded()))%"
        }
        return "\(stage)…"
    }

    /// Plain-text status, also used for VoiceOver.
    private var statusText: String {
        switch item.phase {
        case .importing:
            return String(localized: "Importing…")
        case .queued:
            if item.autoCreate { return String(localized: "Waiting") }
            return item.media == .video
                ? String(localized: "Needs edit")
                : String(localized: "Not created")
        case .processing(let stage, let fraction):
            return String(localized: "Creating, ") + processingText(stage: stage, fraction: fraction)
        case .ready:
            let size = item.sticker.map {
                ByteCountFormatter.string(fromByteCount: Int64($0.stickerData.count), countStyle: .file)
            }
            let parts = [item.note, size].compactMap { $0 }
            return parts.isEmpty ? String(localized: "Ready") : parts.joined(separator: " · ")
        case .failed(let message):
            return String(localized: "Failed: ") + message
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var trailingAction: some View {
        if isFailed {
            Button {
                onCreate()
            } label: {
                Text("Retry")
                    .frame(minWidth: DS.minTapTarget, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("create.row.\(index).retry")
        } else if isProcessing {
            Button {
                onCancelCreate()
            } label: {
                Text("Cancel")
                    .frame(minWidth: DS.minTapTarget, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("create.row.\(index).cancel")
        }
    }

    private var menu: some View {
        Menu {
            if canEdit {
                Button("Edit", systemImage: "slider.horizontal.3", action: onEdit)
            }
            if item.sticker != nil {
                Button("Preview", systemImage: "eye", action: onPreview)
            }
            if waitsForUser {
                Button("Create With Defaults", systemImage: "plus.circle", action: onCreate)
            }
            if isFailed {
                Button("Retry", systemImage: "arrow.clockwise", action: onCreate)
            }
            Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: DS.minTapTarget, height: DS.minTapTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Actions for \(title)"))
        .accessibilityIdentifier("create.row.\(index).menu")
    }
}

// MARK: - Thumbnail

/// Opaque 64 pt thumbnail: the finished sticker on a checkerboard, or the
/// source until it is built. Content layer, never glass.
private struct CreateThumbnail: View {
    let item: CreateQueue.Item

    @State private var image: UIImage?
    @State private var isSticker = false

    private var loadKey: String {
        "\(item.sticker?.id.uuidString ?? "-")|\(item.source?.fileName ?? "-")"
    }

    var body: some View {
        ZStack {
            CheckerboardView()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: isSticker ? .fit : .fill)
            } else {
                Image(systemName: item.media?.symbol ?? "photo")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if let media = item.media {
                Image(systemName: media.symbol)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(DS.ColorRole.mediaScrim, in: Capsule())
                    .padding(4)
            }
        }
        .task(id: loadKey) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        if let sticker = item.sticker {
            isSticker = true
            image = await StickerFactory.previewImage(from: sticker.previewData, maxPixelSize: 160)
            return
        }
        isSticker = false
        guard let source = item.source else {
            image = nil
            return
        }
        image = await CreateImageLoader.thumbnail(for: source, maxPixel: 160)
    }
}

// MARK: - Destination sheet

/// Explicit pack choice for the ready items. Nothing is preselected, packs that
/// cannot take the items are listed with the reason and cannot be picked.
struct CreateDestinationSheet: View {
    let store: PackStore
    /// The kind of the queued items; nil when unknown.
    let kind: StickerKind?
    let count: Int
    let onConfirm: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selection: UUID?
    @State private var showNewPack = false
    @State private var newPackName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        newPackName = ""
                        showNewPack = true
                    } label: {
                        Label("New Pack…", systemImage: "plus")
                            .frame(minHeight: DS.minTapTarget, alignment: .leading)
                    }
                    .accessibilityIdentifier("destination.newPack")
                }

                Section {
                    ForEach(store.packs) { pack in
                        packRow(pack)
                    }
                } header: {
                    Text("Choose a pack")
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("destination.list")
            .navigationTitle("Add to Pack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("destination.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let selection { onConfirm(selection) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(selection == nil)
                    .accessibilityIdentifier("destination.add")
                }
            }
            .alert("New Pack", isPresented: $showNewPack) {
                TextField("Name", text: $newPackName)
                Button("Cancel", role: .cancel) { }
                Button("Create") { createPack() }
            } message: {
                Text("Give the pack a name.")
            }
        }
        .haptic(.selection, trigger: selection)
    }

    private func reason(for pack: StickerPack) -> String? {
        if let kind, let packKind = pack.kind, packKind != kind {
            return packKind == .static
                ? String(localized: "Holds photos")
                : String(localized: "Holds videos and GIFs")
        }
        let room = max(0, Limits.maxStickers - pack.stickers.count)
        if count > room {
            return room == 0
                ? String(localized: "Pack is full")
                : String(localized: "Only \(room) more fit")
        }
        return nil
    }

    private func packRow(_ pack: StickerPack) -> some View {
        let blocked = reason(for: pack)
        let isSelected = selection == pack.id
        return Button {
            if blocked == nil { selection = pack.id }
        } label: {
            HStack(spacing: DS.Space.md) {
                DestinationCover(data: pack.traySourcePreview)

                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(pack.name)
                        .font(DS.TextRole.cardTitle)
                        .foregroundStyle(blocked == nil ? Color.primary : Color.secondary)
                    Text("\(pack.stickers.count) of \(Limits.maxStickers)")
                        .font(DS.TextRole.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let blocked {
                        Label(blocked, systemImage: "exclamationmark.circle")
                            .font(DS.TextRole.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(DS.ColorRole.accent)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: DS.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked != nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("destination.pack.\(pack.id.uuidString)")
    }

    private func createPack() {
        let name = newPackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let pack = store.createPack(named: name.isEmpty ? String(localized: "Untitled Pack") : name)
        selection = pack.id
    }
}

private struct DestinationCover: View {
    let data: Data?

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            CheckerboardView()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "square.stack")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.badge, style: .continuous))
        .task(id: data?.count ?? 0) {
            guard let data else {
                image = nil
                return
            }
            image = await StickerFactory.previewImage(from: data, maxPixelSize: 128)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

#Preview("Create") {
    CreateView()
}

#Preview("Create, largest type") {
    CreateView()
        .dynamicTypeSize(.accessibility5)
}
