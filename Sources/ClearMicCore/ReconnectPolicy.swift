import Foundation

/// Bounded exponential backoff for re-acquiring audio devices after an unplug or wake event.
/// Pure value type so the policy is unit-tested without timers.
public struct ReconnectPolicy: Equatable, Sendable {
    public let maxAttempts: Int
    public let baseDelay: TimeInterval
    public let maxDelay: TimeInterval

    public init(maxAttempts: Int = 5, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 8.0) {
        let base = max(0, baseDelay)
        self.maxAttempts = max(0, maxAttempts)
        self.baseDelay = base
        self.maxDelay = max(base, maxDelay)
    }

    /// Delay before attempt `attempt` (1-based). Exponentially growing, capped at maxDelay.
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 1 else { return baseDelay }
        let growth = baseDelay * pow(2.0, Double(attempt - 1))
        return min(growth, maxDelay)
    }

    public func shouldRetry(afterFailedAttempts failed: Int) -> Bool {
        failed < maxAttempts
    }

    public static let `default` = ReconnectPolicy()
}
