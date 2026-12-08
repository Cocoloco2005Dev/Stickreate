import SwiftUI

// MARK: - Standard navigation actions
//
// One rule for every screen with a navigation bar, using the system toolbar
// placements so iOS 26 picks the correct glass treatment on its own:
//   - Back      = `.navigation`: replaces the system back button when a flow
//                 steps back. Plain chevron, no custom background.
//   - Cancel    = `.cancellationAction`: a plain text button.
//   - Primary   = `.confirmationAction`: the one affirmative action. The system
//                 gives it the prominent treatment; we never set a button style
//                 inside a bar (no `.glassProminent`, no `.glass`).
//
// Identifiers are optional so existing call sites keep compiling.

private extension View {
    @ViewBuilder
    func optionalIdentifier(_ identifier: String?) -> some View {
        if let identifier {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}

/// Leading back affordance for a step inside a flow. `label` is the VoiceOver
/// name. The first step of a flow should use `CancelActionItem` instead.
struct BackActionItem: ToolbarContent {
    let label: String
    var isDisabled: Bool = false
    var identifier: String? = nil
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: action) {
                Label(label, systemImage: "chevron.backward")
            }
            .labelStyle(.iconOnly)
            .disabled(isDisabled)
            .accessibilityLabel(label)
            .optionalIdentifier(identifier)
        }
    }
}

/// Leading dismiss for modal screens.
struct CancelActionItem: ToolbarContent {
    var title: String = "Cancel"
    var isDisabled: Bool = false
    var identifier: String? = nil
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(title, role: .cancel, action: action)
                .disabled(isDisabled)
                .optionalIdentifier(identifier)
        }
    }
}

/// Trailing primary action. At most one per screen.
///
/// `systemImage` adds an icon. `iconOnly` collapses it to that icon (with
/// `title` kept as the accessibility label) so a crowded bar never truncates
/// the navigation title.
struct PrimaryActionItem: ToolbarContent {
    let title: String
    var systemImage: String? = nil
    var iconOnly: Bool = false
    var isDisabled: Bool = false
    var identifier: String? = nil
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(action: action) {
                if let systemImage {
                    if iconOnly {
                        Image(systemName: systemImage)
                    } else {
                        Label(title, systemImage: systemImage)
                    }
                } else {
                    Text(title)
                }
            }
            .disabled(isDisabled)
            .accessibilityLabel(title)
            .optionalIdentifier(identifier)
        }
    }
}
