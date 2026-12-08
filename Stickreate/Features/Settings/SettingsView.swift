import SwiftUI
import UIKit

/// Real, persisted settings. Every control here is read by code that changes
/// behavior; there are no claim rows.
///
/// `keepOriginalSources` and `expandCutoutToFill` live in `SettingsStore`.
/// `askAboutBackground` and `defaultFPS` are stored under the keys below with
/// `@AppStorage`; the Create flow reads the same keys (see `SettingsKey`).
struct SettingsView: View {
    @Bindable private var settings = SettingsStore.shared
    @State private var store = PackStore.shared

    @AppStorage(SettingsKey.askAboutBackground) private var askAboutBackground = true
    @AppStorage(SettingsKey.defaultFPS) private var defaultFPS = SettingsKey.defaultFPSValue

    @State private var freedNote: String?
    @State private var repairNote: String?
    @State private var languageChanged = false
    @State private var clearPulse = 0
    @State private var repairPulse = 0

    @Environment(\.replayWelcomeTour) private var replayWelcomeTour

    private let frameRates = [12, 15, 20, 24]

    var body: some View {
        List {
            editingSection

            SoundSettingsSection()

            storageSection

            privacySection

            languageSection

            helpSection

            supportSection

            aboutSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .accessibilityIdentifier(AccessibilityID.Settings.list)
        .haptic(.success, trigger: clearPulse)
        .haptic(.success, trigger: repairPulse)
        .onAppear { settings.refreshStorageSummary() }
    }

    // MARK: - Sections

    private var editingSection: some View {
        Section {
            Toggle("Keep Original Photos and Videos", isOn: $settings.keepOriginalSources)
                .accessibilityIdentifier(AccessibilityID.Settings.keepOriginals)

            Toggle("Ask About Background", isOn: $askAboutBackground)
                .accessibilityIdentifier(AccessibilityID.Settings.askBackground)

            Toggle("Fill the Sticker With Cut-Outs", isOn: $settings.expandCutoutToFill)
                .accessibilityIdentifier(AccessibilityID.Settings.fillCutouts)

            Picker("Default Video Frame Rate", selection: $defaultFPS) {
                ForEach(frameRates, id: \.self) { rate in
                    Text("\(rate) fps").tag(rate)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(AccessibilityID.Settings.defaultFPS)
        } header: {
            Text("Editing")
        } footer: {
            Text("Keeping originals lets you edit a sticker again later and uses storage. Asking about the background shows Original or Intelligent Cut for each photo. Filling scales a cut-out subject up; off keeps its size.")
        }
    }

    private var storageSection: some View {
        Section {
            LabeledContent("Used by Stickreate", value: settings.storageSummary)
                .accessibilityIdentifier(AccessibilityID.Settings.storageUsed)

            Button("Clear Temporary Files") {
                clearTemporaryFiles()
            }
            .accessibilityIdentifier(AccessibilityID.Settings.clearTemp)

            if store.canRepairOrphans {
                Button("Repair Library") {
                    repairLibrary()
                }
                .accessibilityIdentifier(AccessibilityID.Settings.repairLibrary)
            }

            if let freedNote {
                Label(freedNote, systemImage: "checkmark.circle.fill")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }

            if let repairNote {
                Label(repairNote, systemImage: "checkmark.circle.fill")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("Clearing removes temporary files made while editing. Repair removes leftover originals that no pack uses. Your packs are not touched.")
        }
    }

    private var privacySection: some View {
        Section {
        } header: {
            Text("Privacy")
        } footer: {
            Text("Stickers are made on this iPhone. Intelligent Cut uses Apple Vision on the device. Stickreate sends no data anywhere.")
        }
    }

    private var languageSection: some View {
        Section {
            Picker("Language", selection: $settings.appLanguage) {
                Text("System").tag(SettingsStore.AppLanguage.system)
                Text("English").tag(SettingsStore.AppLanguage.english)
                Text("Español").tag(SettingsStore.AppLanguage.spanish)
            }
            .onChange(of: settings.appLanguage) { _, _ in
                settings.applyAppLanguagePreference()
                languageChanged = true
            }
            .accessibilityIdentifier(AccessibilityID.Settings.language)
        } header: {
            Text("Language")
        } footer: {
            if languageChanged {
                Text("Reopen Stickreate to apply the new language.")
            } else {
                Text("Applies after reopening. You can also set it in iOS Settings.")
            }
        }
    }

    private var helpSection: some View {
        Section("Help") {
            Button("Show the Welcome Tour") {
                replayWelcomeTour()
            }
            .accessibilityIdentifier(AccessibilityID.Settings.tour)
        }
    }

    private var supportSection: some View {
        Section("Support") {
            NavigationLink("Diagnostics") {
                DiagnosticsView()
            }
            .accessibilityIdentifier(AccessibilityID.Settings.diagnostics)
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: Bundle.main.shortVersion)
                .accessibilityIdentifier(AccessibilityID.Settings.version)
            LabeledContent("Build", value: Bundle.main.buildNumber)
                .accessibilityIdentifier(AccessibilityID.Settings.build)
        }
    }

    // MARK: - Actions

    private func clearTemporaryFiles() {
        let freed = settings.clearCache()
        freedNote = freed > 0
            ? String(localized: "Freed \(Self.formatted(freed))")
            : String(localized: "Nothing to clear")
        clearPulse += 1
    }

    private func repairLibrary() {
        store.reconcileSources()
        settings.refreshStorageSummary()
        repairNote = String(localized: "Library repaired")
        repairPulse += 1
    }

    private static func formatted(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

// MARK: - Keys shared with the Create flow

/// `UserDefaults` keys for the two preferences stored with `@AppStorage`.
/// Code outside Settings reads them with the same keys and defaults.
enum SettingsKey {
    static let askAboutBackground = "stickreate.askAboutBackground"
    static let defaultFPS = "stickreate.defaultFPS"
    static let defaultFPSValue = 15

    /// Current "Ask About Background" preference (default on).
    static var askAboutBackgroundEnabled: Bool {
        UserDefaults.standard.object(forKey: askAboutBackground) as? Bool ?? true
    }

    /// Current default video frame rate (default 15).
    static var defaultFrameRate: Int {
        let stored = UserDefaults.standard.integer(forKey: defaultFPS)
        return stored > 0 ? stored : defaultFPSValue
    }
}

// MARK: - Diagnostics sub-page

/// Technical log tools, moved off the main Settings page.
struct DiagnosticsView: View {
    @State private var logCount = DebugLog.shared.count
    @State private var note: String?
    @State private var showsClearConfirmation = false

    var body: some View {
        List {
            Section {
                LabeledContent("Log Entries", value: "\(logCount)")
                    .monospacedDigit()

                Button("Copy Log") {
                    UIPasteboard.general.string = DebugLog.shared.text()
                    logCount = DebugLog.shared.count
                    note = String(localized: "Copied")
                }

                ShareLink(item: DebugLog.shared.text()) {
                    Text("Share Log")
                }

                Button("Clear Log", role: .destructive) {
                    showsClearConfirmation = true
                }

                if let note {
                    Label(note, systemImage: "checkmark.circle.fill")
                        .font(DS.TextRole.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Logs hold only counts, sizes and timings. They contain no images or personal data.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { logCount = DebugLog.shared.count }
        .confirmationDialog("Clear the log?", isPresented: $showsClearConfirmation, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) {
                DebugLog.shared.clear()
                logCount = 0
                note = String(localized: "Log cleared")
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private extension Bundle {
    var shortVersion: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "-"
    }

    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "-"
    }
}

// MARK: - Previews

#Preview("Light") {
    NavigationStack {
        SettingsView()
    }
}

#Preview("Dark") {
    NavigationStack {
        SettingsView()
    }
    .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    NavigationStack {
        SettingsView()
    }
    .dynamicTypeSize(.accessibility5)
}
