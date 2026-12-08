import SwiftUI

// MARK: - Shell actions for child screens

private struct OpenCreateTabKey: EnvironmentKey {
    static var defaultValue: () -> Void { {} }
}

private struct ReplayWelcomeTourKey: EnvironmentKey {
    static var defaultValue: () -> Void { {} }
}

extension EnvironmentValues {
    /// Switches the shell to the Create tab.
    var openCreateTab: () -> Void {
        get { self[OpenCreateTabKey.self] }
        set { self[OpenCreateTabKey.self] = newValue }
    }

    /// Presents the welcome sheet again (Settings > Help).
    var replayWelcomeTour: () -> Void {
        get { self[ReplayWelcomeTourKey.self] }
        set { self[ReplayWelcomeTourKey.self] = newValue }
    }
}

/// Root shell: three tabs (Packs, Create, Settings). On iOS 26 the tab bar is a
/// floating Liquid Glass element automatically; we only opt into the
/// minimize-on-scroll behavior.
///
/// Also receives files shared or opened into the app. Pack archives import into
/// Packs; photos, videos and GIFs go to the Create queue and select that tab.
struct RootView: View {
    enum AppTab: Hashable {
        case packs
        case create
        case settings
    }

    @State private var selection: AppTab = .packs
    @State private var store = PackStore.shared
    @State private var settings = SettingsStore.shared
    @State private var feedback = ImportFeedback.shared
    @State private var incoming = IncomingMedia.shared
    @State private var showWelcome = false

    var body: some View {
        TabView(selection: $selection) {
            Tab("Packs", systemImage: "square.grid.2x2", value: AppTab.packs) {
                LibraryView()
            }
            .accessibilityIdentifier(AccessibilityID.Tab.packs, isEnabled: true)

            Tab("Create", systemImage: "scissors", value: AppTab.create) {
                CreateView()
            }
            .accessibilityIdentifier(AccessibilityID.Tab.create, isEnabled: true)

            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView()
                }
            }
            .accessibilityIdentifier(AccessibilityID.Tab.settings, isEnabled: true)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(\.openCreateTab, { selection = .create })
        .environment(\.replayWelcomeTour, { showWelcome = true })
        .haptic(.success, trigger: feedback.successPulse)
        .haptic(.error, trigger: feedback.errorPulse)
        .onOpenURL { url in
            route([url])
        }
        // Media that arrived from the Library importer, Files or share already
        // landed in the Create queue; show it instead of a hidden tab.
        .onChange(of: incoming.arrivals) { _, _ in
            selection = .create
        }
        .task {
            // Show after launch has settled, never on top of the first frame.
            guard !settings.hasSeenOnboarding else { return }
            try? await Task.sleep(for: .milliseconds(600))
            showWelcome = true
        }
        .sheet(isPresented: $showWelcome, onDismiss: {
            settings.hasSeenOnboarding = true
        }) {
            WelcomeSheet {
                selection = .create
            }
        }
        .alert(
            "Library Problem",
            isPresented: Binding(
                get: { store.persistenceError != nil },
                set: { if !$0 { store.clearPersistenceError() } }
            )
        ) {
            Button("OK", role: .cancel) { store.clearPersistenceError() }
        } message: {
            Text(store.persistenceError ?? "")
        }
        .alert(
            "Couldn't Import",
            isPresented: Binding(
                get: { feedback.errorMessage != nil },
                set: { if !$0 { feedback.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { feedback.errorMessage = nil }
        } message: {
            Text(feedback.errorMessage ?? "")
        }
    }

    /// Resolves incoming files to a tab plus a destination, never a detached
    /// sheet over whatever the user is doing.
    private func route(_ urls: [URL]) {
        Task { @MainActor in
            switch await ImportRouter.handle(urls, store: store) {
            case .create:
                selection = .create
            case .packs:
                selection = .packs
            case nil:
                break
            }
        }
    }
}

// MARK: - Previews

#Preview("Light") {
    RootView()
}

#Preview("Dark") {
    RootView()
        .preferredColorScheme(.dark)
}

#Preview("Largest Dynamic Type") {
    RootView()
        .dynamicTypeSize(.accessibility5)
}
