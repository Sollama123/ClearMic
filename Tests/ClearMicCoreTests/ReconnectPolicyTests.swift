import ClearMicCore
import Foundation
import XCTest

final class ReconnectPolicyTests: XCTestCase {
    func testDefaultDelaysGrowExponentiallyAndCapAtEightSeconds() {
        let p = ReconnectPolicy.default
        let expected: [TimeInterval] = [0.5, 1.0, 2.0, 4.0, 8.0, 8.0, 8.0]
        for (i, want) in expected.enumerated() {
            XCTAssertEqual(p.delay(forAttempt: i + 1), want, accuracy: 1e-9, "attempt \(i + 1)")
        }
        XCTAssertEqual(p.maxAttempts, 5)
    }

    func testAttemptZeroAndNegativeReturnTheBaseDelay() {
        let p = ReconnectPolicy.default
        XCTAssertEqual(p.delay(forAttempt: 0), 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: -3), 0.5, accuracy: 1e-9)
    }

    func testShouldRetryStopsAtMaxAttempts() {
        let p = ReconnectPolicy(maxAttempts: 3, baseDelay: 0.1, maxDelay: 1)
        XCTAssertTrue(p.shouldRetry(afterFailedAttempts: 0))
        XCTAssertTrue(p.shouldRetry(afterFailedAttempts: 2))
        XCTAssertFalse(p.shouldRetry(afterFailedAttempts: 3))
        XCTAssertFalse(p.shouldRetry(afterFailedAttempts: 10))
        let never = ReconnectPolicy(maxAttempts: 0)
        XCTAssertFalse(never.shouldRetry(afterFailedAttempts: 0))
    }

    func testCustomPolicyClampsInvalidValues() {
        let p = ReconnectPolicy(maxAttempts: -4, baseDelay: -1, maxDelay: -5)
        XCTAssertEqual(p.maxAttempts, 0)
        XCTAssertEqual(p.baseDelay, 0)
        XCTAssertGreaterThanOrEqual(p.maxDelay, p.baseDelay)
        XCTAssertEqual(p.delay(forAttempt: 3), 0, accuracy: 1e-12)

        // maxDelay below baseDelay is raised so a delay can never shrink the cap.
        let q = ReconnectPolicy(maxAttempts: 2, baseDelay: 2.0, maxDelay: 0.5)
        XCTAssertEqual(q.maxDelay, 2.0, accuracy: 1e-12)
        XCTAssertEqual(q.delay(forAttempt: 4), 2.0, accuracy: 1e-12)
    }

    func testDelaysNeverDecreaseAndNeverExceedCap() {
        let p = ReconnectPolicy(maxAttempts: 8, baseDelay: 0.25, maxDelay: 5)
        var last: TimeInterval = 0
        for attempt in 1...12 {
            let d = p.delay(forAttempt: attempt)
            XCTAssertGreaterThanOrEqual(d, last)
            XCTAssertLessThanOrEqual(d, 5.0)
            last = d
        }
        XCTAssertEqual(last, 5.0, accuracy: 1e-9)
    }
}
