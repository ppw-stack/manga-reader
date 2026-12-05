import Foundation

/// 可注入的时间源，测试无需等待真实时间或访问真实网络。
struct MetadataRateLimiterClock: Sendable {
    let now: @Sendable () -> TimeInterval
    let sleep: @Sendable (TimeInterval) async throws -> Void

    static let live = MetadataRateLimiterClock(
        now: { Date().timeIntervalSinceReferenceDate },
        sleep: { seconds in
            let clampedSeconds = max(0, seconds)
            let nanoseconds = UInt64(min(clampedSeconds * 1_000_000_000, Double(UInt64.max)))
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    )
}

struct MetadataRateLimiterConfiguration: Sendable {
    var minimumRequestIntervalsByHost: [String: TimeInterval]
    var defaultMinimumRequestInterval: TimeInterval
    var maximumConcurrentRequestsPerHost: Int
    /// 429 的最大重试次数，不包含首次请求。
    var maximumRetryCount: Int
    var initialRetryBackoff: TimeInterval
    var maximumRetryBackoff: TimeInterval
    var maximumRetryAfter: TimeInterval

    init(
        minimumRequestIntervalsByHost: [String: TimeInterval] = [
            "api.bgm.tv": 0.35,
            "api.mangadex.org": 0.25,
            "graphql.anilist.co": 0.7
        ],
        defaultMinimumRequestInterval: TimeInterval = 0.25,
        maximumConcurrentRequestsPerHost: Int = 2,
        maximumRetryCount: Int = 2,
        initialRetryBackoff: TimeInterval = 1,
        maximumRetryBackoff: TimeInterval = 20,
        maximumRetryAfter: TimeInterval = 120
    ) {
        self.minimumRequestIntervalsByHost = minimumRequestIntervalsByHost
        self.defaultMinimumRequestInterval = defaultMinimumRequestInterval
        self.maximumConcurrentRequestsPerHost = maximumConcurrentRequestsPerHost
        self.maximumRetryCount = maximumRetryCount
        self.initialRetryBackoff = initialRetryBackoff
        self.maximumRetryBackoff = maximumRetryBackoff
        self.maximumRetryAfter = maximumRetryAfter
    }
}

/// Bangumi / MangaDex / AniList 共用的按 host 隔离的请求限流器。
///
/// 每个 host 同时受最小请求间隔与并发上限约束。请求时隙在首次 `await` 前预约，
/// 避免 actor 重入时多个任务观察到同一个可发送时间而并发穿透。
actor MetadataAPIRateLimiter {
    static let shared = MetadataAPIRateLimiter()

    private struct Permit {
        let host: String
    }

    private struct HostState {
        var nextRequestAt: TimeInterval = -.infinity
        var retryNotBefore: TimeInterval = -.infinity
        var activeRequests = 0
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var waiterOrder: [UUID] = []
    }

    private let configuration: MetadataRateLimiterConfiguration
    private let clock: MetadataRateLimiterClock
    private let jitter: @Sendable () -> Double
    private var states: [String: HostState] = [:]
    private var cancelledWaiters: Set<UUID> = []

    init(
        configuration: MetadataRateLimiterConfiguration = MetadataRateLimiterConfiguration(),
        clock: MetadataRateLimiterClock = .live,
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.configuration = configuration
        self.clock = clock
        self.jitter = jitter
    }

    /// 所有 metadata URLSession 请求的统一入口。最终一次 429 仍返回给调用方，
    /// 从而保持 MangaDex / AniList 空结果及 Bangumi Legacy 降级等原有行为。
    func data(for request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        let host = Self.hostKey(for: request)
        var retryCount = 0

        while true {
            let permit = try await acquirePermit(for: host)
            let result: (data: Data, response: URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                release(permit)
                if Task.isCancelled { throw CancellationError() }
                throw error
            }

            guard let http = result.response as? HTTPURLResponse,
                  http.statusCode == 429,
                  retryCount < max(0, configuration.maximumRetryCount) else {
                release(permit)
                return result
            }

            let delay = retryDelay(for: http, retryCount: retryCount)
            retryCount += 1
            do {
                // 先设置全 host 冷却时间，再等待；其他任务无法绕过 Retry-After。
                try await applyBackoff(delay, to: host)
            } catch {
                release(permit)
                throw error
            }
            release(permit)
        }
    }

    private static func hostKey(for request: URLRequest) -> String {
        request.url?.host?.lowercased() ?? ""
    }

    private func minimumInterval(for host: String) -> TimeInterval {
        max(
            0,
            configuration.minimumRequestIntervalsByHost[host]
                ?? configuration.defaultMinimumRequestInterval
        )
    }

    // MARK: - Concurrency Permits

    private func acquirePermit(for host: String) async throws -> Permit {
        try await acquireConcurrency(for: host)
        do {
            try await reserveRequestSlot(for: host)
            return Permit(host: host)
        } catch {
            releaseConcurrency(for: host)
            throw error
        }
    }

    private func acquireConcurrency(for host: String) async throws {
        try Task.checkCancellation()
        let waiterID = UUID()

        do {
            try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled || cancelledWaiters.contains(waiterID) {
                        cancelledWaiters.remove(waiterID)
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    var state = states[host] ?? HostState()
                    let limit = max(1, configuration.maximumConcurrentRequestsPerHost)
                    if state.activeRequests < limit {
                        state.activeRequests += 1
                        states[host] = state
                        continuation.resume(returning: ())
                    } else {
                        state.waiters[waiterID] = continuation
                        state.waiterOrder.append(waiterID)
                        states[host] = state
                    }
                }
            }, onCancel: {
                Task { await self.cancelConcurrencyWaiter(waiterID, host: host) }
            })
            // 清理“ continuation 已恢复后才触发取消”留下的标记。
            cancelledWaiters.remove(waiterID)
        } catch {
            cancelledWaiters.remove(waiterID)
            throw error
        }
    }

    private func cancelConcurrencyWaiter(_ waiterID: UUID, host: String) {
        guard var state = states[host], let continuation = state.waiters.removeValue(forKey: waiterID) else {
            // onCancel 可能先于 continuation 注册执行。
            cancelledWaiters.insert(waiterID)
            return
        }
        state.waiterOrder.removeAll { $0 == waiterID }
        states[host] = state
        continuation.resume(throwing: CancellationError())
    }

    private func release(_ permit: Permit) {
        releaseConcurrency(for: permit.host)
    }

    private func releaseConcurrency(for host: String) {
        var state = states[host] ?? HostState()
        state.activeRequests = max(0, state.activeRequests - 1)

        while !state.waiterOrder.isEmpty {
            let waiterID = state.waiterOrder.removeFirst()
            guard let continuation = state.waiters.removeValue(forKey: waiterID) else { continue }
            state.activeRequests += 1
            states[host] = state
            continuation.resume(returning: ())
            return
        }
        states[host] = state
    }

    // MARK: - Request Slots & Retry

    private func reserveRequestSlot(for host: String) async throws {
        while true {
            try Task.checkCancellation()
            let now = clock.now()
            var state = states[host] ?? HostState()
            let start = max(now, max(state.nextRequestAt, state.retryNotBefore))
            let delay = max(0, start - now)

            // 关键：必须在 await sleep 前推进下一时隙，防止 actor 重入穿透。
            state.nextRequestAt = start + minimumInterval(for: host)
            states[host] = state

            if delay > 0 {
                try await clock.sleep(delay)
            }
            try Task.checkCancellation()

            // 等待期间另一个在途请求可能收到 429 并延长冷却，需重新预约。
            if (states[host]?.retryNotBefore ?? -.infinity) > start {
                continue
            }
            return
        }
    }

    private func applyBackoff(_ delay: TimeInterval, to host: String) async throws {
        let now = clock.now()
        var state = states[host] ?? HostState()
        state.retryNotBefore = max(state.retryNotBefore, now + max(0, delay))
        states[host] = state

        if delay > 0 {
            try await clock.sleep(delay)
        }
        try Task.checkCancellation()
    }

    private func retryDelay(for response: HTTPURLResponse, retryCount: Int) -> TimeInterval {
        if let retryAfter = retryAfterDelay(from: response) {
            return retryAfter
        }

        let exponential = configuration.initialRetryBackoff * pow(2, Double(retryCount))
        let random = min(1, max(0, jitter()))
        let jittered = exponential * (0.8 + random * 0.4)
        return min(max(0, configuration.maximumRetryBackoff), max(0, jittered))
    }

    private func retryAfterDelay(from response: HTTPURLResponse) -> TimeInterval? {
        guard let rawValue = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawValue.isEmpty else {
            return nil
        }

        let delay: TimeInterval?
        if let seconds = Double(rawValue), seconds >= 0 {
            delay = seconds
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            delay = formatter.date(from: rawValue).map {
                max(0, $0.timeIntervalSinceReferenceDate - clock.now())
            }
        }

        return delay.map { min(max(0, configuration.maximumRetryAfter), $0) }
    }
}
