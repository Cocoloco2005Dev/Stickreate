import SwiftUI
import UIKit

/// Picks up to `Limits.maxEmojisPerSticker` emojis for one sticker. Save is the
/// one prominent action and stays off until at least one emoji is chosen; the
/// palette is content layer.
@MainActor
struct EmojiPickerSheet: View {
    let onSave: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var selected: [String]
    @State private var custom = ""
    @State private var savePulse = 0
    @State private var limitPulse = 0

    init(initialEmojis: [String], onSave: @escaping ([String]) -> Void) {
        self.onSave = onSave
        _selected = State(initialValue: Array(initialEmojis.prefix(Limits.maxEmojisPerSticker)))
    }

    private static let palette: [String] = [
        "😀", "😄", "😁", "😂", "🤣", "😊", "😍", "😘",
        "😎", "🤩", "🥳", "😜", "🤔", "😴", "😭", "😡",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "💯",
        "👍", "👎", "👏", "🙌", "🙏", "💪", "🤝", "✌️",
        "🔥", "✨", "⭐️", "🎉", "🎊", "💧", "☀️", "🌈",
        "🐶", "🐱", "🦊", "🐻", "🐼", "🐨", "🦁", "🐯"
    ]

    /// Fewer columns at accessibility sizes so a cell never shrinks below the
    /// tap target or clips its glyph.
    private var paletteColumns: [GridItem] {
        let count = typeSize.isAccessibilitySize ? 3 : 6
        return Array(repeating: GridItem(.flexible(), spacing: DS.Space.sm), count: count)
    }

    private var isFull: Bool { selected.count >= Limits.maxEmojisPerSticker }

    private var trimmedCustom: String {
        custom.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAddCustom: Bool {
        !trimmedCustom.isEmpty && !selected.contains(trimmedCustom)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    selectedSection
                    paletteSection
                    customSection
                }
                .padding(DS.Space.xl)
            }
            .navigationTitle("Emojis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("emoji.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        savePulse += 1
                        onSave(selected)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                    .accessibilityIdentifier("emoji.save")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .haptic(.success, trigger: savePulse)
        .haptic(.warning, trigger: limitPulse)
    }

    // MARK: - Sections

    private var selectedSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack {
                Text("Selected \(selected.count) of \(Limits.maxEmojisPerSticker)")
                    .font(DS.TextRole.supporting.weight(.semibold))
                    .monospacedDigit()

                Spacer(minLength: DS.Space.sm)

                if !selected.isEmpty {
                    Button("Clear All") { selected.removeAll() }
                        .font(DS.TextRole.supporting)
                        .frame(minHeight: DS.minTapTarget)
                        .accessibilityIdentifier("emoji.clearAll")
                }
            }

            HStack(spacing: DS.Space.sm) {
                ForEach(selected, id: \.self) { emoji in
                    Button {
                        remove(emoji)
                    } label: {
                        Text(emoji)
                            .font(.title)
                            .frame(minWidth: DS.minTapTarget, minHeight: DS.minTapTarget)
                            .background(
                                DS.ColorRole.contentSurface,
                                in: RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(emoji)")
                }

                if selected.isEmpty {
                    Text("Pick up to \(Limits.maxEmojisPerSticker) emojis.")
                        .font(DS.TextRole.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: DS.minTapTarget)
        }
    }

    private var paletteSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text("Common")
                .font(DS.TextRole.supporting.weight(.semibold))

            LazyVGrid(columns: paletteColumns, spacing: DS.Space.sm) {
                ForEach(Self.palette, id: \.self) { emoji in
                    let isSelected = selected.contains(emoji)
                    Button {
                        toggle(emoji)
                    } label: {
                        Text(emoji)
                            .font(.title2)
                            .frame(maxWidth: .infinity, minHeight: DS.minTapTarget)
                            .background(
                                isSelected
                                    ? DS.ColorRole.accent.opacity(0.25)
                                    : DS.ColorRole.contentSurface,
                                in: RoundedRectangle(cornerRadius: DS.Radius.badge, style: .continuous)
                            )
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: DS.Radius.badge, style: .continuous)
                                        .strokeBorder(DS.ColorRole.accent, lineWidth: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSelected ? "Remove \(emoji)" : "Add \(emoji)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text("Type your own")
                .font(DS.TextRole.supporting.weight(.semibold))

            HStack(spacing: DS.Space.md) {
                TextField("Emoji", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: DS.minTapTarget)
                    .onSubmit { addCustom() }
                    .accessibilityIdentifier("emoji.custom")

                Button("Add") { addCustom() }
                    .buttonStyle(.glass)
                    .disabled(!canAddCustom)
                    .accessibilityIdentifier("emoji.addCustom")
            }
        }
    }

    // MARK: - Selection

    private func toggle(_ emoji: String) {
        if let index = selected.firstIndex(of: emoji) {
            selected.remove(at: index)
        } else if isFull {
            limitPulse += 1
        } else {
            selected.append(emoji)
        }
    }

    private func remove(_ emoji: String) {
        selected.removeAll { $0 == emoji }
    }

    private func addCustom() {
        guard canAddCustom else { return }
        guard !isFull else {
            limitPulse += 1
            return
        }
        selected.append(trimmedCustom)
        custom = ""
    }
}

// MARK: - Previews

#Preview("Light") {
    EmojiPickerSheet(initialEmojis: ["😺", "🔥"]) { _ in }
}

#Preview("Dark") {
    EmojiPickerSheet(initialEmojis: ["😺", "🔥"]) { _ in }
        .preferredColorScheme(.dark)
}

#Preview("Empty") {
    EmojiPickerSheet(initialEmojis: []) { _ in }
}

#Preview("Largest Dynamic Type") {
    EmojiPickerSheet(initialEmojis: ["😺", "🔥"]) { _ in }
        .dynamicTypeSize(.accessibility5)
}
