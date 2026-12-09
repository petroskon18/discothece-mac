import Foundation

public enum AppInfo {
    /// Shown to users. Bundle and code identifiers stay ASCII ("Discothece").
    public static let displayName = "Discothēcē"
    public static let bundleIdentifier = "app.discothece.mac"
    public static let repositoryURL = "https://github.com/petroskon18/discothece-mac"

    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }
}
