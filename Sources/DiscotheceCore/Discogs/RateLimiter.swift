import Foundation

/// Client-side limiter for the Discogs API: 60 authenticated requests per moving 60 s window.
///
/// Same behaviour as the Android app's `RateLimiter`:
/// - Each request takes a slot. When `capacity` slots are used inside the window, the caller
///   waits until the oldest one leaves it. A small headroom keeps us under the server's count.
/// - After each response the `X-Discogs-Ratelimit*` headers correct our count: a lower server
///   limit wins, and if the server has counted more requests than we have (another client on
///   the same account), we pad our window so we slow down too.
/// - On HTTP 429 every caller pauses: `Retry-After` if given, else 5, 10, 20, 40 s (max one window).
public actor RateLimiter {
    public struct Status: Sendable, Equatable {
        public var limit: Int?
        public var remaining: Int?
        public var backingOff: Bool
    }

    public typealias Clock = @Sendable () -> TimeInterval
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    private let limitPerWindow: Int
    private let window: TimeInterval
    private let headroom: Int
    private let now: Clock
    private let sleep: Sleeper

    private var stamps: [TimeInterval] = []
    private var serverLimit: Int
    private var blockedUntil = -TimeInterval.infinity
    private var consecutive429 = 0

    public private(set) var status = Status(limit: nil, remaining: nil, backingOff: false)

    public init(
        limitPerWindow: Int = 60,
        window: TimeInterval = 60,
        headroom: Int = 2,
        now: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping Sleeper = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.limitPerWindow = limitPerWindow
        self.window = window
        self.headroom = headroom
        self.now = now
        self.sleep = sleep
        self.serverLimit = limitPerWindow
    }

    public var capacity: Int { max(1, min(limitPerWindow, serverLimit) - headroom) }

    /// Waits until a request may be sent, then takes a slot.
    public func acquire() async throws {
        while true {
            let t = now()
            prune(t)
            let wait: TimeInterval
            if t < blockedUntil {
                wait = blockedUntil - t
            } else if stamps.count < capacity {
                stamps.append(t)
                return
            } else {
                wait = stamps[0] + window - t
            }
            try await sleep(wait)
        }
    }

    public func onResponse(limit: Int?, used: Int?, remaining: Int?) {
        consecutive429 = 0
        let t = now()
        prune(t)
        if let limit, limit > 0 { serverLimit = limit }
        if let used, used > stamps.count {
            stamps.append(contentsOf: Array(repeating: t, count: used - stamps.count))
        }
        status = Status(limit: limit ?? serverLimit, remaining: remaining, backingOff: false)
    }

    public func onTooManyRequests(retryAfter: TimeInterval?) {
        consecutive429 = min(consecutive429 + 1, 4)
        let backoff = retryAfter ?? min(window, 5 * pow(2, Double(consecutive429 - 1)))
        blockedUntil = max(blockedUntil, now() + backoff)
        status.remaining = 0
        status.backingOff = true
    }

    private func prune(_ t: TimeInterval) {
        let cutoff = t - window
        if let firstKept = stamps.firstIndex(where: { $0 > cutoff }) {
            stamps.removeFirst(firstKept)
        } else {
            stamps.removeAll()
        }
    }
}
