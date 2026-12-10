import Foundation

/// Raw takes are kept after export so an album can be re-edited and exported again (brief §6.8).
/// After the days set under Settings → Storage, the app offers to move them to the Trash; the
/// album files, `session.json` and the history entry stay, and the iPod copy can still be
/// regenerated from the master.
public enum TakeCleanup {
    /// True when the session was exported and its newest export is older than `keepDays`.
    public static func isDue(_ session: RecordingSession, keepDays: Int, now: Date = Date()) -> Bool {
        guard let last = session.exports?.last?.exportedAt else { return false }
        return now.timeIntervalSince(last) >= Double(max(0, keepDays)) * 86_400
    }

    /// Sessions whose raw takes are due for cleanup and still on disk, oldest export first.
    public static func due(_ sessions: [RecordingSession], store: SessionStore, keepDays: Int,
                           now: Date = Date()) -> [RecordingSession] {
        sessions
            .filter { isDue($0, keepDays: keepDays, now: now) && store.rawTakeBytes(of: $0) > 0 }
            .sorted { ($0.exports?.last?.exportedAt ?? .distantPast) < ($1.exports?.last?.exportedAt ?? .distantPast) }
    }
}

extension SessionStore {
    /// Every take's audio and analysis file that is still on disk, superseded takes included.
    public func rawTakeFiles(of session: RecordingSession) -> [URL] {
        session.takes
            .flatMap { [url($0.audioFile, in: session), url($0.featuresFile, in: session)] }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func rawTakeBytes(of session: RecordingSession) -> Int64 {
        rawTakeFiles(of: session).reduce(0) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return total + Int64(size)
        }
    }

    /// True while every take's audio is on disk, so the album can be edited and exported again.
    public func hasRawTakes(_ session: RecordingSession) -> Bool {
        !session.takes.isEmpty && session.takes.allSatisfy {
            FileManager.default.fileExists(atPath: url($0.audioFile, in: session).path)
        }
    }

    /// Moves the session's raw takes to the Trash (recoverable from there) and records when.
    /// Returns the bytes freed. `remove` is replaceable for tests.
    @discardableResult
    public func removeRawTakes(of session: inout RecordingSession, now: Date = Date(),
                               remove: (URL) throws -> Void = SessionStore.moveToTrash) throws -> Int64 {
        let files = rawTakeFiles(of: session)
        let bytes = rawTakeBytes(of: session)
        for file in files { try remove(file) }
        session.rawTakesRemovedAt = now
        try save(session)
        return bytes
    }

    public static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}
