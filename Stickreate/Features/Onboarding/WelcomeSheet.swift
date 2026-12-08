import SwiftUI

/// First-run welcome, presented as a resizable sheet. Optional and never
/// blocking: both buttons (and a swipe down) mark it as seen. It asks for no
/// permissions and shows no account step.
struct WelcomeSheet: View {
    /// Called by "Get Started", after the sheet closes itself.
    let onStart: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title2) private var iconWidth: CGFloat = 36

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xxl) {
                Text("Make Stickers for WhatsApp")
                    .font(DS.TextRole.screen)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    row(
                        symbol: "photo.on.rectangle",
                        title: "Pick photos or videos"
                    )
                    row(
                        symbol: "scissors",
                        title: "Keep the background or cut it out. You choose"
                    )
                    row(
                        symbol: "paperplane",
                        title: "Add the pack to WhatsApp"
                    )
                }

                Text("Everything happens on this iPhone.")
                    .font(DS.TextRole.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, DS.Space.xxl)
            .padding(.top, DS.Space.xxl)
            .padding(.bottom, DS.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: DS.Space.sm) {
                Button {
                    dismiss()
                    onStart()
                } label: {
                    Text("Get Started")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .accessibilityIdentifier(AccessibilityID.Onboarding.start)

                Button("Not Now") {
                    dismiss()
                }
                .frame(minHeight: DS.minTapTarget)
                .accessibilityIdentifier(AccessibilityID.Onboarding.notNow)
            }
            .padding(.horizontal, DS.Space.xxl)
            .padding(.bottom, DS.Space.sm)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Onboarding.sheet)
    }

    private func row(symbol: String, title: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.lg) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(DS.ColorRole.accent)
                .frame(width: iconWidth)
                .accessibilityHidden(true)

            Text(title)
                .font(DS.TextRole.body)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Light") {
    Color.clear.sheet(isPresented: .constant(true)) {
        WelcomeSheet(onStart: {})
    }
}

#Preview("Largest Dynamic Type") {
    Color.clear.sheet(isPresented: .constant(true)) {
        WelcomeSheet(onStart: {})
    }
    .dynamicTypeSize(.accessibility5)
}
