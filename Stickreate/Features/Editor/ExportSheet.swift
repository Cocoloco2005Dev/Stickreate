import SwiftUI
import UIKit

/// Add to WhatsApp. Shows what will be sent (a validation checklist, kind, total
/// size and every sticker), then hands the pack to WhatsApp from one prominent
/// bottom button. WhatsApp can't import a pack that mixes static and animated
/// stickers, so a mixed pack is split into two labelled parts with a button each.
///
/// Reads the pack live from the store by id, so it never shows a stale snapshot.
/// Callers present it as a sheet; it asks for the large detent and a grabber.
struct ExportSheet: View {
    let store: PackStore
    let packID: UUID
    /// Offered next to a failing check so the user can jump to the sticker. The
    /// sheet dismisses itself first. Nil hides the fix button.
    var onReedit: ((UUID) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable {
        case idle
        case opening(PartID)
        case sent(PartID)
        case failed(PartID, String)
    }

    private enum PartID: String, Hashable {
        case whole
        case staticPart
        case animatedPart
    }

    private enum FileState {
        case idle
        case building
        case ready(URL)
        case failed
    }

    @State private var phase: Phase = .idle
    @State private var fileState: FileState = .idle
    @State private var checks: [ExportCheck]?
    @State private var previewItem: StickerItem?
    @State private var successPulse = 0
    @State private var errorPulse = 0

    private var pack: StickerPack? { store.pack(with: packID) }

    // MARK: - Parts

    /// One thing WhatsApp can import: the whole pack, or one kind of a mixed pack.
    private struct Part: Identifiable {
        let id: PartID
        let kind: StickerKind
        let stickers: [StickerItem]
        let title: String
        let identifier: String
        let exportName: String

        var isShareable: Bool {
            stickers.count >= Limits.minStickers && stickers.count <= Limits.maxStickers
        }
    }

    private func makeParts(for pack: StickerPack) -> [Part] {
        if pack.isMixed {
            return [
                Part(
                    id: .staticPart,
                    kind: .static,
                    stickers: pack.staticStickers,
                    title: "Static Pack",
                    identifier: pack.id.uuidString + "-static",
                    exportName: pack.name + " Static"
                ),
                Part(
                    id: .animatedPart,
                    kind: .animated,
                    stickers: pack.animatedStickers,
                    title: "Animated Pack",
                    identifier: pack.id.uuidString + "-animated",
                    exportName: pack.name + " Animated"
                )
            ]
        }
        return [
            Part(
                id: .whole,
                kind: pack.kind ?? .static,
                stickers: pack.stickers,
                title: pack.name,
                identifier: pack.id.uuidString,
                exportName: pack.name
            )
        ]
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if let pack {
                    if pack.stickers.isEmpty {
                        EmptyState(
                            symbol: "photo.badge.plus",
                            title: "No Stickers to Add",
                            message: "Add stickers to this pack, then come back to add it to WhatsApp."
                        )
                        .accessibilityIdentifier("export.emptyState")
                    } else {
                        content(for: pack)
                    }
                } else {
                    EmptyState(
                        symbol: "questionmark.folder",
                        title: "Pack Not Found",
                        message: "This pack was removed."
                    )
                }
            }
            .navigationTitle("Add to WhatsApp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("export.done")
                }
            }
            .navigationDestination(item: $previewItem) { item in
                ExportTilePreview(item: item, number: tileNumber(of: item))
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .haptic(.success, trigger: successPulse)
        .haptic(.error, trigger: errorPulse)
        .accessibilityIdentifier("export.sheet")
    }

    private func tileNumber(of item: StickerItem) -> Int {
        (pack?.stickers.firstIndex(where: { $0.id == item.id }) ?? 0) + 1
    }

    // MARK: - Content

