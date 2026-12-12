import Foundation
import Testing
@testable import DiscotheceCore

@Suite struct WriteBackTests {
    func queue() -> (WriteBackQueue, URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("writeback-\(UUID().uuidString).json")
        return (WriteBackQueue(file: file), file)
    }

    func client(_ stub: StubURLProtocol.Stub) -> DiscogsClient {
        DiscogsClient(token: "t", session: stub.session, limiter: RateLimiter(now: { 0 }, sleep: { _ in }), maxRetries: 0)
    }

    let job = WriteBackJob(instanceId: 7, releaseId: 42, title: "Ride Lonesome", value: "2026-12-10",
                           createdAt: Date(timeIntervalSince1970: 1_000))

    @Test func writesTheFieldInTheCopysCurrentFolder() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        let stub = StubURLProtocol.make([
            .init(status: 200, body: #"{"releases": [{"instance_id": 6, "folder_id": 1}, {"instance_id": 7, "folder_id": 33}]}"#),
            .init(status: 204),
        ])
        let outcomes = await q.process(client: client(stub), username: "someone", fieldId: 5,
                                       now: Date(timeIntervalSince1970: 2_000))
        #expect(outcomes == [.written(job)])
        #expect(await q.pending.isEmpty)
        #expect(stub.seen.count == 2)
        #expect(stub.seen[0].url?.path == "/users/someone/collection/releases/42")
        let post = stub.seen[1]
        #expect(post.httpMethod == "POST")
        #expect(post.url?.path == "/users/someone/collection/folders/33/releases/42/instances/7/fields/5")
        #expect(post.url?.query == "value=2026-12-10")
    }

