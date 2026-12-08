import Observation
import Foundation

/// App-wide preferences, persisted to `UserDefaults` under `stickreate.` keys.
///
/// `@MainActor` because this is an `@Observable` singleton read from view bodies;
/// the nonisolated `SettingsDefaults` mirror exists for default arguments in
/// nonisolated factories.
@MainActor
@Observable
final class SettingsStore {
    static let shared = SettingsStore()

    /// In-app language preference. `.system` follows the device / per-app
    /// setting; `.english` / `.spanish` pin the app bundle to that language.
    enum AppLanguage: String, CaseIterable, Identifiable {
        case system
        case english
        case spanish

        var id: String { rawValue }
    }

    private enum Keys {
        static let keepOriginalSources = "stickreate.keepOriginalSources"
        static let hasSeenOnboarding = "stickreate.hasSeenOnboarding"
        static let expandCutoutToFill = SettingsDefaults.expandCutoutToFillKey
        static let appLanguage = "stickreate.appLanguage"
        static let soundMaxLength = "stickreate.soundMaxLength"
        // Shared with the Create flow; the literals live in `SettingsDefaults`
        // so nonisolated readers use the same key and default.
        static let askAboutBackground = SettingsDefaults.askAboutBackgroundKey
        static let defaultFPS = SettingsDefaults.defaultFPSKey
    }

    /// `UserDefaults` key the OS reads to override the app bundle's language.
    /// Honoured for this app's bundle on the next launch.
    private static let appleLanguagesKey = "AppleLanguages"

    @ObservationIgnored private let defaults: UserDefaults

    // Tracked backing storage; the public properties stay observable and persist.
    private var storedKeepOriginalSources: Bool
    private var storedHasSeenOnboarding: Bool
    private var storedExpandCutoutToFill: Bool
    private var storedAskAboutBackground: Bool
    private var storedDefaultFPS: Int
    private var storedAppLanguage: AppLanguage
    private var storedSoundMaxLength: Int

    /// Cached storage total, recomputed by `refreshStorageSummary()`.
    private var cachedStorageSummary: String

    /// Keep the original media on disk so stickers stay re-editable.
    ///
    /// Persisted preference written by the Settings toggle.
    var keepOriginalSources: Bool {
        get { storedKeepOriginalSources }
        set {
            storedKeepOriginalSources = newValue
            defaults.set(newValue, forKey: Keys.keepOriginalSources)
        }
    }

    /// The value a sticker-creation path must consult before persisting an
    /// original source.
    ///
    /// When `false`, a newly committed sticker must drop its
    /// `StickerItem.source` and delete the backing file so it is not
    /// re-editable; when `true` behaviour is unchanged. `CreateQueue.commit(to:store:)`
    /// and the editors are the choke points that honour it.
    var shouldPersistOriginalSources: Bool { keepOriginalSources }

    /// Auto-fit a cut-out subject to fill the sticker canvas (crop to its alpha
    /// bounds and scale up). Defaults to `true`; `false` keeps the subject at its
    /// original framing.
    ///
    /// Persisted preference written by the Settings toggle.
    var expandCutoutToFill: Bool {
        get { storedExpandCutoutToFill }
        set {
            storedExpandCutoutToFill = newValue
            defaults.set(newValue, forKey: Keys.expandCutoutToFill)
        }
    }

    var hasSeenOnboarding: Bool {
        get { storedHasSeenOnboarding }
        set {
            storedHasSeenOnboarding = newValue
            defaults.set(newValue, forKey: Keys.hasSeenOnboarding)
        }
    }

    /// Ask Original vs Intelligent Cut for each photo. The Create flow reads the
    /// same persisted value through `SettingsDefaults`.
    var askAboutBackground: Bool {
        get { storedAskAboutBackground }
        set {
            storedAskAboutBackground = newValue
            defaults.set(newValue, forKey: Keys.askAboutBackground)
        }
    }

    /// Frame rates the Settings picker offers.
    static let frameRateChoices = [12, 15, 20, 24]

    /// Frame rate a new video sticker uses when the clip doesn't override it.
    var defaultFPS: Int {
        get { storedDefaultFPS }
        set {
            let clamped = Self.frameRateChoices.contains(newValue) ? newValue : SettingsDefaults.defaultFPSValue
            storedDefaultFPS = clamped
            defaults.set(clamped, forKey: Keys.defaultFPS)
        }
    }

    /// In-app language selection, persisted under `stickreate.appLanguage`.
    ///
    /// Changing it has no visible effect until the app bundle reloads, so the
    /// UI asks the user to reopen the app; call
    /// `applyAppLanguagePreference()` when the value changes.
    var appLanguage: AppLanguage {
        get { storedAppLanguage }
        set {
            storedAppLanguage = newValue
            defaults.set(newValue.rawValue, forKey: Keys.appLanguage)
        }
    }

    /// Lengths the Settings "Maximum Sound Length" picker offers, in seconds.
    static let soundLengthChoices = [3, 5, 10]

    /// Longest sound the editor keeps. The editor caps it again by the
    /// animation's own length and by `SoundClip.maxDuration`.
    var soundMaxLength: Int {
        get { storedSoundMaxLength }
        set {
            let clamped = Self.soundLengthChoices.contains(newValue) ? newValue : 10
            storedSoundMaxLength = clamped
            defaults.set(clamped, forKey: Keys.soundMaxLength)
        }
    }

    var soundMaxDuration: TimeInterval { TimeInterval(soundMaxLength) }

