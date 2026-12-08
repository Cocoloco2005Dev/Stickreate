import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Pack library (Packs tab root). One header, one grid. Cards are opaque
/// content; Liquid Glass lives in the system navigation bar and tab bar.
struct LibraryView: View {
    /// Shared with `RootView` so incoming media and the library see one store.
    @State private var store = PackStore.shared
    @State private var feedback = ImportFeedback.shared

    @State private var path: [UUID] = []
    @State private var searchText = ""
    @State private var folderFilter: FolderFilter = .all
    @State private var sort: PackSort = .recent
    @State private var showingImporter = false

    @State private var activeAlert: ActiveAlert?
    @State private var renameName = ""
    @State private var folderTarget: StickerPack?
    @State private var exportTarget: StickerPack?
    @State private var shareItem: ShareItem?

    @Namespace private var zoomNamespace
    @ScaledMetric(relativeTo: .body) private var cardMinimumWidth: CGFloat = 156

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openCreateTab) private var openCreateTab

    private enum FolderFilter: Hashable {
        case all
        case noFolder
        case folder(String)
    }

    private enum PackSort: String, CaseIterable, Identifiable {
        case recent
        case name
        case size

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recent: String(localized: "Recent")
            case .name: String(localized: "Name")
            case .size: String(localized: "Size")
            }
        }
    }

    private struct FolderGroup: Identifiable {
        let title: String
        let packs: [StickerPack]
        var id: String { title }
    }

    private struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    /// One alert channel so manage actions and errors never fight.
    private enum ActiveAlert {
        case error(String)
        case notReady(String)
        case rename(StickerPack)
        case deletePack(StickerPack)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack(path: $path) {
            content
                .background(DS.ColorRole.canvasBackground)
                .navigationTitle("Packs")
                .navigationSubtitle(summaryText)
                .navigationDestination(for: UUID.self) { id in
                    destination(for: id)
                }
                .searchable(text: $searchText, prompt: "Search packs")
                .searchToolbarBehavior(.minimize)
                .toolbar { toolbarContent }
                .fileImporter(
                    isPresented: $showingImporter,
                    allowedContentTypes: [.item],
                    allowsMultipleSelection: true
                ) { result in
                    handleImporter(result)
                }
                .sheet(item: $folderTarget) { pack in
                    FolderPickerSheet(currentFolder: pack.folder, folders: store.folders) { folder in
                        store.setFolder(folder, for: pack.id)
                    }
                }
                .sheet(item: $exportTarget) { pack in
                    ExportSheet(store: store, packID: pack.id)
                }
                .sheet(item: $shareItem) { item in
                    ActivityView(url: item.url) { shareItem = nil }
                }
                .alert(alertTitle, isPresented: alertIsPresented) {
                    alertActions
                } message: {
                    alertMessage
                }
                .haptic(.success, trigger: feedback.successPulse)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.packs.isEmpty {
            VStack(spacing: 0) {
                importRow
                emptyState
            }
        } else if filteredPacks.isEmpty {
            VStack(spacing: 0) {
                importRow
                noResultsState
            }
        } else {
            grid
        }
    }

    @ViewBuilder
    private func destination(for id: UUID) -> some View {
        if reduceMotion {
            PackEditorView(store: store, packID: id)
        } else {
            PackEditorView(store: store, packID: id)
                .navigationTransition(.zoom(sourceID: id, in: zoomNamespace))
        }
    }

    // MARK: - Summary

    private var summaryText: String {
        let packCount = store.packs.count
        let stickerCount = store.packs.reduce(0) { $0 + $1.stickers.count }
        let packs = packCount == 1 ? String(localized: "1 pack") : String(localized: "\(packCount) packs")
        let stickers = stickerCount == 1 ? String(localized: "1 sticker") : String(localized: "\(stickerCount) stickers")
        return "\(packs) · \(stickers)"
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Folder", selection: $folderFilter) {
                    Text("All Folders").tag(FolderFilter.all)
                    Text("No Folder").tag(FolderFilter.noFolder)
                    ForEach(store.folders, id: \.self) { folder in
                        Text(folder).tag(FolderFilter.folder(folder))
                    }
                }

                Picker("Sort", selection: $sort) {
                    ForEach(PackSort.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                Label(
                    "Sort and Filter",
                    systemImage: isFilterActive
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease"
                )
            }
            .accessibilityLabel("Sort and Filter")
            .accessibilityValue(isFilterActive ? Text("Filter on") : Text("Filter off"))
            .accessibilityIdentifier(AccessibilityID.Library.filterMenu)
        }

        ToolbarSpacer(.fixed, placement: .topBarTrailing)

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("New Pack", systemImage: "plus.square.on.square") {
                    createPack()
                }
                .accessibilityIdentifier(AccessibilityID.Library.newPack)

                Button("Import Pack File…", systemImage: "square.and.arrow.down") {
                    showingImporter = true
                }
                .accessibilityIdentifier(AccessibilityID.Library.importFile)

                Button("Import Photos or Video…", systemImage: "photo.on.rectangle") {
                    openCreateTab()
                }
                .accessibilityIdentifier(AccessibilityID.Library.importMedia)
            } label: {
                Label("New", systemImage: "plus")
            }
            .accessibilityLabel("New")
            .accessibilityIdentifier(AccessibilityID.Library.newMenu)
        }
    }

    private var isFilterActive: Bool {
        folderFilter != .all
    }

    // MARK: - Inline import row

    @ViewBuilder
    private var importRow: some View {
        if let activity = feedback.activity {
            HStack(spacing: DS.Space.md) {
                ProgressView()
                Text(activity)
                    .font(DS.TextRole.supporting)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(DS.Space.lg)
            .background(
                DS.ColorRole.cardSurface,
                in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
            )
            .padding(.horizontal, DS.Space.lg)
            .padding(.top, DS.Space.sm)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(activity)
            .accessibilityIdentifier(AccessibilityID.Library.importRow)
        }
    }

    // MARK: - Empty states

    private var emptyState: some View {
        EmptyState(
            symbol: "square.stack",
            title: "No Sticker Packs",
            message: "A pack holds 3 to 30 stickers you can add to WhatsApp.",
            identifier: AccessibilityID.Library.emptyState
        ) {
            Button("New Pack", systemImage: "plus") {
                createPack()
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier(AccessibilityID.Library.emptyStatePrimary)

            Button("Import Pack File…", systemImage: "square.and.arrow.down") {
                showingImporter = true
            }
            .accessibilityIdentifier(AccessibilityID.Library.emptyStateImport)
        }
    }

    @ViewBuilder
    private var noResultsState: some View {
        if !trimmedQuery.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            EmptyState(
                symbol: "folder",
                title: "No Packs in This Folder",
                message: "Packs you move here will show up in this folder.",
                identifier: AccessibilityID.Library.filteredEmptyState
            ) {
                Button("Show All Packs") {
                    folderFilter = .all
                }
                .buttonStyle(.glassProminent)
            }
        }
    }

    // MARK: - Grid

    private var grid: some View {
        let columns = [GridItem(.adaptive(minimum: cardMinimumWidth), spacing: DS.Space.lg)]
        return ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                importRow

                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: DS.Space.md) {
                        if showsFolderHeaders {
                            HStack(spacing: DS.Space.sm) {
                                Text(group.title)
                                    .font(DS.TextRole.cardTitle)
                                    .foregroundStyle(.secondary)

                                Spacer(minLength: 0)

                                Text("\(group.packs.count)")
                                    .font(DS.TextRole.footnote.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(group.title), \(group.packs.count) packs")
                            .accessibilityAddTraits(.isHeader)
                        }

                        LazyVGrid(columns: columns, spacing: DS.Space.lg) {
                            ForEach(group.packs) { pack in
                                PackCard(
                                    pack: pack,
                                    zoomNamespace: zoomNamespace,
                                    onAddToWhatsApp: { addToWhatsApp(pack) }
                                )
                                .contextMenu {
                                    packMenu(for: pack)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, DS.Space.sm)
        }
        .contentMargins(.horizontal, DS.Space.lg, for: .scrollContent)
        .accessibilityIdentifier(AccessibilityID.Library.list)
        .transientBanner(bannerBinding, identifier: AccessibilityID.Library.banner)
    }

    private var bannerBinding: Binding<String?> {
        Binding(
            get: { feedback.banner },
            set: { feedback.banner = $0 }
        )
    }

    // MARK: - Filtering and grouping

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPacks: [StickerPack] {
        var result = store.packs

        switch folderFilter {
        case .all:
            break
        case .noFolder:
            result = result.filter { $0.folder == nil }
        case .folder(let name):
            result = result.filter { $0.folder == name }
        }

        if !trimmedQuery.isEmpty {
            result = result.filter {
                $0.name.range(of: trimmedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }

        switch sort {
        case .recent:
            // The store appends new packs, so newest first is the reverse.
            result.reverse()
        case .name:
            result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            result.sort { byteSize(of: $0) > byteSize(of: $1) }
        }

        return result
    }

    private func byteSize(of pack: StickerPack) -> Int {
        pack.stickers.reduce(0) { $0 + $1.stickerData.count }
    }

    /// Folder headers only appear when at least one visible pack has a folder.
    private var showsFolderHeaders: Bool {
        filteredPacks.contains { $0.folder != nil }
    }

    private var groups: [FolderGroup] {
        guard showsFolderHeaders else {
            return [FolderGroup(title: "", packs: filteredPacks)]
        }
        let grouped = Dictionary(grouping: filteredPacks) { $0.folder ?? "" }
        let orderedKeys = grouped.keys.sorted { lhs, rhs in
            if lhs.isEmpty { return false }
            if rhs.isEmpty { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        return orderedKeys.map { key in
            FolderGroup(
                title: key.isEmpty ? String(localized: "No Folder") : key,
                packs: grouped[key] ?? []
            )
        }
    }

    // MARK: - Pack menu

    /// Secondary access to pack actions. Unavailable items are left out, not
    /// dimmed. The primary route to WhatsApp is the button on the card.
    @ViewBuilder
    private func packMenu(for pack: StickerPack) -> some View {
        if PackStatus.canAddToWhatsApp(pack) {
            Button("Add to WhatsApp", systemImage: "plus.message") {
                exportTarget = pack
            }
        }

        Button("Rename…", systemImage: "pencil") {
            renameName = pack.name
            activeAlert = .rename(pack)
        }

        Button("Move to Folder…", systemImage: "folder") {
            folderTarget = pack
        }

        if !pack.stickers.isEmpty && !pack.isMixed {
            Button("Export Pack File…", systemImage: "square.and.arrow.up") {
                exportFile(pack)
            }
        }

        Divider()

        Button("Delete", systemImage: "trash", role: .destructive) {
            requestDelete(pack)
        }
    }

    /// Card button: opens the WhatsApp sheet when the pack can be added, and
    /// explains why not otherwise, so the control never silently does nothing.
    private func addToWhatsApp(_ pack: StickerPack) {
        if PackStatus.canAddToWhatsApp(pack) {
            exportTarget = pack
        } else {
            activeAlert = .notReady(notReadyReason(pack))
        }
    }

    private func notReadyReason(_ pack: StickerPack) -> String {
        switch PackStatus(pack) {
        case .short(let needed), .mixedShort(let needed):
            return needed == 1
                ? String(localized: "Add 1 more sticker to share \(pack.name) on WhatsApp.")
                : String(localized: "Add \(needed) more stickers to share \(pack.name) on WhatsApp.")
        case .ready, .exportsAsTwo:
            return String(localized: "\(pack.name) can't be added right now.")
        }
    }

    private func requestDelete(_ pack: StickerPack) {
        if pack.stickers.isEmpty {
            store.removePack(pack.id)
        } else {
            activeAlert = .deletePack(pack)
        }
    }

    /// Writes a `.stickreatepack` and opens the share sheet. This is the data
    /// backup/transfer path; the WhatsApp import is the primary action.
    private func exportFile(_ pack: StickerPack) {
        Task { @MainActor in
            do {
                // ZIP build + disk write off the main actor.
                let url = try await Task.detached(priority: .userInitiated) {
                    try PackArchive.writeTemporaryFile(pack)
                }.value
                shareItem = ShareItem(url: url)
            } catch {
                activeAlert = .error(error.localizedDescription)
            }
        }
    }

    // MARK: - Alert

    private var alertIsPresented: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { if !$0 { activeAlert = nil } }
        )
    }

    private var alertTitle: String {
        switch activeAlert {
        case .error: String(localized: "Something Went Wrong")
        case .notReady: String(localized: "Not Ready for WhatsApp")
        case .rename: String(localized: "Rename Pack")
        case .deletePack(let pack): String(localized: "Delete \(pack.name)?")
        case nil: ""
        }
    }

    @ViewBuilder
    private var alertActions: some View {
        switch activeAlert {
        case .error, .notReady:
            Button("OK", role: .cancel) {}
        case .rename:
            TextField("Pack name", text: $renameName)
            Button("Save") { saveRename() }
                .disabled(renameName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        case .deletePack(let pack):
            Button("Delete", role: .destructive) {
                store.removePack(pack.id)
            }
            Button("Cancel", role: .cancel) {}
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var alertMessage: some View {
        switch activeAlert {
        case .error(let message), .notReady(let message):
            Text(message)
        case .rename:
            Text("Give this pack a name.")
        case .deletePack(let pack):
            Text("This removes the pack and its \(pack.stickers.count) stickers. You can't undo this.")
        case nil:
            EmptyView()
        }
    }

    private func saveRename() {
        guard case .rename(let pack) = activeAlert else { return }
        let trimmed = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.rename(pack.id, to: trimmed)
    }

    // MARK: - Actions

    private func createPack() {
        let pack = store.createPack()
        path.append(pack.id)
    }

    /// File importer result. Pack files restore into the library; photos,
    /// videos and GIFs go to the Create queue.
    private func handleImporter(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { @MainActor in
                let destination = await ImportRouter.handle(urls, store: store)
                if destination == .create {
                    openCreateTab()
                }
            }
        case .failure(let error):
            feedback.errorMessage = error.localizedDescription
            feedback.errorPulse += 1
        }
    }
}

// MARK: - Previews

#Preview("Light") {
    LibraryView()
}

#Preview("Dark") {
    LibraryView()
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    LibraryView()
        .dynamicTypeSize(.accessibility5)
}
