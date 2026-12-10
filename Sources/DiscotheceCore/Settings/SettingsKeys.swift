import Foundation

/// UserDefaults keys and defaults. Nothing here is secret; the Discogs token lives in the Keychain.
/// Everything owner-specific is a setting, with the defaults from the build brief.
public enum SettingsKey {
    public static let discogsUsername = "discogs.username"
    /// True when the saved sign-in is OAuth ("Sign in with Discogs"); only for wording, not a secret.
    public static let discogsSignedInWithOAuth = "discogs.signedInWithOAuth"
    public static let digitizedFieldName = "discogs.digitizedFieldName"
    public static let inputDeviceUID = "audio.inputDeviceUID"
    /// Zero-based index of the left channel of the stereo pair (0 = channels 1–2).
    public static let inputFirstChannel = "audio.inputFirstChannel"
    public static let outputFolderPath = "export.outputFolder"
    public static let addToAppleMusic = "export.addToAppleMusic"
    /// Off: export makes only the iPod copy, no ALAC master.
    public static let makeLosslessMaster = "export.makeLosslessMaster"
    public static let keepRunoutGroove = "export.keepRunoutGroove"
    public static let loudnessTargetLUFS = "export.loudnessTargetLUFS"
    public static let keepRawTakesDays = "storage.keepRawTakesDays"
    /// Also write a Rockbox `.cue` sheet next to the iPod copy.
    public static let writeCueSheet = "export.writeCueSheet"
}

public enum SettingsDefault {
    public static let digitizedFieldName = "Digitized"
    public static let addToAppleMusic = true
    public static let makeLosslessMaster = true
    public static let keepRunoutGroove = false
    public static let loudnessTargetLUFS = -16.0
    public static let truePeakCeiling = -1.0
    public static let keepRawTakesDays = 30
    public static let writeCueSheet = false

    /// `~/Music/Discothēcē`
    public static var outputFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music", isDirectory: true)
            .appendingPathComponent(AppInfo.displayName, isDirectory: true)
    }

    public static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            SettingsKey.digitizedFieldName: digitizedFieldName,
            SettingsKey.inputFirstChannel: 0,
            SettingsKey.outputFolderPath: outputFolder.path,
            SettingsKey.addToAppleMusic: addToAppleMusic,
            SettingsKey.makeLosslessMaster: makeLosslessMaster,
            SettingsKey.keepRunoutGroove: keepRunoutGroove,
            SettingsKey.loudnessTargetLUFS: loudnessTargetLUFS,
            SettingsKey.keepRawTakesDays: keepRawTakesDays,
            SettingsKey.writeCueSheet: writeCueSheet,
        ])
    }
}
