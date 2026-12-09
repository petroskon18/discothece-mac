import Foundation
import Testing
@testable import DiscotheceCore

/// A clock that only moves when someone "sleeps".
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 1000
    private(set) var slept: [TimeInterval] = []

    var now: TimeInterval { lock.withLock { t } }

    func sleep(_ seconds: TimeInterval) {
        lock.withLock {
            slept.append(seconds)
            t += seconds
        }
    }

    func advance(_ seconds: TimeInterval) { lock.withLock { t += seconds } }
}

private func limiter(_ clock: FakeClock, limit: Int = 60, headroom: Int = 2) -> RateLimiter {
    RateLimiter(limitPerWindow: limit, window: 60, headroom: headroom,
                now: { clock.now }, sleep: { clock.sleep($0) })
}

@Suite struct RateLimiterTests {
    @Test func letsCapacityThroughWithoutWaiting() async throws {
        let clock = FakeClock()
        let rl = limiter(clock)
        for _ in 0..<58 { try await rl.acquire() }
        #expect(clock.slept.isEmpty)
    }

    @Test func waitsForOldestSlotToLeaveWindow() async throws {
        let clock = FakeClock()
        let rl = limiter(clock, limit: 5, headroom: 0)
        for _ in 0..<5 {
            try await rl.acquire()
            clock.advance(1)
        }
        try await rl.acquire()   // 6th: oldest was at t=1000, now is 1005 → wait 55 s
        #expect(clock.slept == [55])
    }

    @Test func serverUsedCountPadsOurWindow() async throws {
        let clock = FakeClock()
        let rl = limiter(clock, limit: 10, headroom: 0)
        try await rl.acquire()
        await rl.onResponse(limit: 10, used: 10, remaining: 0)   // another client used the rest
        try await rl.acquire()
        #expect(clock.slept.first == 60)
    }

    @Test func lowerServerLimitWins() async throws {
        let clock = FakeClock()
        let rl = limiter(clock, limit: 60, headroom: 2)
        await rl.onResponse(limit: 25, used: nil, remaining: 25)
        #expect(await rl.capacity == 23)
    }

    @Test func backsOffOn429WithRetryAfterOrDoubling() async throws {
        let clock = FakeClock()
        let rl = limiter(clock)
        await rl.onTooManyRequests(retryAfter: 7)
        try await rl.acquire()
        #expect(clock.slept == [7])

        await rl.onTooManyRequests(retryAfter: nil)   // second in a row: 10 s
        try await rl.acquire()
        #expect(clock.slept == [7, 10])
        #expect(await rl.status.backingOff)

        await rl.onResponse(limit: 60, used: 2, remaining: 58)
        #expect(await rl.status.backingOff == false)
    }
}
