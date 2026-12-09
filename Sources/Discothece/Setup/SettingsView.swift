import DiscotheceCore
import SwiftUI

/// The Settings window (⌘,).
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Form {
                Section { DiscogsAccountForm() }
                Section("Digitized field") { DigitizedFieldForm() }
            }
                .formStyle(.grouped)
                .tabItem { Label("Discogs", systemImage: "person.crop.circle") }
            Form { AudioInputForm() }
                .formStyle(.grouped)
                .tabItem { Label("Audio", systemImage: "waveform") }
                .onDisappear { model.stopListening() }
            Form { ExportSettingsForm() }
                .formStyle(.grouped)
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
            Form { FFmpegStatusView() }
                .formStyle(.grouped)
                .tabItem { Label("FFmpeg", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 560, height: 520)
    }
}
