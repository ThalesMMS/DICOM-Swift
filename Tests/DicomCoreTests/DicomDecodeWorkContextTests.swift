//
//  DicomDecodeWorkContextTests.swift
//  DicomCoreTests
//
//  Checks bounded fallback decoding, cancellation, and worker ownership until synchronous work
//  finishes.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import Synchronization
import XCTest
@testable import DicomCore

final class DicomDecodeWorkContextTests: XCTestCase {
    func test_fallbackExecutor_boundsCancelledPhysicalWorkAndPendingRequests() async {
        let started = expectation(description: "physical worker started")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let context = DicomDecodeWorkContext(memory: nil)
        let executor = DicomFallbackWorkExecutor(maximumRunning: 1, maximumQueued: 1)
        let first = Task {
            try await DicomDecodeWorkContext.$current.withValue(context) {
                try await DicomCancellableDetachedOperation.run(executor: executor) {
                    started.fulfill()
                    release.wait()
                    return 1
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled caller succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }

        let second = Task {
            try await DicomCancellableDetachedOperation.run(executor: executor) {
                XCTFail("Queued cancelled work must not start")
                return 2
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await executor.snapshot.queued == 0, ContinuousClock.now < deadline { await Task.yield() }
        let occupied = await executor.snapshot
        XCTAssertEqual(occupied.running, 1)
        XCTAssertEqual(occupied.queued, 1)
        do {
            _ = try await DicomCancellableDetachedOperation.run(executor: executor) { 3 }
            XCTFail("Full queue admitted another worker")
        } catch { XCTAssertTrue(error is DicomFallbackWorkExecutor.Failure) }
        second.cancel()
        do { _ = try await second.value; XCTFail("Cancelled queued caller succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let cancelled = await executor.snapshot
        XCTAssertEqual(cancelled.running, 1)
        XCTAssertEqual(cancelled.queued, 0)
        release.signal()
        await context.waitForWorkers()
        let drained = await executor.snapshot
        XCTAssertEqual(drained.running, 0)
        XCTAssertEqual(drained.queued, 0)
    }

    func test_cancelledFallback_keepsPhysicalWorkerUntilSynchronousOperationExits() async {
        let started = expectation(description: "physical worker started")
        let cancelled = expectation(description: "consumer cancelled promptly")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let context = DicomDecodeWorkContext(memory: nil)
        let consumer = Task {
            try await DicomDecodeWorkContext.$current.withValue(context) {
                try await DicomCancellableDetachedOperation.run {
                    started.fulfill()
                    release.wait()
                    return 7
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        consumer.cancel()
        let observer = Task {
            do {
                _ = try await consumer.value
                XCTFail("Cancelled consumer returned pixels")
            } catch is CancellationError {
                cancelled.fulfill()
            } catch { XCTFail("Unexpected error: \(error)") }
        }
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(context.activeWorkerCount, 1)
        release.signal()
        await context.waitForWorkers()
        XCTAssertEqual(context.activeWorkerCount, 0)
        await observer.value
    }

    /// The reader reaches an image a prefetch is decoding: the synchronous codec and the queue in front of it follow
    /// the priority of the request, which waits for them in a continuation.
    func test_raisedCaller_raisesItsWorkerAndItsPlaceInTheQueue() async throws {
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else {
            throw XCTSkip("Tasks do not report a priority escalation here.")
        }
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let executor = DicomFallbackWorkExecutor(maximumRunning: 1, maximumQueued: 2)
        let running = Task.detached(priority: .utility) {
            try await DicomCancellableDetachedOperation.run(executor: executor) { () -> TaskPriority in
                release.wait()
                return Task.currentPriority
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await executor.snapshot.running == 0, ContinuousClock.now < deadline { await Task.yield() }
        let order = Mutex<[String]>([])
        let queued = [("other", TaskPriority.medium), ("raised", .utility)].map { name, priority in
            Task.detached(priority: priority) {
                try await DicomCancellableDetachedOperation.run(executor: executor) { order.withLock { $0.append(name) } }
            }
        }
        while await executor.snapshot.queued < 2, ContinuousClock.now < deadline { await Task.yield() }

        running.escalatePriority(to: .userInitiated)
        queued[1].escalatePriority(to: .userInitiated)
        try await Task.sleep(for: .milliseconds(100))
        release.signal()

        let priority = try await running.value
        XCTAssertGreaterThanOrEqual(priority.rawValue, TaskPriority.userInitiated.rawValue)
        for task in queued { try await task.value }
        XCTAssertEqual(order.withLock { $0 }, ["raised", "other"])
    }

    func test_failedFallback_releasesPhysicalWorker() async {
        enum Failure: Error { case expected }
        let context = DicomDecodeWorkContext(memory: nil)
        do {
            let _: Int = try await DicomDecodeWorkContext.$current.withValue(context) {
                try await DicomCancellableDetachedOperation.run { throw Failure.expected }
            }
            XCTFail("Expected codec failure")
        } catch { XCTAssertTrue(error is Failure) }
        await context.waitForWorkers()
        XCTAssertEqual(context.activeWorkerCount, 0)
    }
}
