import Foundation
import Testing
@testable import DiscotheceCore

@Suite struct TakeCleanupTests {
    let day: Double = 86_400
    let now = Date(timeIntervalSince1970: 100 * 86_400)

    func store() -> SessionStore {
        SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("discothece-cleanup-\(UUID())"))
    }

    func exported(daysAgo: Double?) -> RecordingSession {
        var session = exportSession()
        if let daysAgo {
            session.exports = [ExportRecord(exportedAt: now.addingTimeInterval(-daysAgo * day), folder: URL(fileURLWithPath: "/a"),
                                            master: nil, ipod: URL(fileURLWithPath: "/a/x.m4b"), chapters: [], duration: 18,
                                            gainDB: 0, measuredLUFS: -16, encoder: "aac_at")]
        }
        return session
    }

    /// Writes the session's take files with the given sizes.
    func writeTakes(_ session: RecordingSession, in store: SessionStore, bytes: Int = 1_000) throws {
        try FileManager.default.createDirectory(at: store.folder(for: session.instanceId), withIntermediateDirectories: true)
        for take in session.takes {
            try Data(count: bytes).write(to: store.url(take.audioFile, in: session))
            try Data(count: 10).write(to: store.url(take.featuresFile, in: session))
        }
        try store.save(session)
    }

    @Test func dueOnlyAfterTheKeepPeriodFromTheLastExport() {
        #expect(!TakeCleanup.isDue(exported(daysAgo: nil), keepDays: 30, now: now))
        #expect(!TakeCleanup.isDue(exported(daysAgo: 29.9), keepDays: 30, now: now))
        #expect(TakeCleanup.isDue(exported(daysAgo: 30), keepDays: 30, now: now))

        var reexported = exported(daysAgo: 60)
        reexported.exports?.append(ExportRecord(exportedAt: now.addingTimeInterval(-2 * day), folder: URL(fileURLWithPath: "/a"),
                                                master: nil, ipod: URL(fileURLWithPath: "/a/x.m4b"), chapters: [],
                                                duration: 18, gainDB: 0, measuredLUFS: -16, encoder: "aac_at"))
        #expect(!TakeCleanup.isDue(reexported, keepDays: 30, now: now))
    }

    @Test func listsOnlyDueSessionsThatStillHaveTakes() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let old = exported(daysAgo: 45)
        try writeTakes(old, in: store)
        var recent = exported(daysAgo: 3)
        recent.instanceId = 8
        try writeTakes(recent, in: store)
        var gone = exported(daysAgo: 90)
        gone.instanceId = 9  // no files on disk

        let due = TakeCleanup.due([recent, gone, old], store: store, keepDays: 30, now: now)
        #expect(due.map(\.instanceId) == [7])
        #expect(store.rawTakeBytes(of: old) == 2 * 1_010)
    }

    @Test func removingTakesKeepsTheSessionAndRecordsWhen() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        var session = exported(daysAgo: 40)
        // A superseded take of side A is cleaned up too.
        session.takes.insert(Take(id: UUID(), sideId: session.sides[0].id, audioFile: "a-old.caf", featuresFile: "a-old.hops",
                                  sampleRate: 96_000, frames: 1, clippedBlocks: 0, interrupted: true, recordedAt: now,
                                  analysis: nil), at: 0)
        try writeTakes(session, in: store)
        #expect(store.hasRawTakes(session))

        var removed: [String] = []
        let freed = try store.removeRawTakes(of: &session, now: now) { url in
            removed.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        }
        #expect(freed == 3 * 1_010)
        #expect(Set(removed) == ["a-old.caf", "a-old.hops", "a.caf", "a.hops", "b.caf", "b.hops"])
        #expect(!store.hasRawTakes(session))
        #expect(store.rawTakeBytes(of: session) == 0)

        let loaded = try #require(store.load(instanceId: session.instanceId))
        #expect(loaded.rawTakesRemovedAt == now)
        #expect(loaded.exports?.count == 1)
        #expect(loaded.takes.count == 3)
    }
}
