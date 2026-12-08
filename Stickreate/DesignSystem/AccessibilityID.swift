import Foundation

/// Accessibility identifiers for the screens owned by the shell, Library,
/// Settings and onboarding (spec section 10). Identifiers are stable, never
/// localized and never contain user text. Other screens use their own literal
/// strings from the same spec section.
enum AccessibilityID {
    enum Tab {
        static let packs = "tab.packs"
        static let create = "tab.create"
        static let settings = "tab.settings"
    }

    enum Library {
        static let list = "library.list"
        static func packCard(_ id: UUID) -> String { "library.packCard.\(id.uuidString)" }
        static func packAddToWhatsApp(_ id: UUID) -> String { "library.packCard.\(id.uuidString).addToWhatsApp" }
        static let newMenu = "library.newMenu"
        static let newPack = "library.newPack"
        static let importFile = "library.importFile"
        static let importMedia = "library.importMedia"
        static let filterMenu = "library.filterMenu"
        static let searchField = "library.searchField"
        static let emptyState = "library.emptyState"
        static let emptyStatePrimary = "library.emptyState.primaryAction"
        static let emptyStateImport = "library.emptyState.importAction"
        static let filteredEmptyState = "library.filteredEmptyState"
        static let banner = "library.banner"
        static let importRow = "library.importRow"
    }

    enum Settings {
        static let list = "settings.list"
        static let keepOriginals = "settings.keepOriginals"
        static let askBackground = "settings.askBackground"
        static let fillCutouts = "settings.fillCutouts"
        static let defaultFPS = "settings.defaultFPS"
        static let storageUsed = "settings.storageUsed"
        static let clearTemp = "settings.clearTemp"
        static let repairLibrary = "settings.repairLibrary"
        static let language = "settings.language"
        static let tour = "settings.tour"
        static let diagnostics = "settings.diagnostics"
        static let version = "settings.version"
        static let build = "settings.build"
    }

    enum Onboarding {
        static let sheet = "onboarding.sheet"
        static let start = "onboarding.start"
        static let notNow = "onboarding.notNow"
    }
}
