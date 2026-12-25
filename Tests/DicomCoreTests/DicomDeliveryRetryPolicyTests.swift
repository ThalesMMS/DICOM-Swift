//
//  DicomDeliveryRetryPolicyTests.swift
//  DicomCoreTests
//
//  Checks exponential retry delays, jitter bounds, and Retry-After handling.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import XCTest
@testable import DicomCore

final class DicomDeliveryRetryPolicyTests: XCTestCase {
    func test_classifiedBudgets() {
        let policy = DicomDeliveryRetryPolicy()
        let now = Date()
        for errorClass: DicomDeliveryErrorClass in [.permanent, .rejectedByDestination, .signatureRejected, .cancelled] {
            XCTAssertNil(policy.nextAttempt(after: 1, class: errorClass, now: now))
        }
        XCTAssertNotNil(policy.nextAttempt(after: 7, class: .transient, now: now))
        XCTAssertNil(policy.nextAttempt(after: 8, class: .transient, now: now))
        XCTAssertNotNil(policy.nextAttempt(after: 4, class: .uncertain, now: now))
        XCTAssertNil(policy.nextAttempt(after: 5, class: .uncertain, now: now))
    }
    /// A long outage leaves more attempts than the uncertain budget holds.
    func test_uncertainOutcomeAfterTransientOnes_isTriedAgainOnce() {
        let policy = DicomDeliveryRetryPolicy()
        let now = Date()
        XCTAssertNotNil(policy.nextAttempt(after: 7, class: .uncertain, previousClass: .transient, now: now))
        XCTAssertNil(policy.nextAttempt(after: 8, class: .uncertain, previousClass: .uncertain, now: now))
        XCTAssertNil(policy.nextAttempt(after: 8, class: .transient, previousClass: .transient, now: now))
        let withoutUncertainRetry = DicomDeliveryRetryPolicy(maxAttempts: [.transient: 8])
        XCTAssertNil(withoutUncertainRetry.nextAttempt(after: 1, class: .uncertain, previousClass: .transient, now: now))
    }
    func test_exponentialJitterBoundsAndRetryAfter() {
        let now = Date(timeIntervalSince1970: 1000)
        let upper = DicomDeliveryRetryPolicy(maxAttempts: [.transient: 99], random: { 1 })
        let lower = DicomDeliveryRetryPolicy(random: { 0 })
        XCTAssertEqual(upper.nextAttempt(after: 1, class: .transient, now: now), now.addingTimeInterval(2))
        XCTAssertEqual(upper.nextAttempt(after: 3, class: .transient, now: now), now.addingTimeInterval(8))
        XCTAssertEqual(upper.nextAttempt(after: 50, class: .transient, now: now), now.addingTimeInterval(900))
        XCTAssertEqual(lower.nextAttempt(after: 1, class: .transient, now: now), now)
        XCTAssertEqual(lower.nextAttempt(after: 1, class: .transient, retryAfter: 1200, now: now),
                       now.addingTimeInterval(1200))
    }
    /// A server that asks for more than seven days, or for no number at all, does not set the wait.
    func test_retryAfterBeyondSevenDays_leavesTheBackoff() {
        let now = Date(timeIntervalSince1970: 1000)
        let policy = DicomDeliveryRetryPolicy(random: { 1 })
        XCTAssertEqual(policy.nextAttempt(after: 1, class: .transient, retryAfter: 604_800, now: now),
                       now.addingTimeInterval(604_800))
        for retryAfter in [604_801, 1e20, .infinity, .nan, -1] as [TimeInterval] {
            XCTAssertEqual(policy.nextAttempt(after: 1, class: .transient, retryAfter: retryAfter, now: now),
                           now.addingTimeInterval(2), "\(retryAfter)")
        }
    }
}
