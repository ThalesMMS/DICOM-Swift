//
//  DicomTransportOpenFailureTests.swift
//  DicomCoreTests
//
//  Issue #1696: `open()` waited out its whole timeout for a peer that had already refused it, then
//  blamed TCP.
//
//  `NWConnection` does not move to `.failed` when it thinks the situation could improve on its own.
//  It stops at `.waiting`, holding the reason. A refused port lands there in milliseconds; so does
//  a rejected certificate. The state handler treated everything but `.ready`/`.failed` as nothing
//  worth waking up for, so the caller sat until the deadline and was then told the connection timed
//  out — the one explanation that was not true.
//
//  These measure the clock, not only the error. An assertion on the error alone would still pass
//  against the version that took a minute to produce it.
//
//  Thales Matheus Mendonça Santos — July 2026
//

import Foundation
import XCTest
@testable import DicomCore
#if canImport(Network)
import Network
#endif

final class DicomTransportOpenFailureTests: XCTestCase {

    func test_waitingErrorClassification_onlyTreatsNonRecoverableFailuresAsTerminal() throws {
        #if canImport(Network)
        XCTAssertTrue(
            DicomTCPAssociationTransport.isTerminalOpenWaitingError(
                .posix(.ECONNREFUSED)
            )
        )
        XCTAssertFalse(
            DicomTCPAssociationTransport.isTerminalOpenWaitingError(
                .posix(.ENETDOWN)
            )
        )
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// Nothing listens on port 1. The kernel says so at once, and the caller
    /// hears it at once rather than at the end of its timeout.
    func test_openAgainstARefusedPort_failsLongBeforeTheTimeout() throws {
        #if canImport(Network)
        let timeout: TimeInterval = 30
        let transport = DicomTCPAssociationTransport(
            host: "127.0.0.1",
            port: 1,
            timeout: timeout
        )
        defer { transport.close() }

        let startedAt = Date()
        XCTAssertThrowsError(try transport.open()) { error in
            // Not a timeout: the refusal is the reason, and it is what the
            // caller has to be able to report.
            if let networkError = error as? DicomNetworkError,
               case .networkTimeout = networkError {
                XCTFail("A refused connection was reported as a timeout")
            }
        }
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertLessThan(
            elapsed,
            timeout / 3,
            "A refused connection took \(elapsed)s of a \(timeout)s budget — `.waiting` is being ignored again"
        )
        XCTAssertFalse(transport.isOpen)
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// Issue #4312: `close()` during `open()` did not wake the caller, who waited out the whole timeout. 192.0.2.1 is
    /// reserved for documentation, so nothing answers there with or without a network.
    func test_closeWhileOpening_endsTheWaitAsCancelled() throws {
        #if canImport(Network)
        let timeout: TimeInterval = 30
        for delay in [nil, 0.3] as [TimeInterval?] {
            let transport = DicomTCPAssociationTransport(host: "192.0.2.1", port: 104, timeout: timeout)
            if let delay {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { transport.close() }
            } else {
                transport.close()
            }
            let startedAt = Date()
            XCTAssertThrowsError(try transport.open()) { error in
                guard case .operationCancelled? = error as? DicomNetworkError else {
                    return XCTFail("expected a cancellation, got \(error)")
                }
            }
            XCTAssertLessThan(Date().timeIntervalSince(startedAt), timeout / 3)
        }
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// The operation handle reaches the connection before it is open, also without an association pool.
    func test_cancelledOperation_doesNotWaitForItsConnection() throws {
        #if canImport(Network)
        let timeout: TimeInterval = 30
        let handle = DicomDIMSEOperationHandle()
        let scu = DicomDIMSEServiceSCU(
            configuration: DicomDIMSEConnectionConfiguration(host: "192.0.2.1", port: 104, calledAETitle: "PRINT",
                                                             callingAETitle: "SCU", timeout: timeout),
            operationHandle: handle
        )
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { handle.cancel() }
        let startedAt = Date()
        XCTAssertThrowsError(try scu.queryPrinter()) { error in
            guard case .operationCancelled? = error as? DicomNetworkError else {
                return XCTFail("expected a cancellation, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), timeout / 3)
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// The same with an association pool, whose lease has no session to close until the association is open.
    func test_cancelledPooledOperation_doesNotWaitForItsConnection() throws {
        #if canImport(Network)
        let timeout: TimeInterval = 30
        for delay in [0, 0.3] {
            let handle = DicomDIMSEOperationHandle()
            let breaker = DicomNetworkCircuitBreaker(policy: .init(failureThreshold: 1))
            let scu = DicomDIMSEAssociationPool().service(
                for: DicomDIMSEConnectionConfiguration(host: "192.0.2.1", port: 104, calledAETitle: "ARCHIVE",
                                                       callingAETitle: "SCU", timeout: timeout),
                circuitBreaker: breaker, operationHandle: handle
            )
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { handle.cancel() }
            let startedAt = Date()
            XCTAssertThrowsError(try scu.verify()) { error in
                guard case .operationCancelled? = error as? DicomNetworkError else {
                    return XCTFail("expected a cancellation, got \(error)")
                }
            }
            XCTAssertLessThan(Date().timeIntervalSince(startedAt), timeout / 3)
            XCTAssertEqual(breaker.state, .closed)
        }
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// The connection is open and the peer does not answer the A-ASSOCIATE-RQ.
    func test_cancelledPooledOperation_doesNotWaitForTheAnswerToItsAssociation() throws {
        let transport = UnansweredTransport()
        defer { transport.close() }
        let handle = DicomDIMSEOperationHandle()
        let scu = DicomDIMSEAssociationPool(transportFactory: { _ in transport }).service(
            for: DicomDIMSEConnectionConfiguration(host: "127.0.0.1", port: 104, calledAETitle: "ARCHIVE",
                                                   callingAETitle: "SCU", timeout: 30),
            operationHandle: handle
        )
        DispatchQueue.global().async {
            _ = transport.isWaiting.wait(timeout: .now() + 10)
            handle.cancel()
        }
        let startedAt = Date()
        XCTAssertThrowsError(try scu.verify()) { error in
            guard case .operationCancelled? = error as? DicomNetworkError else {
                return XCTFail("expected a cancellation, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 10)
    }

    /// The control: the same transport against a port that is listening opens.
    /// Without it, the test above would pass just as well against an `open()`
    /// that failed instantly on everything.
    func test_openAgainstAListeningPort_succeeds() throws {
        #if canImport(Network)
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = XCTestExpectation(description: "listener ready")
        listener.newConnectionHandler = { $0.cancel() }
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: DispatchQueue(label: "DicomTransportOpenFailureTests.listener"))
        defer { listener.cancel() }
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)

        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 5)
        defer { transport.close() }

        XCTAssertNoThrow(try transport.open())
        XCTAssertTrue(transport.isOpen)
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }
}

/// Accepts what it is sent and answers nothing: a read lasts until `close()`, or 30 seconds.
private final class UnansweredTransport: DicomCancellableAssociationTransport, @unchecked Sendable {
    let isWaiting = DispatchSemaphore(value: 0)
    private let closed = DispatchSemaphore(value: 0)

    func writePDU(_: Data) throws {}

    func readPDU() throws -> Data {
        isWaiting.signal()
        guard closed.wait(timeout: .now() + 30) == .success else {
            throw DicomNetworkError.networkTimeout("reading PDU")
        }
        throw DicomNetworkError.networkUnavailable("Transport closed.")
    }

    func close() { closed.signal() }
}
