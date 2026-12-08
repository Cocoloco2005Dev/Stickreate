import SwiftUI

/// Assigns a pack to a folder: "No Folder", an existing folder, or a new one.
/// Save is the one prominent action and stays off until the choice changes.
struct FolderPickerSheet: View {
    let currentFolder: String?
    let folders: [String]
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selection: String?
    @State private var createdFolders: [String] = []
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var savePulse = 0
    @State private var selectionPulse = 0

    init(currentFolder: String?, folders: [String], onSave: @escaping (String?) -> Void) {
        self.currentFolder = currentFolder
        self.folders = folders
        self.onSave = onSave
        _selection = State(initialValue: currentFolder)
    }

    private var allFolders: [String] {
        var result = folders
        for name in createdFolders where !result.contains(name) {
            result.append(name)
        }
        return result
    }

    private var hasChanged: Bool { selection != currentFolder }

    private var trimmedNewName: String {
        newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(title: "No Folder", symbol: "tray", value: nil, id: "folder.row.none")
                }

                if !allFolders.isEmpty {
                    Section("Folders") {
                        ForEach(Array(allFolders.enumerated()), id: \.element) { index, folder in
                            row(title: folder, symbol: "folder", value: folder, id: "folder.row.\(index)")
                        }
                    }
                }

                Section {
                    Button {
                        newFolderName = ""
                        showingNewFolder = true
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                            .frame(minHeight: DS.minTapTarget, alignment: .leading)
                    }
                    .accessibilityIdentifier("folder.new")
                }
            }
            .navigationTitle("Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("folder.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        savePulse += 1
                        onSave(selection)
                        dismiss()
                    }
                    .disabled(!hasChanged)
                    .accessibilityIdentifier("folder.save")
                }
            }
            .alert("New Folder", isPresented: $showingNewFolder) {
                TextField("Folder name", text: $newFolderName)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button("Create") { createFolder() }
            } message: {
                Text("Name the folder, then tap Save to move the pack into it.")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .haptic(.success, trigger: savePulse)
        .haptic(.selection, trigger: selectionPulse)
    }

    private func row(title: String, symbol: String, value: String?, id: String) -> some View {
        let isSelected = selection == value
        return Button {
            selection = value
            selectionPulse += 1
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                    .foregroundStyle(.primary)
                Spacer(minLength: DS.Space.sm)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(DS.ColorRole.accent)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: DS.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func createFolder() {
        let name = trimmedNewName
        guard !name.isEmpty else { return }
        if !allFolders.contains(name) {
            createdFolders.append(name)
        }
        selection = name
        selectionPulse += 1
    }
}

// MARK: - Previews

#Preview("Light") {
    FolderPickerSheet(currentFolder: "Cats", folders: ["Cats", "Dogs"]) { _ in }
}

#Preview("Dark") {
    FolderPickerSheet(currentFolder: nil, folders: ["Cats", "Dogs"]) { _ in }
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    FolderPickerSheet(currentFolder: "Cats", folders: ["Cats", "Dogs"]) { _ in }
        .dynamicTypeSize(.accessibility5)
}