    private func content(for pack: StickerPack) -> some View {
        let parts = makeParts(for: pack)

        return ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xxl) {
                header(pack)
                checklist
                errorRow
                ForEach(parts) { part in
                    partSection(part, isSplit: parts.count > 1, in: pack)
                }
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.lg)
        }
        .safeAreaBar(edge: .bottom) {
            bottomBar(for: pack, parts: parts)
                .padding(.horizontal, DS.Space.lg)
                .padding(.vertical, DS.Space.sm)
        }
        .task(id: signature(of: pack)) {
            let snapshot = pack
            checks = await Task.detached(priority: .userInitiated) {
                ExportChecks.evaluate(snapshot)
            }.value
        }
    }

    private func signature(of pack: StickerPack) -> [String] {
        pack.stickers.map { "\($0.id.uuidString)-\($0.stickerData.count)-\($0.previewData.count)" }
    }

    // MARK: - Header

    private func header(_ pack: StickerPack) -> some View {
        let total = pack.stickers.reduce(0) { $0 + $1.stickerData.count }

        return VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text(pack.name)
                .font(DS.TextRole.screen)
                .lineLimit(2)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.sm) { chips(pack, total: total) }
                VStack(alignment: .leading, spacing: DS.Space.sm) { chips(pack, total: total) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("export.header")
    }

    @ViewBuilder
    private func chips(_ pack: StickerPack, total: Int) -> some View {
        chip(kindText(pack), symbol: kindSymbol(pack))
        chip("\(pack.stickers.count) stickers", symbol: "square.grid.2x2")
        chip(
            ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file),
            symbol: "internaldrive"
        )
    }

    private func chip(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(DS.TextRole.footnote)
            .monospacedDigit()
            .padding(.horizontal, DS.Space.md)
            .padding(.vertical, DS.Space.xs)
            .background(DS.ColorRole.contentSurface, in: Capsule())
    }

    private func kindText(_ pack: StickerPack) -> String {
        if pack.isMixed { return "Mixed" }
        return pack.kind == .animated ? "Animated" : "Static"
    }

    private func kindSymbol(_ pack: StickerPack) -> String {
        if pack.isMixed { return "square.split.2x1" }
        return pack.kind == .animated ? "play.rectangle" : "photo"
    }

    // MARK: - Checklist

    @ViewBuilder
    private var checklist: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            if let checks {
                ForEach(checks) { check in
                    checkRow(check)
                }
            } else {
                Label("Checking the pack", systemImage: "hourglass")
                    .font(DS.TextRole.supporting)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.lg)
        .background(
            DS.ColorRole.contentSurface,
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.checklist")
    }

    private func checkRow(_ check: ExportCheck) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label {
                Text(check.text)
                    .font(DS.TextRole.supporting)
            } icon: {
                Image(systemName: check.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(check.isOK ? Color.accentColor : Color.red)
            }
            .accessibilityLabel(check.isOK ? "Passed: \(check.text)" : "Failed: \(check.text)")

            if !check.isOK, let fixID = check.fixStickerID, let fixTitle = check.fixTitle, let onReedit {
                Button(fixTitle) {
                    dismiss()
                    onReedit(fixID)
                }
                .font(DS.TextRole.supporting)
                .frame(minHeight: DS.minTapTarget, alignment: .leading)
                .accessibilityIdentifier("export.check.\(check.id).fix")
            }
        }
        .accessibilityIdentifier("export.check.\(check.id)")
    }

    // MARK: - Parts and grid

    @ViewBuilder
    private func partSection(_ part: Part, isSplit: Bool, in pack: StickerPack) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            if isSplit {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text("\(part.title) (\(part.stickers.count))")
                        .font(DS.TextRole.section)
                    if !part.isShareable {
                        let missing = max(1, Limits.minStickers - part.stickers.count)
                        Label(
                            "Add \(missing) more to share this part",
                            systemImage: "exclamationmark.circle"
                        )
                        .font(DS.TextRole.supporting)
                        .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 88), spacing: DS.Space.sm)],
                spacing: DS.Space.sm
            ) {
                ForEach(Array(part.stickers.enumerated()), id: \.element.id) { index, item in
                    tile(item, number: index + 1, count: part.stickers.count)
                }
            }
            .accessibilityIdentifier(part.id == .whole ? "export.grid" : "export.grid.\(part.id.rawValue)")
        }
    }

    private func tile(_ item: StickerItem, number: Int, count: Int) -> some View {
        Button {
            previewItem = item
        } label: {
            RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous)
                .fill(DS.ColorRole.contentSurface)
                .aspectRatio(1, contentMode: .fit)
                .overlay { CheckerboardView(cell: 8) }
                .overlay {
                    StickerThumbnail(id: item.id, data: item.previewData)
                        .padding(DS.Space.xs)
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.kind == .animated {
                        Image(systemName: "play.fill")
                            .font(DS.TextRole.badge)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(DS.ColorRole.mediaScrim, in: Circle())
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .padding(DS.Space.xs)
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "Sticker \(number) of \(count)\(item.kind == .animated ? ", animated" : "")"
        )
        .accessibilityHint("Opens a large preview")
    }

    // MARK: - Error row

    @ViewBuilder
    private var errorRow: some View {
        if case .failed(let part, let message) = phase {
            VStack(alignment: .leading, spacing: DS.Space.md) {
                Label {
                    Text("Couldn't add the pack. \(message)")
                        .font(DS.TextRole.supporting)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .accessibilityIdentifier("export.error")

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.md) { fallbackButtons(part) }
                    VStack(alignment: .leading, spacing: DS.Space.sm) { fallbackButtons(part) }
                }
            }
            .padding(DS.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DS.ColorRole.contentSurface,
                in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
            )
        }
    }

    @ViewBuilder
    private func fallbackButtons(_ part: PartID) -> some View {
        Button("Try Again", systemImage: "arrow.clockwise") {
            retry(part)
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier("export.retry")

        switch fileState {
        case .ready(let url):
            ShareLink(item: url) {
                Label("Share Pack File", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("export.fileFallback")
        case .building:
            HStack(spacing: DS.Space.sm) {
                ProgressView()
                Text("Preparing file")
                    .font(DS.TextRole.supporting)
            }
            .accessibilityElement(children: .combine)
        case .idle, .failed:
            Button("Save as File Instead", systemImage: "doc.badge.arrow.up") {
                buildFile()
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("export.fileFallback")
        }
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private func bottomBar(for pack: StickerPack, parts: [Part]) -> some View {
        VStack(spacing: DS.Space.sm) {
            statusLine

            if pack.isMixed {
                Text("WhatsApp can't mix types, so this exports as two packs.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("export.mixedNote")
            }

            let ready = parts.filter(\.isShareable)
            if ready.isEmpty {
                Text(pack.isMixed ? "Each part needs 3 stickers to share." : "Add \(max(1, Limits.minStickers - pack.stickers.count)) more to share.")
                    .font(DS.TextRole.supporting)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                ForEach(Array(ready.enumerated()), id: \.element.id) { index, part in
                    addButton(
                        part,
                        in: pack,
                        isSplit: pack.isMixed,
                        isProminent: index == 0
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch phase {
        case .opening:
            HStack(spacing: DS.Space.sm) {
                ProgressView()
                Text("Opening WhatsApp…")
                    .font(DS.TextRole.supporting)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("export.progress")
        case .sent:
            SuccessLabel(title: "Sent to WhatsApp. Confirm there.")
                .accessibilityIdentifier("export.success")
        case .idle, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func addButton(_ part: Part, in pack: StickerPack, isSplit: Bool, isProminent: Bool) -> some View {
        let isBusy: Bool = {
            if case .opening = phase { return true }
            return false
        }()
        let title = isSplit
            ? "Add \(part.title) (\(part.stickers.count))"
            : "Add to WhatsApp"
        let identifier: String = {
            switch part.id {
            case .whole: "export.add"
            case .staticPart: "export.add.static"
            case .animatedPart: "export.add.animated"
            }
        }()

        if isProminent {
            Button {
                add(part, in: pack)
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .disabled(isBusy)
            .accessibilityIdentifier(identifier)
        } else {
            Button {
                add(part, in: pack)
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
            }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
            .disabled(isBusy)
            .accessibilityIdentifier(identifier)
        }
    }

    // MARK: - Actions

    @MainActor
    private func add(_ part: Part, in pack: StickerPack) {
        if case .opening = phase { return }

        // The whole pack goes through `pack.isReadyForWhatsApp`; a split part
        // has already been checked by `isShareable`.
        if part.id == .whole, !pack.isReadyForWhatsApp {
            fail(part.id, message: "The pack isn't ready yet.")
            return
        }

        do {
            try WhatsAppExporter.export(
                stickers: part.stickers,
                kind: part.kind,
                name: part.exportName,
                publisher: pack.publisher,
                identifier: part.identifier
            )
        } catch {
            fail(part.id, message: error.localizedDescription)
            return
        }

        withAnimation(reduceMotion ? nil : DS.Motion.quick) { phase = .opening(part.id) }
        let id = part.id

        // The exporter writes the pasteboard, waits, then opens WhatsApp on its
        // own. It can't report back, so the progress state is a short hold.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard case .opening(let current) = phase, current == id else { return }
            withAnimation(reduceMotion ? nil : DS.Motion.quick) { phase = .sent(id) }
            successPulse += 1
            AccessibilityNotification.Announcement("Sent to WhatsApp. Confirm there.").post()
        }
    }

    @MainActor
    private func retry(_ part: PartID) {
        guard let pack,
              let match = makeParts(for: pack).first(where: { $0.id == part }) else { return }
        add(match, in: pack)
    }

    @MainActor
    private func fail(_ part: PartID, message: String) {
        withAnimation(reduceMotion ? nil : DS.Motion.quick) { phase = .failed(part, message) }
        errorPulse += 1
        AccessibilityNotification.Announcement("Couldn't add the pack. \(message)").post()
    }

    @MainActor
    private func buildFile() {
        guard let pack else { return }
        fileState = .building
        Task { @MainActor in
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try PackArchive.writeTemporaryFile(pack)
                }.value
                fileState = .ready(url)
            } catch {
                fileState = .failed
                fail(.whole, message: error.localizedDescription)
            }
        }
    }
}

// MARK: - Validation checklist

private struct ExportCheck: Identifiable, Sendable {
    let id: Int
    let isOK: Bool
    let text: String
    var fixStickerID: UUID? = nil
    var fixTitle: String? = nil
}

private enum ExportChecks {
    /// Cheap container checks that mirror what `WhatsAppExporter` enforces, so
    /// the user sees every problem before tapping Add.
    nonisolated static func evaluate(_ pack: StickerPack) -> [ExportCheck] {
        var result: [ExportCheck] = []

        // 1. Count.
        let countOK: Bool
        let countText: String
        if pack.isMixed {
            let parts = [pack.staticStickers.count, pack.animatedStickers.count]
            countOK = parts.allSatisfy { $0 >= Limits.minStickers && $0 <= Limits.maxStickers }
            countText = countOK
                ? "Each part has \(Limits.minStickers) to \(Limits.maxStickers) stickers"
                : "Each part needs \(Limits.minStickers) to \(Limits.maxStickers) stickers"
        } else {
            let count = pack.stickers.count
            countOK = count >= Limits.minStickers && count <= Limits.maxStickers
            countText = countOK
                ? "\(Limits.minStickers) to \(Limits.maxStickers) stickers"
                : "Needs \(Limits.minStickers) to \(Limits.maxStickers) stickers, has \(count)"
        }
        result.append(ExportCheck(id: 0, isOK: countOK, text: countText))

        // 2. Canvas size.
        var badSize: (Int, StickerItem)?
        for (index, sticker) in pack.stickers.enumerated() {
            let size = WebPFormat.dimensions(sticker.stickerData)
            if size?.width != Limits.canvas || size?.height != Limits.canvas {
                badSize = (index, sticker)
                break
            }
        }
        if let (index, sticker) = badSize {
            result.append(
                ExportCheck(
                    id: 1,
                    isOK: false,
                    text: "Sticker \(index + 1) isn't \(Limits.canvas) x \(Limits.canvas)",
                    fixStickerID: sticker.id,
                    fixTitle: "Re-edit Sticker \(index + 1)"
                )
            )
        } else {
            result.append(ExportCheck(id: 1, isOK: true, text: "All \(Limits.canvas) x \(Limits.canvas)"))
        }

        // 3. Byte budget per kind.
        var tooLarge: (Int, StickerItem, Int)?
        for (index, sticker) in pack.stickers.enumerated() {
            let limit = sticker.kind == .animated ? Limits.maxAnimatedBytes : Limits.maxStaticBytes
            if sticker.stickerData.count > limit {
                tooLarge = (index, sticker, limit)
                break
            }
        }
        if let (index, sticker, limit) = tooLarge {
            result.append(
                ExportCheck(
                    id: 2,
                    isOK: false,
                    text: "Sticker \(index + 1) is over \(limit / 1024) KB",
                    fixStickerID: sticker.id,
                    fixTitle: "Re-edit Sticker \(index + 1)"
                )
            )
        } else {
            result.append(ExportCheck(id: 2, isOK: true, text: "Within size limits"))
        }

        // 4. Tray icon source.
        let iconOK = pack.traySourcePreview.flatMap { WebPFormat.pixelSize($0) } != nil
        result.append(
            ExportCheck(
                id: 3,
                isOK: iconOK,
                text: iconOK ? "Pack icon ready" : "The first sticker has no usable preview for the pack icon"
            )
        )

        return result
    }
}

// MARK: - Tile preview

/// Large look at one sticker, pushed inside the export sheet's own stack so no
/// second sheet is ever stacked on the first.
private struct ExportTilePreview: View {
    let item: StickerItem
    let number: Int

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.lg) {
                ZStack {
                    CheckerboardView(cell: 12)
                    StickerThumbnail(id: item.id, data: item.previewData, maxPixelSize: 512)
                        .padding(DS.Space.md)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 360)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous))
                .accessibilityLabel("Sticker \(number) preview")

                if item.kind == .animated {
                    Label("Shows the first frame of the animation", systemImage: "play.rectangle")
                        .font(DS.TextRole.footnote)
                        .foregroundStyle(.secondary)
                }

                if !item.emojis.isEmpty {
                    Text(item.emojis.joined(separator: " "))
                        .font(.title2)
                        .accessibilityLabel("Emojis \(item.emojis.joined(separator: " "))")
                }
            }
            .padding(DS.Space.xl)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Sticker \(number)")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("export.tilePreview")
    }
}

// MARK: - Previews

@MainActor
private func exportPreviewStore(mixed: Bool = false) -> (PackStore, UUID) {
    let store = PackStore()
    var stickers = (0..<6).map { _ in
        StickerItem(kind: .static, stickerData: Data(), previewData: Data())
    }
    if mixed {
        stickers += (0..<3).map { _ in
            StickerItem(kind: .animated, stickerData: Data(), previewData: Data())
        }
    }
    let pack = StickerPack(name: "Cats", stickers: stickers)
    _ = store.importPack(pack)
    return (store, pack.id)
}

#Preview("Light") {
    let (store, id) = exportPreviewStore()
    ExportSheet(store: store, packID: id)
}

#Preview("Mixed") {
    let (store, id) = exportPreviewStore(mixed: true)
    ExportSheet(store: store, packID: id)
}

#Preview("Dark") {
    let (store, id) = exportPreviewStore()
    ExportSheet(store: store, packID: id)
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    let (store, id) = exportPreviewStore()
    ExportSheet(store: store, packID: id)
        .dynamicTypeSize(.accessibility5)
}
