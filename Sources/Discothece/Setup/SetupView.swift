import DiscotheceCore
import SwiftUI

/// First-run setup: Discogs account, FFmpeg, the Digitized field, audio input.
struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                step(1, "Your Discogs account", done: isSignedIn) { DiscogsAccountForm() }
                step(2, "FFmpeg", done: hasTools) { FFmpegStatusView() }
                step(3, "Digitized field", done: model.library.digitizedFieldId != nil) { DigitizedFieldForm() }
                step(4, "Audio input", done: model.selectedDevice != nil && model.selectedDevice!.inputChannels >= 2) {
                    AudioInputForm()
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onDisappear { model.stopListening() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Set up Discothēcē")
                .font(Theme.serif(34))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text("four things, then your records")
                .font(Theme.mono(13))
                .foregroundStyle(Theme.inkSoft)
        }
    }

    private var isSignedIn: Bool {
        if case .signedIn = model.account { return true }
        return false
    }

    private var hasTools: Bool {
        if case let .found(tools) = model.tools { return tools.isUsable }
        return false
    }

    private func step<Content: View>(_ number: Int, _ title: LocalizedStringKey, done: Bool,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)")
                    .font(Theme.mono(13, medium: true))
                    .foregroundStyle(Theme.inkSoft)
                Text(title)
                    .font(Theme.serif(20, weight: 600))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if done {
                    Label("Done", systemImage: "checkmark.seal.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Theme.brass)
                        .font(.title3)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(done ? Text("Done") : Text("To do"))

            Form { content() }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -20)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
