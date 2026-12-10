import AppKit
import DiscotheceCore
import SwiftUI

// The three setup parts, shared by the Setup screen and the Settings window.

// MARK: - Discogs account

struct DiscogsAccountForm: View {
    @Environment(AppModel.self) private var model
    @State private var username = ""
    @State private var token = ""
    @State private var showTokenEntry = false

    var body: some View {
        switch model.account {
        case let .signedIn(name):
            LabeledContent("Discogs account") {
                HStack {
                    Text(name).font(Theme.mono(13))
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Theme.brass)
                        .accessibilityLabel("Signed in")
                }
            }
            HStack {
                Button("Check again") { Task { await model.recheckAccount() } }
                Button("Sign out", role: .destructive) { model.signOut() }
            }
            Text(model.signedInWithOAuth
                 ? "Signed in with Discogs. The sign-in is kept in your Mac's Keychain; you can revoke it on discogs.com under Settings → Applications."
                 : "Signed in with a personal token, kept in your Mac's Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            if model.appKeys != nil {
                Text("Discogs opens in a secure sheet. Sign in there if you need to, and allow Discothēcē to use your account. Your password is never seen by the app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if model.account == .checking { ProgressView().controlSize(.small) }
                    Button("Sign in with Discogs") { Task { await model.signInWithDiscogs() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.account == .checking)
                        .keyboardShortcut(.defaultAction)
                }
                DisclosureGroup("Use a personal token instead", isExpanded: $showTokenEntry) { tokenEntry }
            } else {
                tokenEntry
            }
            if case let .failed(message) = model.account {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.accentText)
            }
        }
    }

    @ViewBuilder
    private var tokenEntry: some View {
        TextField("Discogs username", text: $username, prompt: Text("Your Discogs username"))
            .textContentType(.username)
        SecureField("Personal access token", text: $token, prompt: Text("Paste the token"))
        Text("On discogs.com, open **Settings → Developers** and press **Generate new token**. The token is checked with Discogs, then kept in your Mac's Keychain.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Link("Open Discogs developer settings", destination: URL(string: "https://www.discogs.com/settings/developers")!)
                .foregroundStyle(Theme.accentText)
            Spacer()
            if model.appKeys == nil, model.account == .checking { ProgressView().controlSize(.small) }
            Button("Check and save") {
                Task { await model.signIn(username: username, token: token) }
            }
            .disabled(token.isEmpty || model.account == .checking)
        }
    }
}

// MARK: - FFmpeg

struct FFmpegStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.tools {
        case .checking:
            HStack {
                ProgressView().controlSize(.small)
                Text("Looking for FFmpeg…")
            }
        case let .found(tools):
            LabeledContent("FFmpeg") {
                Text("\(tools.version) · \(sourceName(tools.source))")
                    .font(Theme.mono(12))
            }
            LabeledContent("Location") {
                Text(tools.ffmpeg.deletingLastPathComponent().path)
                    .font(Theme.mono(12))
                    .textSelection(.enabled)
            }
            check(tools.ffprobe != nil, "ffprobe, to check chapters after export")
            check(tools.hasALAC, "ALAC encoder, for the lossless master")
            check(tools.hasLoudnessFilters, "Loudness measurement (EBU R128)")
            check(tools.hasAudioToolboxAAC,
                  tools.hasAudioToolboxAAC
                      ? "Apple AAC encoder (aac_at), for the iPod copy"
                      : "Apple AAC encoder missing: the iPod copy will use FFmpeg's own AAC encoder with noise substitution off")
            if !tools.hasSoxr {
                Text("This build has no SoX resampler, so the iPod copy is converted to 44.1 kHz with FFmpeg's own high-quality resampler.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Check again") { Task { await model.checkTools() } }
        case .missing:
            Label("FFmpeg isn't installed", systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.accentText)
            Text("Discothēcē uses FFmpeg to build the album files. During development, install it with Homebrew in Terminal:")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("brew install ffmpeg")
                    .font(Theme.mono(13))
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.paperRaised, in: RoundedRectangle(cornerRadius: 4))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install ffmpeg", forType: .string)
                }
                .controlSize(.small)
            }
            Button("Check again") { Task { await model.checkTools() } }
        }
    }

    private func check(_ ok: Bool, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Theme.brass : Color.orange)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
        .accessibilityValue(ok ? Text("Available") : Text("Missing"))
    }

    private func sourceName(_ source: FFmpegTools.Source) -> String {
        switch source {
        case .bundled: return String(localized: "bundled")
        case .homebrew: return "Homebrew"
        case .other: return String(localized: "other")
        }
    }
}

