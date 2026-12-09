import CryptoKit
import Foundation

/// Downloads and caches cover images on disk. Image hosts get the app's User-Agent but never the
/// token. At most a few downloads run at once, and a URL already being fetched is shared.
public actor ImageCache {
    public let directory: URL
    private let session: URLSession
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [URL: Task<Data, Error>] = [:]

    public init(directory: URL = LibraryStore.defaultDirectory.appendingPathComponent("images", isDirectory: true),
                session: URLSession = .shared, maxConcurrent: Int = 4) {
        self.directory = directory
        self.session = session
        self.maxConcurrent = maxConcurrent
    }

    public nonisolated func fileURL(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + "." + (url.pathExtension.isEmpty ? "jpg" : url.pathExtension))
    }

    /// Image bytes from disk, or downloaded and saved.
    public func data(for url: URL) async throws -> Data {
        let file = fileURL(for: url)
        if let data = try? Data(contentsOf: file) { return data }
        if let task = inFlight[url] { return try await task.value }
        let task = Task<Data, Error> {
            await acquire()
            defer { release() }
            var request = URLRequest(url: url)
            request.setValue(DiscogsClient.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
                throw DiscogsError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, message: nil)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return data
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        return try await task.value
    }

    private func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