    /// Applies `appLanguage` to the app bundle's language override.
    ///
    /// `LocalizedStringKey` resolves through the bundle, so the change only
    /// takes effect on the next launch of the app.
    func applyAppLanguagePreference() {
        switch appLanguage {
        case .system:
            defaults.removeObject(forKey: Self.appleLanguagesKey)
        case .english:
            defaults.set(["en"], forKey: Self.appleLanguagesKey)
        case .spanish:
            defaults.set(["es"], forKey: Self.appleLanguagesKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.storedKeepOriginalSources = defaults.object(forKey: Keys.keepOriginalSources) as? Bool ?? true
        self.storedHasSeenOnboarding = defaults.object(forKey: Keys.hasSeenOnboarding) as? Bool ?? false
        self.storedExpandCutoutToFill = defaults.object(forKey: Keys.expandCutoutToFill) as? Bool ?? true
        self.storedAskAboutBackground = defaults.object(forKey: Keys.askAboutBackground) as? Bool ?? true
        let savedFPS = defaults.object(forKey: Keys.defaultFPS) as? Int ?? SettingsDefaults.defaultFPSValue
        self.storedDefaultFPS = Self.frameRateChoices.contains(savedFPS) ? savedFPS : SettingsDefaults.defaultFPSValue
        self.storedAppLanguage = (defaults.string(forKey: Keys.appLanguage))
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
        let savedSoundLength = defaults.object(forKey: Keys.soundMaxLength) as? Int ?? 10
        self.storedSoundMaxLength = Self.soundLengthChoices.contains(savedSoundLength) ? savedSoundLength : 10
        self.cachedStorageSummary = Self.computeStorageSummary()
    }

    // MARK: - Storage

    /// Removes app temporary files. Never touches `Documents/Sources`, so
    /// stickers' editable originals are always preserved.
    ///
    /// Very recent files are skipped: a share sheet or an in-flight
    /// export/import may still be reading them. Bytes are only reported for
    /// files that were actually removed.
    /// - Parameter directory: temp directory to sweep (injectable for tests).
    /// - Returns: bytes actually freed.
    @discardableResult
    func clearCache(in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        let cutoff = Date(timeIntervalSinceNow: -Self.recentTempFileGrace)
        var freed = 0
        for url in contents {
            // ponytail: a 60 s grace window is a heuristic ceiling — a long-lived
            // share sheet can still outlast it. Swap for an explicit in-use
            // registry if that ever bites.
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified > cutoff { continue }

            let size = Self.byteSize(of: url)
            do {
                try fileManager.removeItem(at: url)
                freed += size
            } catch {
                // Still in use (or protected): leave it and don't report bytes.
            }
        }
        refreshStorageSummary()
        return freed
    }

    /// Human-readable size of `Documents/Sources` plus `packs.json`.
    ///
    /// Cached: reading this in a view body is cheap and never walks the
    /// filesystem. Call `refreshStorageSummary()` after clearing the cache or
    /// importing a pack to recompute it.
    var storageSummary: String { cachedStorageSummary }

    /// Recomputes the cached `storageSummary`.
    func refreshStorageSummary() {
        cachedStorageSummary = Self.computeStorageSummary()
    }

    private static func computeStorageSummary() -> String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let sources = documents.appendingPathComponent("Sources", isDirectory: true)
        let stickers = documents.appendingPathComponent("Stickers", isDirectory: true)
        let previews = documents.appendingPathComponent("Previews", isDirectory: true)
        let sounds = documents.appendingPathComponent("Sounds", isDirectory: true)
        let packs = documents.appendingPathComponent("packs.json", isDirectory: false)
        let backup = documents.appendingPathComponent("packs.json.bak", isDirectory: false)
        let total = directorySize(sources)
            + directorySize(stickers)
            + directorySize(previews)
            + directorySize(sounds)
            + (fileSize(packs) ?? 0)
            + (fileSize(backup) ?? 0)
        return format(total)
    }

    /// Temp files newer than this are treated as possibly in use.
    private static let recentTempFileGrace: TimeInterval = 60

    // MARK: - Sizing helpers

    private static func directorySize(_ url: URL) -> Int {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }

        var total = 0
        for case let file as URL in enumerator {
            total += fileSize(file) ?? 0
        }
        return total
    }

    private static func fileSize(_ url: URL) -> Int? {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { return nil }
        return values?.fileSize
    }

    /// Size of a file or (recursively) a directory, for cache reporting.
    private static func byteSize(of url: URL) -> Int {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        return isDirectory.boolValue ? directorySize(url) : (fileSize(url) ?? 0)
    }

    private static func format(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

/// Nonisolated read of persisted preferences shared with the Create flow, for
/// default arguments and view inits that run before the store is available.
/// The key literals live here so `SettingsStore.Keys` and the Create flow can
/// never drift apart.
enum SettingsDefaults {
    static let expandCutoutToFillKey = "stickreate.expandCutoutToFill"
    static let askAboutBackgroundKey = "stickreate.askAboutBackground"
    static let defaultFPSKey = "stickreate.defaultFPS"
    static let defaultFPSValue = 15

    static var expandCutoutToFill: Bool {
        UserDefaults.standard.object(forKey: expandCutoutToFillKey) as? Bool ?? true
    }

    /// Whether the Create flow asks Original vs Intelligent Cut (default on).
    static var askAboutBackground: Bool {
        UserDefaults.standard.object(forKey: askAboutBackgroundKey) as? Bool ?? true
    }

    /// Default video frame rate (default 15).
    static var defaultFPS: Int {
        let stored = UserDefaults.standard.integer(forKey: defaultFPSKey)
        return stored > 0 ? stored : defaultFPSValue
    }
}
