import Foundation
import Observation

/// User-visible feedback for imports, shared by the shell (open-in, share) and
/// the Library (file importer). Banners render in the Library; errors render
/// as one alert on `RootView`, so a failure is visible on whichever tab the
/// user is on.
@MainActor
@Observable
final class ImportFeedback {
    static let shared = ImportFeedback()

    /// Transient success message (for example "Imported Beach").
    var banner: String?
    /// Specific failure message. Presented by `RootView`.
    var errorMessage: String?
    /// Non-nil while an import is running; drives the inline import row.
    var activity: String?
    /// Bumped on success and failure to drive haptics.
    var successPulse = 0
    var errorPulse = 0

    private init() {}
}

/// Routes picked or opened files to the right place.
///
/// - Pack files (detected by content, with the extension as a fallback) import
///   straight into the Library; a multi-pack archive imports every pack.
/// - Photos, videos and GIFs are copied out of their security scope and handed
///   to the Create queue through `IncomingMedia.shared.enqueue(urls:)`.
@MainActor
enum ImportRouter {
    /// Where the user should land after the import.
    enum Destination {
        case packs
        case create
    }

    /// Imports `urls`. Returns the tab to show, or `nil` when nothing landed.
    @discardableResult
    static func handle(_ urls: [URL], store: PackStore = .shared) async -> Destination? {
        guard !urls.isEmpty else { return nil }
        let feedback = ImportFeedback.shared
        feedback.activity = String(localized: "Importing…")
        defer { feedback.activity = nil }

        var importedNames: [String] = []
        var failures: [String] = []
        var stagedMedia: [URL] = []

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let isPack = await Task.detached(priority: .userInitiated) {
                PackArchive.isPackFile(at: url)
                    || PackArchive.fileExtensions.contains(url.pathExtension.lowercased())
            }.value

            if isPack {
                do {
                    let packs = try await Task.detached(priority: .userInitiated) {
                        let data = try Data(contentsOf: url)
                        return try PackArchive.importPacks(from: data)
                    }.value
                    for pack in packs {
                        if store.importPack(pack) {
                            importedNames.append(pack.name)
                        } else {
                            failures.append(
                                store.persistenceError
                                    ?? String(localized: "This pack couldn't be imported.")
                            )
                            store.clearPersistenceError()
                        }
                    }
                } catch {
                    failures.append(message(for: error))
                }
            } else {
                do {
                    stagedMedia.append(try await stage(url))
                } catch {
                    failures.append(message(for: error))
                }
            }
        }

        if !importedNames.isEmpty {
            SettingsStore.shared.refreshStorageSummary()
            feedback.banner = importedNames.count == 1
                ? String(localized: "Imported \(importedNames[0])")
                : String(localized: "Imported \(importedNames.count) packs")
            feedback.successPulse += 1
        }

        if !failures.isEmpty {
            feedback.errorMessage = failures.joined(separator: "\n")
            feedback.errorPulse += 1
        }

        if !stagedMedia.isEmpty {
            IncomingMedia.shared.enqueue(urls: stagedMedia)
            return .create
        }
        return importedNames.isEmpty ? nil : .packs
    }

    // MARK: - Helpers

    /// Copies a picked file into a private temp folder while its security scope
    /// is open, so the queue can read it later without holding that scope.
    private static func stage(_ url: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            let folder = fileManager.temporaryDirectory
                .appendingPathComponent("Incoming-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destination)
            return destination
        }.value
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
