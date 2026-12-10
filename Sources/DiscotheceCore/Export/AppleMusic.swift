import Foundation

/// Adding the iPod copy to Apple Music (brief §6.7 step 10): by AppleScript, or, if Music can't be
/// scripted, by copying into Music's "Automatically Add to Music" folder.
public enum AppleMusic {
    /// The AppleScript that adds one file. The path is escaped for an AppleScript string literal.
    public static func addScript(for file: URL) -> String {
        let path = file.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "Music"
            set added to add (POSIX file "\(path)")
            return name of added
        end tell
        """
    }

    /// Finds the "Automatically Add to Music" folder inside the Music library, wherever it is.
    /// Its name is localised on disk as "Automatically Add to Music.localized".
    public static func autoAddFolder(musicFolder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music", isDirectory: true)) -> URL? {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: musicFolder, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in walker {
            // The folder lives at most a few levels down (Music/Media.localized/…); don't walk the library.
            if walker.level > 3 { walker.skipDescendants(); continue }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else { continue }
            if url.lastPathComponent.hasPrefix("Automatically Add to Music") { return url }
        }
        return nil
    }

    /// Copies the file into the auto-add folder; Music picks it up and moves it into its library.
    public static func copyToAutoAddFolder(_ file: URL, musicFolder: URL? = nil) throws -> URL {
        let folder = musicFolder.map { autoAddFolder(musicFolder: $0) } ?? autoAddFolder()
        guard let folder else { throw AppleMusicError.noAutoAddFolder }
        let destination = folder.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: file, to: destination)
        return destination
    }
}

public enum AppleMusicError: LocalizedError, Equatable {
    case notAllowed
    case scriptFailed(String)
    case noAutoAddFolder

    public var errorDescription: String? {
        switch self {
        case .notAllowed:
            String(localized: "Discothēcē isn't allowed to control Music. Turn it on in System Settings → Privacy & Security → Automation.")
        case let .scriptFailed(message):
            String(localized: "Music didn't add the file: \(message)")
        case .noAutoAddFolder:
            String(localized: "Couldn't find Music's “Automatically Add to Music” folder. Open Music once, or drag the .m4b into it yourself.")
        }
    }
}
