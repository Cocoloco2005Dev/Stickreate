import SwiftUI

/// "Sound (beta)" settings section (spec 5.9).
///
/// The only control is the maximum length. The footer states the honest state of
/// the feature: the pack format can't carry audio yet.
struct SoundSettingsSection: View {
    @Bindable private var settings = SettingsStore.shared

    var body: some View {
        Section {
            Picker("Maximum Sound Length", selection: $settings.soundMaxLength) {
                ForEach(SettingsStore.soundLengthChoices, id: \.self) { seconds in
                    Text("\(seconds) s").tag(seconds)
                }
            }
            .accessibilityIdentifier("settings.soundMaxLength")
        } header: {
            Text("Sound (beta)")
        } footer: {
            Text("Caps the sound attached to an animated sticker. Pack files can't carry audio yet, so the sound is saved as a companion file and plays where supported.")
        }
    }
}
