import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Pack detail. Rename the pack, see how full it is, arrange and edit stickers,
/// and add the pack to WhatsApp from a bottom bar that is always present: the
/// prominent button when the pack is ready, otherwise the reason and an
/// "Add Stickers" menu.
///
/// One sheet at a time: preview, emojis, folder, export and share share a single
/// presentation slot, and anything that must open after a sheet (an editor, a
/// delete confirmation) waits for that sheet to close.
struct PackEditorView: View {
    let store: PackStore
    let packID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openCreateTab) private var openCreateTab

    @ScaledMetric(relativeTo: .body) private var tileMinimum: CGFloat = 96

    @State private var sheet: ActiveSheet?
    @State private var cover: Cover?
    @State private var pending: Pending?
    @State private var activeAlert: ActiveAlert?
    @State private var showingFileImporter = false

    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    @State private var selectionPulse = 0
    @State private var impactPulse = 0
    @State private var errorPulse = 0
    @State private var warningPulse = 0

    // MARK: - Routing types

    private enum ActiveSheet: Identifiable {
        case preview(UUID)
        case emojis(UUID)
        case folder
        case export
        case share(URL)

        var id: String {
            switch self {
            case .preview(let id): "preview-\(id.uuidString)"
            case .emojis(let id): "emojis-\(id.uuidString)"
            case .folder: "folder"
            case .export: "export"
            case .share: "share"
            }
        }
    }

    /// Full-screen work: editors, the sound editor and the camera.
    private enum Cover: Identifiable {
        case edit(StickerItem)
        case sound(StickerItem)
        case new(DroppedSource)
        case camera

        var id: String {
            switch self {
            case .edit(let item): "edit-\(item.id.uuidString)"
            case .sound(let item): "sound-\(item.id.uuidString)"
            case .new(let dropped): "new-\(dropped.id.uuidString)"
            case .camera: "camera"
            }
        }
    }

    /// A just-dropped source waiting for its editor.
    private struct DroppedSource: Identifiable {
        let id = UUID()
        let source: StickerSource
    }

    /// Work deferred until the current sheet has closed.
    private enum Pending {
        case edit(UUID)
        case emojis(UUID)
        case delete(UUID)
    }

    /// One alert channel so rename, delete and errors never fight over
    /// presentation and always anchor to the screen.
    private enum ActiveAlert {
        case error(String)
        case deletePack
        case deleteSticker(UUID)
    }

    // MARK: - Derived

    private var pack: StickerPack? { store.pack(with: packID) }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileMinimum), spacing: DS.Space.md)]
    }

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    // MARK: - Body

    var body: some View {
        content
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(pack?.name ?? "Pack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .stickerDrop { sources in
                handleDrop(sources)
            } onError: { message in
                presentError(message)
            }
            .sheet(item: $sheet, onDismiss: runPending) { active in
                sheetContent(for: active)
            }
            .fullScreenCover(item: $cover) { active in
                coverContent(for: active)
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image, .movie],
                allowsMultipleSelection: true
            ) { result in
                handleImported(result)
            }
            .alert(alertTitle, isPresented: alertIsPresented) {
                alertActions
            } message: {
                alertMessage
            }
            .onAppear { draftName = pack?.name ?? "" }
            .onChange(of: pack?.name) { _, newName in
                if !nameFocused { draftName = newName ?? draftName }
            }
            .onChange(of: nameFocused) { _, focused in
                if !focused { commitName() }
            }
            .haptic(.selection, trigger: selectionPulse)
            .haptic(.impact, trigger: impactPulse)
            .haptic(.error, trigger: errorPulse)
            .haptic(.warning, trigger: warningPulse)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let pack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    header(for: pack)

                    if pack.stickers.isEmpty {
                        EmptyState(
                            symbol: "photo.badge.plus",
                            title: "No Stickers Yet",
                            message: "Add at least \(Limits.minStickers) stickers to make this pack ready for WhatsApp."
                        )
                        .frame(height: 280)
                        .accessibilityIdentifier("pack.emptyState")
                    } else {
                        grid(for: pack)
                    }
                }
                .padding(.horizontal, DS.Space.lg)
                .padding(.vertical, DS.Space.md)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                bottomBar(for: pack)
                    .padding(.horizontal, DS.Space.lg)
                    .padding(.vertical, DS.Space.sm)
            }
        } else {
            EmptyState(
                symbol: "questionmark.folder",
                title: "Pack Not Found",
                message: "This pack was removed."
            ) {
                Button("Back to Packs") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("pack.notFound.back")
            }
            .accessibilityIdentifier("pack.notFound")
        }
    }

    // MARK: - Header

    private func header(for pack: StickerPack) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            TextField("Pack name", text: $draftName)
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit { commitName() }
                .frame(minHeight: DS.minTapTarget)
                .accessibilityLabel("Pack name")
                .accessibilityIdentifier("pack.nameField")

            statusRow(for: pack)

            capacity(for: pack)

            if !pack.stickers.isEmpty {
                Label("The first sticker is the pack icon.", systemImage: "info.circle")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("pack.coverHint")
            }
        }
    }

    private func statusRow(for pack: StickerPack) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.md) { statusItems(for: pack) }
            VStack(alignment: .leading, spacing: DS.Space.xs) { statusItems(for: pack) }
        }
        .font(DS.TextRole.supporting)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pack.statusRow")
    }

    @ViewBuilder
    private func statusItems(for pack: StickerPack) -> some View {
        Label(kindLabel(for: pack), systemImage: kindSymbol(for: pack))

        if pack.isMixed {
            Label("Exports as 2 packs", systemImage: "square.split.2x1")
        } else if pack.isReadyForWhatsApp {
            Label {
                Text("Ready for WhatsApp")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(DS.ColorRole.accent)
            }
        } else {
            Label(shortfallText(for: pack), systemImage: "exclamationmark.circle")
        }

        if let folder = pack.folder {
            Label(folder, systemImage: "folder")
                .lineLimit(1)
        }
    }

    private func capacity(for pack: StickerPack) -> some View {
        let count = pack.stickers.count
        let isFull = count >= Limits.maxStickers

        return VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack {
                Text("\(count) of \(Limits.maxStickers)")
                    .font(DS.TextRole.supporting.weight(.semibold))
                    .monospacedDigit()
                Spacer(minLength: DS.Space.sm)
                if isFull {
                    Label("Pack is full", systemImage: "exclamationmark.triangle.fill")
                        .font(DS.TextRole.footnote)
                        .foregroundStyle(.orange)
                }
            }

            ProgressView(value: Double(count), total: Double(Limits.maxStickers))
                .tint(isFull ? Color.orange : Color.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stickers in this pack")
        .accessibilityValue("\(count) of \(Limits.maxStickers)")
        .accessibilityIdentifier("pack.capacityBar")
    }

    /// Kind from the actual stickers: a sticker's preview is always a still, so
    /// the cover alone can't say whether the pack is animated.
    private func kindLabel(for pack: StickerPack) -> String {
        if pack.stickers.isEmpty { return "Empty" }
        if pack.isMixed { return "Mixed" }
        return pack.kind == .animated ? "Animated" : "Static"
    }

    private func kindSymbol(for pack: StickerPack) -> String {
        if pack.stickers.isEmpty { return "photo" }
        if pack.isMixed { return "square.split.2x1" }
        return pack.kind == .animated ? "play.rectangle" : "photo"
    }

    private func shortfallText(for pack: StickerPack) -> String {
        let needed = max(1, Limits.minStickers - pack.stickers.count)
        return needed == 1 ? "Add 1 more to share" : "Add \(needed) more to share"
    }

    // MARK: - Grid

    private func grid(for pack: StickerPack) -> some View {
        LazyVGrid(columns: columns, spacing: DS.Space.md) {
            ForEach(Array(pack.stickers.enumerated()), id: \.element.id) { index, item in
                StickerCell(
                    item: item,
                    index: index,
                    total: pack.stickers.count,
                    isCover: index == 0,
                    actions: actions(for: item, at: index, in: pack)
                )
                .draggable(item.id.uuidString)
                .dropDestination(for: String.self) { payloads, _ in
                    reorder(payloads: payloads, onto: item)
                }
            }
        }
        .accessibilityIdentifier("pack.grid")
    }

    private func actions(for item: StickerItem, at index: Int, in pack: StickerPack) -> StickerCellActions {
        let id = item.id
        let hasSound = item.sound != nil

        var editAction: (() -> Void)?
        if item.source != nil { editAction = { edit(id) } }

        var soundAction: (() -> Void)?
        if item.kind == .animated { soundAction = { addSound(id) } }

        var removeSoundAction: (() -> Void)?
        if hasSound { removeSoundAction = { removeSound(id) } }

        var earlierAction: (() -> Void)?
        if index > 0 { earlierAction = { move(id, by: -1) } }

        var laterAction: (() -> Void)?
        if index < pack.stickers.count - 1 { laterAction = { move(id, by: 1) } }

        var coverAction: (() -> Void)?
        if index > 0 { coverAction = { setCover(id) } }

        var duplicateAction: (() -> Void)?
        if pack.stickers.count < Limits.maxStickers { duplicateAction = { duplicate(id) } }

        return StickerCellActions(
            open: { sheet = .preview(id) },
            edit: editAction,
            emojis: { sheet = .emojis(id) },
            addSound: soundAction,
            removeSound: removeSoundAction,
            moveEarlier: earlierAction,
            moveLater: laterAction,
            setCover: coverAction,
            duplicate: duplicateAction,
            delete: { activeAlert = .deleteSticker(id) },
            soundTitle: hasSound ? "Edit Sound" : "Add Sound"
        )
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private func bottomBar(for pack: StickerPack) -> some View {
        let staticCount = pack.staticStickers.count
        let animatedCount = pack.animatedStickers.count
        let minimum = Limits.minStickers

        VStack(spacing: DS.Space.sm) {
            if pack.isReadyForWhatsApp {
                Button {
                    sheet = .export
                } label: {
                    Label("Add to WhatsApp", systemImage: "plus.message")
                        .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("pack.addToWhatsApp")
            } else if pack.isMixed && (staticCount >= minimum || animatedCount >= minimum) {
                mixedButtons(staticCount: staticCount, animatedCount: animatedCount)
            } else {
                reasonRow(for: pack)

                Menu {
                    addMenuItems
                } label: {
                    Label("Add Stickers", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("pack.addStickers")
            }
        }
    }

    @ViewBuilder
    private func mixedButtons(staticCount: Int, animatedCount: Int) -> some View {
        let minimum = Limits.minStickers
        let staticReady = staticCount >= minimum
        let animatedReady = animatedCount >= minimum

        VStack(spacing: DS.Space.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.sm) {
                    partButtons(
                        staticCount: staticCount,
                        animatedCount: animatedCount,
                        staticReady: staticReady,
                        animatedReady: animatedReady
                    )
                }
                VStack(spacing: DS.Space.sm) {
                    partButtons(
                        staticCount: staticCount,
                        animatedCount: animatedCount,
                        staticReady: staticReady,
                        animatedReady: animatedReady
                    )
                }
            }

            if !staticReady || !animatedReady {
                let short = staticReady ? animatedCount : staticCount
                let kind = staticReady ? "animated" : "static"
                Text("Add \(max(1, minimum - short)) more \(kind) to share that part.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("pack.exportReason")
            }

            Text("WhatsApp can't mix types, so this exports as two packs.")
                .font(DS.TextRole.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("pack.mixedNote")
        }
    }

    @ViewBuilder
    private func partButtons(
        staticCount: Int,
        animatedCount: Int,
        staticReady: Bool,
        animatedReady: Bool
    ) -> some View {
        if staticReady {
            Button {
                sheet = .export
            } label: {
                Text("Add Static Pack (\(staticCount))")
                    .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .accessibilityIdentifier("pack.addToWhatsApp.static")
        }

        if animatedReady {
            if staticReady {
                Button {
                    sheet = .export
                } label: {
                    Text("Add Animated Pack (\(animatedCount))")
                        .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                }
                .buttonStyle(.glass)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("pack.addToWhatsApp.animated")
            } else {
                Button {
                    sheet = .export
                } label: {
                    Text("Add Animated Pack (\(animatedCount))")
                        .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("pack.addToWhatsApp.animated")
            }
        }
    }

    private func reasonRow(for pack: StickerPack) -> some View {
        let text: String
        if pack.stickers.isEmpty {
            text = "Add \(Limits.minStickers) stickers to share this pack."
        } else if pack.isMixed {
            text = "Each type needs \(Limits.minStickers) stickers to share."
        } else {
            text = shortfallText(for: pack) + "."
        }

        return Label(text, systemImage: "info.circle")
            .font(DS.TextRole.supporting)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("pack.exportReason")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if pack != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        nameFocused = true
                    }
                    Button("Move to Folder", systemImage: "folder") {
                        sheet = .folder
                    }
                    Button("Export Pack File", systemImage: "square.and.arrow.up") {
                        exportFile()
                    }

                    Divider()

                    Button("Delete Pack", systemImage: "trash", role: .destructive) {
                        requestDeletePack()
                    }
                } label: {
                    Label("Pack Options", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("pack.optionsMenu")
            }

            ToolbarSpacer(.fixed, placement: .topBarTrailing)

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    addMenuItems
                } label: {
                    Label("Add Stickers", systemImage: "plus")
                }
                .accessibilityIdentifier("pack.addMenu")
            }
        }
    }

    @ViewBuilder
    private var addMenuItems: some View {
        if (pack?.stickers.count ?? 0) >= Limits.maxStickers {
            Button("Pack is full") {}
                .disabled(true)
        } else {
            Button("Photos or Videos", systemImage: "photo.on.rectangle") {
                openCreateTab()
            }

            if cameraAvailable {
                Button("Take Photo", systemImage: "camera") {
                    cover = .camera
                }
            }

            Button("From Files", systemImage: "folder") {
                showingFileImporter = true
            }
        }
    }

    // MARK: - Sheets and covers

    @ViewBuilder
    private func sheetContent(for active: ActiveSheet) -> some View {
        switch active {
        case .preview(let id):
            if let item = item(id) {
                StickerPreviewSheet(
                    item: item,
                    isCover: pack?.stickers.first?.id == id,
                    canDuplicate: (pack?.stickers.count ?? 0) < Limits.maxStickers,
                    onEdit: { pending = .edit(id) },
                    onEmojis: { pending = .emojis(id) },
                    onSetCover: { setCover(id) },
                    onDuplicate: { duplicate(id) },
                    onDelete: { pending = .delete(id) }
                )
            }

        case .emojis(let id):
            if let item = item(id) {
                EmojiPickerSheet(initialEmojis: item.emojis) { emojis in
                    store.setEmojis(emojis, for: id, in: packID)
                    selectionPulse += 1
                }
            }

        case .folder:
            FolderPickerSheet(currentFolder: pack?.folder, folders: store.folders) { folder in
                store.setFolder(folder, for: packID)
                selectionPulse += 1
            }

        case .export:
            ExportSheet(store: store, packID: packID) { id in
                pending = .edit(id)
            }

        case .share(let url):
            ActivityView(url: url) {
                sheet = nil
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private func coverContent(for active: Cover) -> some View {
        switch active {
        case .edit(let item):
            if let source = item.source {
                editor(for: source) { updated in
                    store.updateSticker(updated, in: packID)
                }
            }

        case .sound(let item):
            SoundEditorView(source: soundSource(for: item)) { clip in
                store.setSound(clip, for: item.id, in: packID)
            }

        case .new(let dropped):
            editor(for: dropped.source) { sticker in
                addDropped(sticker)
            }

        case .camera:
            CameraPicker { image in
                cover = nil
                enqueueCapture(image)
            } onCancel: {
                cover = nil
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func editor(for source: StickerSource, onDone: @escaping (StickerItem) -> Void) -> some View {
        switch source {
        case .image:
            StickerEditorView(source: source, onDone: onDone)
        case .gif:
            GIFTrimView(source: source, onDone: onDone)
        case .video:
            VideoTrimView(source: source, onDone: onDone)
        }
    }

    private func soundSource(for item: StickerItem) -> SoundEditSource {
        if let clip = item.sound {
            return .attached(clip, animated: item.stickerData, animationDuration: 0)
        }
        if let source = item.source, case .video = source {
            return .video(
                url: StickerSourceStore.url(for: source),
                range: 0...Limits.maxAnimationDuration,
                animated: item.stickerData,
                animationDuration: 0
            )
        }
        return .animated(animated: item.stickerData, animationDuration: 0)
    }

    private func item(_ id: UUID) -> StickerItem? {
        pack?.stickers.first { $0.id == id }
    }

    /// Runs deferred work once the sheet that asked for it has closed.
    private func runPending() {
        guard let action = pending else { return }
        pending = nil

        Task { @MainActor in
            switch action {
            case .edit(let id):
                edit(id)
            case .emojis(let id):
                sheet = .emojis(id)
            case .delete(let id):
                activeAlert = .deleteSticker(id)
            }
        }
    }

    // MARK: - Sticker actions

    private func edit(_ id: UUID) {
        guard let item = item(id), item.source != nil else { return }
        cover = .edit(item)
    }

    private func addSound(_ id: UUID) {
        guard let item = item(id), item.kind == .animated else { return }
        cover = .sound(item)
    }

    private func removeSound(_ id: UUID) {
        store.setSound(nil, for: id, in: packID)
        selectionPulse += 1
    }

    private func setCover(_ id: UUID) {
        store.setCover(id, in: packID)
        selectionPulse += 1
    }

    private func duplicate(_ id: UUID) {
        store.duplicateSticker(id, in: packID)
        selectionPulse += 1
    }

    /// Moves one sticker a single position. The destination offset follows
    /// `Array.move`: moving later means "before the element after the next one".
    private func move(_ id: UUID, by step: Int) {
        guard let pack,
              let from = pack.stickers.firstIndex(where: { $0.id == id }) else { return }
        let target = from + step
        guard target >= 0, target < pack.stickers.count else { return }

        let destination = step > 0 ? from + 2 : from - 1
        store.moveStickers(in: packID, fromOffsets: IndexSet(integer: from), toOffset: destination)
        impactPulse += 1
        AccessibilityNotification.Announcement("Moved to position \(target + 1)").post()
    }

    private func reorder(payloads: [String], onto target: StickerItem) -> Bool {
        guard let pack,
              let first = payloads.first,
              let draggedID = UUID(uuidString: first),
              let from = pack.stickers.firstIndex(where: { $0.id == draggedID }),
              let to = pack.stickers.firstIndex(where: { $0.id == target.id }),
              from != to else { return false }

        let destination = from < to ? to + 1 : to
        store.moveStickers(in: packID, fromOffsets: IndexSet(integer: from), toOffset: destination)
        impactPulse += 1
        return true
    }

    // MARK: - Adding stickers

    /// A drop adds to this pack. Capacity and the single-kind rule are checked up
    /// front so the user gets a clear message instead of a half-open editor.
    private func handleDrop(_ sources: [StickerSource]) {
        guard let pack, let source = sources.first else { return }

        // Only the first dropped item is handled; discard the rest cleanly.
        for extra in sources.dropFirst() { StickerSourceStore.delete(extra) }

        guard pack.stickers.count < Limits.maxStickers else {
            StickerSourceStore.delete(source)
            presentError("This pack is full. It holds at most \(Limits.maxStickers) stickers.")
            warningPulse += 1
            return
        }

        cover = .new(DroppedSource(source: source))
    }

    private func addDropped(_ sticker: StickerItem) {
        do {
            try store.add(sticker, to: packID)
            selectionPulse += 1
        } catch {
            presentError(error.localizedDescription)
        }
    }

    /// Files picked from the Files app go to the Create queue, which owns
    /// editing and choosing the destination pack.
    private func handleImported(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            presentError(error.localizedDescription)
        case .success(let urls):
            let manager = FileManager.default
            let folder = manager.temporaryDirectory
                .appendingPathComponent("PackAdd-\(UUID().uuidString)", isDirectory: true)
            var staged: [URL] = []

            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                presentError(error.localizedDescription)
                return
            }

            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let target = folder.appendingPathComponent(url.lastPathComponent)
                if (try? manager.copyItem(at: url, to: target)) != nil {
                    staged.append(target)
                }
            }

            guard !staged.isEmpty else {
                presentError("Those files couldn't be read.")
                return
            }
            IncomingMedia.shared.enqueue(urls: staged)
        }
    }

    private func enqueueCapture(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            presentError("The photo couldn't be saved.")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Camera-\(UUID().uuidString).jpg")
        do {
            try data.write(to: url, options: .atomic)
            IncomingMedia.shared.enqueue(urls: [url])
        } catch {
            presentError(error.localizedDescription)
        }
    }

    // MARK: - Alerts

    private var alertIsPresented: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { if !$0 { activeAlert = nil } }
        )
    }

    private var alertTitle: String {
        switch activeAlert {
        case .error: "Couldn't Finish"
        case .deletePack: "Delete \(pack?.name ?? "Pack")?"
        case .deleteSticker: "Delete This Sticker?"
        case nil: ""
        }
    }

    @ViewBuilder
    private var alertActions: some View {
        switch activeAlert {
        case .error:
            Button("OK", role: .cancel) {}
        case .deletePack:
            Button("Delete", role: .destructive) { deletePack() }
            Button("Cancel", role: .cancel) {}
        case .deleteSticker(let id):
            Button("Delete", role: .destructive) {
                store.removeSticker(id, from: packID)
            }
            Button("Cancel", role: .cancel) {}
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var alertMessage: some View {
        switch activeAlert {
        case .error(let message):
            Text(message)
        case .deletePack:
            let count = pack?.stickers.count ?? 0
            Text("This removes the pack and its \(count) stickers. You can't undo this.")
        case .deleteSticker:
            Text("This removes the sticker from the pack. You can't undo this.")
        case nil:
            EmptyView()
        }
    }

    private func presentError(_ message: String) {
        activeAlert = .error(message)
        errorPulse += 1
    }

    // MARK: - Pack actions

    private func commitName() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pack else { return }
        guard !trimmed.isEmpty else {
            draftName = pack.name
            return
        }
        if trimmed != pack.name {
            store.rename(packID, to: trimmed)
        }
        draftName = trimmed
    }

    /// Empty packs go without a prompt; a pack with stickers asks first.
    private func requestDeletePack() {
        if (pack?.stickers.isEmpty ?? true) {
            deletePack()
        } else {
            activeAlert = .deletePack
        }
    }

    private func deletePack() {
        store.removePack(packID)
        dismiss()
    }

    /// Writes a `.stickreatepack` and opens the share sheet. This is the backup
    /// and transfer path; the WhatsApp import is the primary action.
    private func exportFile() {
        guard let pack else { return }
        Task { @MainActor in
            do {
                // ZIP build and disk write happen off the main actor.
                let url = try await Task.detached(priority: .userInitiated) {
                    try PackArchive.writeTemporaryFile(pack)
                }.value
                sheet = .share(url)
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }
}

// MARK: - Previews

@MainActor
private func editorPreviewStore() -> (PackStore, UUID) {
    let store = PackStore()
    let pack = store.createPack(named: "Cats")
    return (store, pack.id)
}

/// A pack with a long name and enough stickers to be ready for WhatsApp.
@MainActor
private func exportablePreviewStore() -> (PackStore, UUID) {
    let store = PackStore()
    let stickers = (0..<4).map { _ in
        StickerItem(kind: .static, stickerData: Data(), previewData: Data())
    }
    let pack = StickerPack(name: "Weekend Trip Photos", stickers: stickers)
    _ = store.importPack(pack)
    return (store, pack.id)
}

@MainActor
private func mixedPreviewStore() -> (PackStore, UUID) {
    let store = PackStore()
    let stickers = (0..<3).map { _ in
        StickerItem(kind: .static, stickerData: Data(), previewData: Data())
    } + (0..<3).map { _ in
        StickerItem(kind: .animated, stickerData: Data(), previewData: Data())
    }
    let pack = StickerPack(name: "Mixed", stickers: stickers)
    _ = store.importPack(pack)
    return (store, pack.id)
}

#Preview("Ready") {
    let (store, id) = exportablePreviewStore()
    NavigationStack {
        PackEditorView(store: store, packID: id)
    }
}

#Preview("Mixed") {
    let (store, id) = mixedPreviewStore()
    NavigationStack {
        PackEditorView(store: store, packID: id)
    }
}

#Preview("Empty, dark") {
    let (store, id) = editorPreviewStore()
    NavigationStack {
        PackEditorView(store: store, packID: id)
    }
    .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    let (store, id) = exportablePreviewStore()
    NavigationStack {
        PackEditorView(store: store, packID: id)
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Pack not found") {
    NavigationStack {
        PackEditorView(store: PackStore(), packID: UUID())
    }
}
