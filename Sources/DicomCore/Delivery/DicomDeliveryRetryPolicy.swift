//
//  DicomDeliveryRetryPolicy.swift
//  DicomCore
//
//  Calculates the next permitted delivery attempt from the configured retry policy.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public struct DicomDeliveryRetryPolicy: Sendable {
    public var maxAttempts: [DicomDeliveryErrorClass: Int]
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    private let random: @Sendable () -> Double

    public init(maxAttempts: [DicomDeliveryErrorClass: Int] = [.transient: 8, .uncertain: 5,
                .rejectedByDestination: 0, .permanent: 0, .signatureRejected: 0, .cancelled: 0],
                baseDelay: TimeInterval = 2, maxDelay: TimeInterval = 900,
                random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.random = random
    }

    /// Attempts includes the attempt just finished. Retry-After is a lower bound, including beyond maxDelay; one of
    /// more than seven days counts as none given, as in `DicomWebError`.
    /// `previousClass` is the class of the attempt before it. All classes share one count, so an uncertain outcome right
    /// after a transient one is tried again even when the transient attempts have used up the uncertain budget.
    public func nextAttempt(after attempts: Int, class errorClass: DicomDeliveryErrorClass,
                            previousClass: DicomDeliveryErrorClass? = nil,
                            retryAfter: TimeInterval? = nil, now: Date) -> Date? {
        let budget = maxAttempts[errorClass, default: 0]
        let followsTransient = errorClass == .uncertain && previousClass == .transient && budget > 0
        guard attempts < budget || followsTransient else { return nil }
        let ceiling = min(max(0, maxDelay), max(0, baseDelay) * pow(2, Double(min(62, max(0, attempts - 1)))))
        let jitter = ceiling * min(1, max(0, random()))
        let requested = retryAfter.flatMap { (0...DicomWebError.maximumRetryAfter).contains($0) ? $0 : nil } ?? 0
        return now.addingTimeInterval(max(jitter, requested))
    }
}