// MARK: - Audio input

struct AudioInputForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Text("A turntable needs a **phono preamp** (built into the turntable, or a separate box) before it reaches your Mac. Most Macs have no line-in, so connect the preamp through a USB audio interface or use a USB phono preamp.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        Picker("Input", selection: $model.selectedDeviceUID) {
            if model.selectedDeviceUID != nil, model.selectedDevice == nil {
                Text("Not connected").tag(model.selectedDeviceUID)
            }
            ForEach(model.devices) { device in
                Text(device.name).tag(Optional(device.uid))
            }
        }

        if let device = model.selectedDevice {
            if device.channelPairs.count > 1 {
                Picker("Channels", selection: $model.firstChannel) {
                    ForEach(device.channelPairs, id: \.self) { first in
                        Text("\(first + 1)–\(first + 2)").tag(first)
                    }
                }
            }
            LabeledContent("Format") {
                Text(formatDescription(device))
                    .font(Theme.mono(12))
            }
            if device.inputChannels < 2 {
                Label("This input is mono. Records are always captured in stereo, so choose a stereo input.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.accentText)
            } else if AppModel.looksLikeMicrophone(device) {
                Label("This is a microphone, not a line input.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        } else if model.devices.isEmpty {
            Text("No audio inputs found. Connect your USB interface or phono preamp.")
                .foregroundStyle(.secondary)
        }

        permissionAndMeter
    }

    @ViewBuilder
    private var permissionAndMeter: some View {
        switch model.micPermission {
        case .denied:
            Label("Discothēcē isn't allowed to use audio inputs.", systemImage: "lock")
            Button("Open Privacy & Security Settings") { model.openMicrophonePrivacySettings() }
        case .undetermined, .granted:
            HStack {
                Text("Level")
                Spacer()
                if model.monitor.isRunning {
                    Button("Stop listening") { model.stopListening() }
                } else {
                    Button("Listen") { Task { await model.startListening() } }
                        .disabled(model.selectedDevice == nil)
                }
            }
            if model.micPermission == .undetermined && !model.monitor.isRunning {
                Text("macOS will ask you to allow access to audio inputs the first time.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            LevelMeterView(left: model.monitor.left, right: model.monitor.right) {
                model.monitor.resetClip()
            }
            .opacity(model.monitor.isRunning ? 1 : 0.5)
            if model.monitor.isRunning {
                Text("Play a loud passage: peaks should sit around −6 dBFS and never reach 0.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let error = model.monitor.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.accentText)
            }
        }
    }

    private func formatDescription(_ device: AudioInputDevice) -> String {
        let channels = device.inputChannels == 1 ? String(localized: "mono") : String(localized: "\(device.inputChannels) channels")
        if device.supports96k {
            return String(localized: "\(channels) · records at 96 kHz")
        }
        let best = device.availableSampleRates.max() ?? device.nominalSampleRate
        return String(localized: "\(channels) · records at \(Self.khz(best)) kHz, the most this input offers")
    }

    static func khz(_ rate: Double) -> String {
        rate.truncatingRemainder(dividingBy: 1000) == 0 ? String(Int(rate / 1000)) : String(format: "%.1f", rate / 1000)
    }
}

// MARK: - Export

struct ExportSettingsForm: View {
    @AppStorage(SettingsKey.outputFolderPath) private var outputFolder = SettingsDefault.outputFolder.path
    @AppStorage(SettingsKey.addToAppleMusic) private var addToMusic = SettingsDefault.addToAppleMusic
    @AppStorage(SettingsKey.makeLosslessMaster) private var makeMaster = SettingsDefault.makeLosslessMaster
    @AppStorage(SettingsKey.keepRunoutGroove) private var keepRunout = SettingsDefault.keepRunoutGroove
    @AppStorage(SettingsKey.loudnessTargetLUFS) private var loudness = SettingsDefault.loudnessTargetLUFS
    @AppStorage(SettingsKey.keepRawTakesDays) private var keepDays = SettingsDefault.keepRawTakesDays
    @AppStorage(SettingsKey.writeCueSheet) private var writeCue = SettingsDefault.writeCueSheet
    @AppStorage(SettingsKey.digitizedFieldName) private var fieldName = SettingsDefault.digitizedFieldName

    var body: some View {
        Section("Album files") {
            LabeledContent("Folder") {
                HStack {
                    Text((outputFolder as NSString).abbreviatingWithTildeInPath)
                        .font(Theme.mono(12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…", action: chooseFolder)
                }
            }
            Toggle(isOn: $makeMaster) {
                Text("Make a lossless master (ALAC)")
                Text(makeMaster
                     ? "An ALAC .m4a at the recording's full quality, about 1 GB per LP, next to the iPod copy."
                     : "Only the iPod copy is made. The raw recordings are still kept for the days set under Storage.")
            }
            Toggle("Add the iPod copy to Apple Music", isOn: $addToMusic)
            Toggle(isOn: $keepRunout) {
                Text("Keep run-out groove (2 s)")
                Text("End each side with about one turn of the run-out groove instead of the fade. You can change this per album in the editor.")
            }
        }
        Section("iPod copy") {
            Stepper(value: $loudness, in: -23...(-12), step: 1) {
                LabeledContent("Loudness target") {
                    Text("\(Int(loudness)) LUFS".replacingOccurrences(of: "-", with: "−")).font(Theme.mono(12))
                }
            }
            Text("One fixed gain for the whole album, never past −1 dBTP. No compression or limiting. The lossless master, if made, is never changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle(isOn: $writeCue) {
                Text("Write a .cue sheet for Rockbox")
                Text("A track list next to the .m4b for iPods running Rockbox. Not yet tried on Rockbox; the stock iPod uses the chapters and ignores it.")
            }
        }
        Section("Discogs") {
            TextField("Custom field", text: $fieldName)
            Text("The collection notes field that gets today's date after an export.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Section("Storage") {
            Stepper(value: $keepDays, in: 1...365) {
                LabeledContent("Keep raw recordings") {
                    Text("\(keepDays) days").font(Theme.mono(12))
                }
            }
            Text("The side recordings are kept after export so you can move track marks and export again. This many days after an album's last export, History offers to move them to the Trash. Nothing is deleted without asking.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: outputFolder)
        panel.prompt = String(localized: "Use this folder")
        if panel.runModal() == .OK, let url = panel.url {
            outputFolder = url.path
        }
    }
}

// MARK: - Digitized field

/// Brief §6.1: find the collection notes field that records when a record was digitized. The
/// Discogs API can't create fields, so if it's missing, explain how to add it on the website.
struct DigitizedFieldForm: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.digitizedFieldName) private var fieldName = SettingsDefault.digitizedFieldName

    var body: some View {
        let library = model.library
        if library.snapshot == nil {
            Text("Sign in first: the field is checked when your collection comes in.")
                .foregroundStyle(.secondary)
        } else {
            switch library.digitizedField {
            case let .found(field):
                LabeledContent("Field") {
                    HStack {
                        Text("“\(field.name.trimmingCharacters(in: .whitespaces))”").font(Theme.mono(13))
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.brass)
                            .accessibilityLabel("Found")
                    }
                }
                Text("After each export, Discothēcē writes the date into this field on Discogs. Nothing else in your collection is changed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case let .wrongType(field):
                Label("“\(field.name)” is a dropdown field. It needs to be a text field to hold a date.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.accentText)
                instructions
            case .missing:
                Label("Your collection has no field called “\(fieldName)” yet.", systemImage: "info.circle")
                instructions
            }
            HStack {
                Spacer()
                if library.isCheckingField { ProgressView().controlSize(.small) }
                Button("Check again") { Task { await model.recheckDigitizedField() } }
                    .disabled(library.isCheckingField)
            }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Discogs only lets you add it on the website:")
            Text("1. On discogs.com, open **Manage Custom Fields** (link below).")
            Text("2. Press **Add Field**, name it **\(fieldName)** and set the type to **Text Area**.")
            Text("3. Press **Save Changes**, then come back here and press **Check again**.")
            Link("Open Manage Custom Fields on Discogs",
                 destination: URL(string: "https://www.discogs.com/settings/collection-fields")!)
                .foregroundStyle(Theme.accentText)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