    @Test func networkFailuresBackOffAndSurviveRelaunch() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        let stub = StubURLProtocol.make([.init(status: 503, body: #"{"message": "Service Unavailable"}"#)])
        let now = Date(timeIntervalSince1970: 2_000)
        let outcomes = await q.process(client: client(stub), username: "someone", fieldId: 5, now: now)
        guard case let .deferred(deferred) = outcomes.first else { Issue.record("not deferred"); return }
        #expect(deferred.attempts == 1)
        #expect(deferred.nextAttempt == now.addingTimeInterval(60))
        #expect(deferred.lastError != nil)

        // Not due yet: nothing is sent.
        let quiet = StubURLProtocol.make([])
        #expect(await q.process(client: client(quiet), username: "someone", fieldId: 5, now: now).isEmpty)
        #expect(quiet.seen.isEmpty)

        // A new queue reads the same file (the app was quit).
        let reopened = WriteBackQueue(file: file)
        #expect(await reopened.pending.map(\.attempts) == [1])
    }

    @Test func aCopyThatsGoneIsDropped() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        let stub = StubURLProtocol.make([.init(status: 200, body: #"{"releases": [{"instance_id": 6, "folder_id": 1}]}"#)])
        let outcomes = await q.process(client: client(stub), username: "someone", fieldId: 5, now: Date())
        guard case .dropped = outcomes.first else { Issue.record("not dropped"); return }
        #expect(await q.pending.isEmpty)
        #expect(stub.seen.count == 1)   // nothing written
    }

    @Test func aMissingFieldWaitsWithoutCallingDiscogs() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        let stub = StubURLProtocol.make([])
        let outcomes = await q.process(client: client(stub), username: "someone", fieldId: nil, now: Date())
        guard case let .deferred(j) = outcomes.first else { Issue.record("not deferred"); return }
        #expect(j.attempts == 0)
        #expect(stub.seen.isEmpty)
    }

    @Test func reExportReplacesTheDate() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        var later = job
        later.value = "2026-12-11"
        try await q.enqueue(later)
        #expect(await q.pending.map(\.value) == ["2026-12-11"])
    }

    @Test func aReExportDuringARequestIsNotLost() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        // While the first date is out, a re-export queues a newer one for the same copy.
        let later = WriteBackJob(instanceId: 7, releaseId: 42, title: "Ride Lonesome", value: "2026-12-11",
                                 createdAt: Date(timeIntervalSince1970: 5_000))
        try await q.enqueue(later)
        await q.apply(.written(job))
        #expect(await q.pending == [later])
        var failed = job
        failed.attempts = 1
        await q.apply(.deferred(failed))
        #expect(await q.pending == [later])
    }

    @Test func aMissingFieldOnAnExistingCopyIsKept() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        try await q.enqueue(job)
        let stub = StubURLProtocol.make([
            .init(status: 200, body: #"{"releases": [{"instance_id": 7, "folder_id": 33}]}"#),
            .init(status: 404, body: #"{"message": "The requested resource was not found."}"#),
        ])
        let outcomes = await q.process(client: client(stub), username: "someone", fieldId: 5, now: Date())
        guard case let .fieldNotFound(j) = outcomes.first else { Issue.record("not kept"); return }
        #expect(j.attempts == 1)
        #expect(await q.pending.count == 1)
    }

    @Test func anotherAccountsJobsWait() async throws {
        let (q, file) = queue()
        defer { try? FileManager.default.removeItem(at: file) }
        var theirs = job
        theirs.username = "Someone"
        try await q.enqueue(theirs)
        let stub = StubURLProtocol.make([])
        #expect(await q.process(client: client(stub), username: "other", fieldId: 5, now: Date()).isEmpty)
        #expect(stub.seen.isEmpty)
        #expect(await q.pending(for: "other").isEmpty)
        #expect(await q.pending(for: "someone") == [theirs])
        #expect(await q.pending.count == 1)
    }

    @Test func backoffDoublesUpToAnHour() {
        #expect(WriteBackQueue.backoff(attempts: 1) == 60)
        #expect(WriteBackQueue.backoff(attempts: 3) == 240)
        #expect(WriteBackQueue.backoff(attempts: 20) == 3600)
    }

    @Test func digitizedDateIsTheLocalCalendarDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Athens")!
        // 23:30 UTC on 9 Dec is already 10 Dec in Athens.
        #expect(digitizedDate(Date(timeIntervalSince1970: 1_796_859_000), calendar: cal) == "2026-12-10")
    }

    @Test func snapshotShowsTheNewValue() {
        let snap = CollectionSnapshot(username: "u", items: [
            CollectionItem(releaseId: 42, instanceId: 7, folderId: 1, basic: BasicInformation(id: 42, title: "T"),
                           notes: [FieldNote(fieldId: 5, value: "old"), FieldNote(fieldId: 1, value: "Mint")]),
        ], fields: [], syncedAt: Date())
        let updated = snap.settingNote(instanceId: 7, fieldId: 5, value: "2026-12-10")
        #expect(updated.items[0].note(5) == "2026-12-10")
        #expect(updated.items[0].note(1) == "Mint")
    }
}

@Suite struct AppleMusicTests {
    @Test func scriptEscapesThePath() {
        let script = AppleMusic.addScript(for: URL(fileURLWithPath: "/Music/Say \"Hi\" \\ Ψ.m4b"))
        #expect(script.contains(#"POSIX file "/Music/Say \"Hi\" \\ Ψ.m4b""#))
    }

    @Test func findsTheAutoAddFolderWhereverItIs() throws {
        let music = FileManager.default.temporaryDirectory.appendingPathComponent("music-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: music) }
        let auto = music.appendingPathComponent("Music/Media.localized/Automatically Add to Music.localized")
        try FileManager.default.createDirectory(at: auto, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: music.appendingPathComponent("Music/Media.localized/Music/Some Artist"),
                                                withIntermediateDirectories: true)
        #expect(AppleMusic.autoAddFolder(musicFolder: music)?.lastPathComponent == "Automatically Add to Music.localized")

        let file = music.appendingPathComponent("a.m4b")
        try Data([1, 2, 3]).write(to: file)
        let copied = try AppleMusic.copyToAutoAddFolder(file, musicFolder: music)
        #expect(FileManager.default.fileExists(atPath: copied.path))
        #expect(FileManager.default.fileExists(atPath: file.path))   // the export folder keeps its copy
    }

    @Test func noAutoAddFolderIsAnError() {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("nomusic-\(UUID().uuidString)")
        #expect(throws: AppleMusicError.noAutoAddFolder) {
            try AppleMusic.copyToAutoAddFolder(URL(fileURLWithPath: "/x.m4b"), musicFolder: empty)
        }
    }
}
