import Foundation

/// A pending "Digitized = date" for one collection copy (brief §6.7 step 11). Kept on disk until
/// Discogs confirms it, so an export never waits on the network and nothing is lost offline.
public struct WriteBackJob: Codable, Sendable, Equatable, Identifiable {
    public var instanceId: Int
    public var releaseId: Int
    public var title: String
    /// ISO date, e.g. "2026-12-10".
    public var value: String
    public var createdAt: Date
    public var attempts: Int
    public var lastError: String?
    public var nextAttempt: Date
    /// The Discogs account the copy belongs to (nil in queues saved before 1.0.1: any account).
    public var username: String?

    public var id: Int { instanceId }

    public init(instanceId: Int, releaseId: Int, title: String, value: String, username: String? = nil,
                createdAt: Date = Date()) {
        self.instanceId = instanceId
        self.username = username
        self.releaseId = releaseId
        self.title = title
        self.value = value
        self.createdAt = createdAt
        attempts = 0
        lastError = nil
        nextAttempt = createdAt
    }
}

public enum WriteBackOutcome: Sendable, Equatable {
    case written(WriteBackJob)
    /// Will be tried again at `job.nextAttempt`.
    case deferred(WriteBackJob)
    /// Given up: the copy is no longer in the collection.
    case dropped(WriteBackJob, reason: String)
    /// The copy is there but Discogs didn't find the field id: the field was probably deleted or
    /// recreated. Kept like `deferred`; the caller should look the field up again.
    case fieldNotFound(WriteBackJob)

    public var job: WriteBackJob {
        switch self {
        case let .written(j), let .deferred(j), let .dropped(j, _), let .fieldNotFound(j): j
        }
    }
}

extension WriteBackJob {
    /// The same request: a re-export that replaced the job while it was being sent is another one.
    func isSameRequest(as other: WriteBackJob) -> Bool {
        instanceId == other.instanceId && createdAt == other.createdAt && value == other.value
    }

    func belongs(to account: String) -> Bool {
        username.map { $0.caseInsensitiveCompare(account) == .orderedSame } ?? true
    }
}

/// Today as the `Digitized` value: the local calendar date, `YYYY-MM-DD`.
public func digitizedDate(_ date: Date = Date(), calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

public actor WriteBackQueue {
    public let file: URL
    private var jobs: [WriteBackJob]
    private var processing = false

    public static var defaultFile: URL {
        SessionStore.defaultRoot.deletingLastPathComponent().appendingPathComponent("discogs-writeback.json")
    }

    public init(file: URL = WriteBackQueue.defaultFile) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        jobs = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([WriteBackJob].self, from: $0) } ?? []
    }

    public var pending: [WriteBackJob] { jobs }

    /// Adds or replaces the job for this copy (a re-export only needs the newest date).
    public func enqueue(_ job: WriteBackJob) throws {
        jobs.removeAll { $0.instanceId == job.instanceId }
        jobs.append(job)
        try save()
    }

    public func remove(instanceId: Int) throws {
        jobs.removeAll { $0.instanceId == instanceId }
        try save()
    }

    /// Makes every job due now (the owner pressed "Try again").
    public func retryNow(now: Date = Date()) throws {
        for i in jobs.indices { jobs[i].nextAttempt = now }
        try save()
    }

    /// Jobs for `username` (and older ones saved without an account).
    public func pending(for username: String) -> [WriteBackJob] { jobs.filter { $0.belongs(to: username) } }

    /// Sends every due job of `username`, one after another (the client's rate limiter paces them).
    /// `fieldId` nil means the Discogs field doesn't exist yet: jobs wait without counting attempts.
    /// Jobs of another account wait until that account signs in again.
    public func process(client: DiscogsClient, username: String, fieldId: Int?, now: Date = Date()) async -> [WriteBackOutcome] {
        guard !processing else { return [] }
        processing = true
        defer { processing = false }
        var outcomes: [WriteBackOutcome] = []
        for job in jobs where job.nextAttempt <= now && job.belongs(to: username) {
            let outcome = await send(job, client: client, username: username, fieldId: fieldId, now: now)
            apply(outcome)
            outcomes.append(outcome)
        }
        try? save()
        return outcomes
    }

    /// Records what happened to one sent job. The actor takes other calls while a request is out,
    /// so a re-export may have replaced the job meanwhile: that newer one survives whatever
    /// happened to the one that was sent.
    func apply(_ outcome: WriteBackOutcome) {
        switch outcome {
        case let .written(j), let .dropped(j, _):
            jobs.removeAll { $0.isSameRequest(as: j) }
        case let .deferred(j), let .fieldNotFound(j):
            if let i = jobs.firstIndex(where: { $0.isSameRequest(as: j) }) { jobs[i] = j }
        }
    }

    func send(_ job: WriteBackJob, client: DiscogsClient, username: String, fieldId: Int?, now: Date) async -> WriteBackOutcome {
        var job = job
        guard let fieldId else {
            job.lastError = String(localized: "There's no “Digitized” field on Discogs yet.")
            job.nextAttempt = now.addingTimeInterval(15 * 60)
            return .deferred(job)
        }
        let gone = String(localized: "“\(job.title)” is no longer in your Discogs collection.")
        do {
            // Ask where the copy is now: the owner may have moved it since the library was synced.
            let copies: [CollectionInstance]
            do {
                copies = try await client.instances(username: username, releaseId: job.releaseId)
            } catch DiscogsError.http(status: 404, _) {
                return .dropped(job, reason: gone)
            }
            guard let copy = copies.first(where: { $0.instanceId == job.instanceId }) else {
                return .dropped(job, reason: gone)
            }
            do {
                try await client.setField(username: username, folderId: copy.folderId, releaseId: job.releaseId,
                                          instanceId: job.instanceId, fieldId: fieldId, value: job.value)
            } catch DiscogsError.http(status: 404, _) {
                // The copy exists (just checked), so it's the field that's missing.
                job.attempts += 1
                job.lastError = String(localized: "Discogs didn't find the “Digitized” field. It may have been deleted or recreated.")
                job.nextAttempt = now.addingTimeInterval(Self.backoff(attempts: job.attempts))
                return .fieldNotFound(job)
            }
            return .written(job)
        } catch {
            job.attempts += 1
            job.lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            job.nextAttempt = now.addingTimeInterval(Self.backoff(attempts: job.attempts))
            return .deferred(job)
        }
    }

    /// 1, 2, 4 … minutes, at most an hour.
    public static func backoff(attempts: Int) -> TimeInterval {
        min(3600, 60 * pow(2, Double(max(0, attempts - 1))))
    }

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(jobs).write(to: file, options: .atomic)
    }
}

extension CollectionSnapshot {
    /// The snapshot with one copy's field value set, so the library shows it before the next sync.
    public func settingNote(instanceId: Int, fieldId: Int, value: String) -> CollectionSnapshot {
        var copy = self
        guard let i = copy.items.firstIndex(where: { $0.instanceId == instanceId }) else { return self }
        copy.items[i].notes.removeAll { $0.fieldId == fieldId }
        copy.items[i].notes.append(FieldNote(fieldId: fieldId, value: value))
        return copy
    }
}
