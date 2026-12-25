//
//  DicomDeliveryEngineTests.swift
//  DicomCoreTests
//
//  Checks destination validation, shared-outbox preservation, and backpressure before leasing work.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DeliveryTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1000)
    func now() -> Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}

actor DeliveryFake: DicomDeliveryDestination {
    nonisolated let id: String
    nonisolated let kind = DicomDeliveryDestinationKind.webhook
    var results: [DicomDeliveryAttemptResult]
    var keys: [String] = []
    var effects: Set<String> = []
    init(id: String = "peer", results: [DicomDeliveryAttemptResult] = []) { self.id = id; self.results = results }
    func deliver(_ item: DicomDeliveryItem, isCancelled: @Sendable () -> Bool) async -> DicomDeliveryAttemptResult {
        keys.append(item.idempotencyKey)
        effects.insert(item.idempotencyKey)
        return results.isEmpty ? .delivered(.init()) : results.removeFirst()
    }
}

final class DicomDeliveryEngineTests: XCTestCase {
    func test_unknownDestination_isRejectedWithoutChangingSharedOutbox() async throws {
        let store = DicomInMemoryDeliveryOutbox()
        let other = deliveryItem("other", destination: "other")
        try await store.enqueue([other])
        let sleeps = DeliverySleepRecorder()
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": DeliveryFake()], owner: "test",
            sleep: { delay in await sleeps.record(delay); throw CancellationError() })
        do {
            try await engine.enqueue([deliveryItem("unknown", destination: "missing")])
            XCTFail("Accepted an unconfigured destination")
        } catch DicomDeliveryOutboxError.invalidItem {}
        let pending = try await store.fetch(states: [.pending])
        XCTAssertEqual(pending.map(\.deliveryID), [other.deliveryID])
        await engine.run(until: { false })
        let delays = await sleeps.delays
        XCTAssertEqual(delays, [1])
    }

    func test_acknowledgedBeforeCrash_retriesSameKeyWithoutSecondRemoteEffect() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = try DicomJSONLDeliveryOutbox(directory: directory)
        try await seed.enqueue([deliveryItem("a")])
        let peer = DeliveryFake()
        let clock = DeliveryTestClock()
        // The first append leases; the second crashes after acknowledgement, before recording completion.
        let fault = DicomFaultInjectingFileSystem(operation: .write, nth: 2, fault: .crashBefore)
        let crashingStore = try DicomJSONLDeliveryOutbox(directory: directory, fileSystem: fault)
        var crashed: DicomDeliveryEngine? = DicomDeliveryEngine(outbox: crashingStore,
            destinations: ["peer": peer], limits: .init(leaseSeconds: 10), owner: "old", clock: clock.now)
        let interrupted = await crashed!.runOnce(now: clock.now())
        XCTAssertEqual(interrupted.errors.count, 1)
        crashed = nil
        clock.advance(11)
        let store = try DicomJSONLDeliveryOutbox(directory: directory)
        let restarted = DicomDeliveryEngine(outbox: store, destinations: ["peer": peer], owner: "new", clock: clock.now)
        try await restarted.resume(now: clock.now())
        let report = await restarted.runOnce(now: clock.now())
        XCTAssertEqual(report.delivered, 1)
        let keys = await peer.keys
        let effects = await peer.effects
        XCTAssertEqual(keys, ["a", "a"])
        XCTAssertEqual(effects.count, 1)
        let delivered = try await store.isDelivered(destinationID: "peer", idempotencyKey: "a")
        XCTAssertTrue(delivered)
    }

    func test_uncertainBackoffThenDelivered() async throws {
        let clock = DeliveryTestClock()
        let store = DicomInMemoryDeliveryOutbox()
        let peer = DeliveryFake(results: [.uncertain("body sent")])
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": peer],
            retryPolicy: .init(random: { 1 }), owner: "engine", clock: clock.now)
        try await engine.enqueue([deliveryItem("a")])
        _ = await engine.runOnce(now: clock.now())
        let uncertain = try await store.fetch(states: [.uncertain])
        XCTAssertEqual(uncertain.first?.nextAttemptAt, clock.now().addingTimeInterval(2))
        let early = await engine.runOnce(now: clock.now())
        XCTAssertEqual(early.attempted, 0)
        clock.advance(2)
        let result = await engine.runOnce(now: clock.now())
        XCTAssertEqual(result.delivered, 1)
        let keys = await peer.keys
        XCTAssertEqual(keys, ["a", "a"])
    }

    func test_permanentRequeueAndTransientBudget() async throws {
        let clock = DeliveryTestClock()
        let store = DicomInMemoryDeliveryOutbox()
        let peer = DeliveryFake(results: [.failed(.rejectedByDestination, "refused", retryAfter: nil)] +
            Array(repeating: .failed(.transient, "busy", retryAfter: nil), count: 3))
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": peer],
            retryPolicy: .init(maxAttempts: [.transient: 3], random: { 1 }), owner: "engine", clock: clock.now)
        try await engine.enqueue([deliveryItem("a")])
        _ = await engine.runOnce(now: clock.now())
        let rejected = try await store.fetch(states: [.deadLetter])
        XCTAssertEqual(rejected.count, 1)
        try await store.requeueDeadLetter(deliveryID: "a", now: clock.now())
        for delay in [2.0, 4.0] {
            _ = await engine.runOnce(now: clock.now())
            let waiting = try await store.fetch(states: [.retryWait])
            XCTAssertEqual(waiting.first?.nextAttemptAt, clock.now().addingTimeInterval(delay))
            clock.advance(delay)
        }
        _ = await engine.runOnce(now: clock.now())
        let dead = try await store.fetch(states: [.deadLetter])
        XCTAssertEqual(dead.first?.attempts, 3)
    }

    func test_cancelRetryWaitPreventsFurtherAttempt() async throws {
        let store = DicomInMemoryDeliveryOutbox()
        let clock = DeliveryTestClock()
        let peer = DeliveryFake(results: [.failed(.transient, "busy", retryAfter: nil)])
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": peer], owner: "engine", clock: clock.now)
        try await engine.enqueue([deliveryItem("a")])
        _ = await engine.runOnce(now: clock.now())
        try await engine.cancel(deliveryID: "a")
        clock.advance(1000)
        let next = await engine.runOnce(now: clock.now())
        XCTAssertEqual(next.attempted, 0)
        let cancelled = try await store.fetch(states: [.cancelled])
        XCTAssertEqual(cancelled.count, 1)
    }

    func test_backpressureDoesNotLease() async throws {
        struct Pressure: DicomDeliveryBackpressure {
            func admission() async -> DicomDeliveryAdmission { .pause(retryAfter: 10) }
        }
        let store = DicomInMemoryDeliveryOutbox()
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": DeliveryFake()],
                                         backpressure: Pressure(), owner: "engine")
        try await engine.enqueue([deliveryItem("a")])
        let report = await engine.runOnce(now: Date())
        XCTAssertTrue(report.paused)
        let pending = try await store.fetch(states: [.pending])
        XCTAssertEqual(pending.first?.attempts, 0)
    }

    func test_bandwidthLargeObjectConsumesMultipleRefills() async throws {
        let clock = DeliveryTestClock()
        let limiter = DicomBandwidthLimiter(bytesPerSecond: 100, clock: clock.now, sleep: { clock.advance($0) })
        try await limiter.acquire(bytes: 350)
        XCTAssertEqual(clock.now(), Date(timeIntervalSince1970: 1002.5))
    }

    func test_destinationQuotaKeepsOtherPeerVisible() async throws {
        let store = DicomInMemoryDeliveryOutbox()
        let first = DeliveryFake()
        let second = DeliveryFake(id: "other")
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": first, "other": second], owner: "engine")
        try await engine.enqueue([deliveryItem("a"), deliveryItem("b"), deliveryItem("c", destination: "other")])
        let report = await engine.runOnce(now: Date())
        XCTAssertEqual(report.attempted, 2)
        let firstKeys = await first.keys
        let secondKeys = await second.keys
        XCTAssertEqual(firstKeys.count, 1)
        XCTAssertEqual(secondKeys.count, 1)
    }
}

private actor DeliverySleepRecorder {
    var delays: [TimeInterval] = []
    func record(_ delay: TimeInterval) { delays.append(delay) }
}

actor DeliveryGate {
    var active = 0
    var maximum = 0
    var perDestination: [String: Int] = [:]
    var peakByDestination: [String: Int] = [:]
    var arrivals: [CheckedContinuation<Void, Never>] = []
    var waiters: [CheckedContinuation<Void, Never>] = []
    func enter(_ destination: String) async {
        active += 1
        maximum = max(maximum, active)
        perDestination[destination, default: 0] += 1
        peakByDestination[destination] = max(peakByDestination[destination, default: 0], perDestination[destination]!)
        if active >= 2 { for waiter in arrivals { waiter.resume() }; arrivals.removeAll() }
        await withCheckedContinuation { waiters.append($0) }
        active -= 1
        perDestination[destination, default: 0] -= 1
    }
    func waitForTwo() async {
        if active < 2 { await withCheckedContinuation { arrivals.append($0) } }
    }
    func release() { for waiter in waiters { waiter.resume() }; waiters.removeAll() }
}
struct DeliveryGatedDestination: DicomDeliveryDestination {
    let id: String
    let kind = DicomDeliveryDestinationKind.webhook
    let gate: DeliveryGate
    func deliver(_ item: DicomDeliveryItem, isCancelled: @Sendable () -> Bool) async -> DicomDeliveryAttemptResult {
        await gate.enter(id)
        return isCancelled() ? .failed(.cancelled, "Cancelled", retryAfter: nil) : .delivered(.init())
    }
}

extension DicomDeliveryEngineTests {
    func test_concurrentGlobalAndDestinationLimitsAndLeasedCancellation() async throws {
        let gate = DeliveryGate()
        let store = DicomInMemoryDeliveryOutbox()
        let engine = DicomDeliveryEngine(outbox: store, destinations: [
            "peer": DeliveryGatedDestination(id: "peer", gate: gate),
            "other": DeliveryGatedDestination(id: "other", gate: gate)
        ], owner: "engine")
        try await engine.enqueue([deliveryItem("a"), deliveryItem("b"), deliveryItem("c", destination: "other")])
        let running = Task { await engine.runOnce(now: Date()) }
        await gate.waitForTwo()
        let overlap = await engine.runOnce(now: Date())
        XCTAssertEqual(overlap.attempted, 0)
        try await engine.cancel(deliveryID: "a")
        await gate.release()
        _ = await running.value
        await engine.drain()
        let maximum = await gate.maximum
        let peaks = await gate.peakByDestination
        XCTAssertEqual(maximum, 2)
        XCTAssertEqual(peaks, ["peer": 1, "other": 1])
        let cancelled = try await store.fetch(states: [.cancelled])
        XCTAssertEqual(cancelled.first?.deliveryID, "a")
    }

    func test_partialReceiptRetriesOnlyTransientSubset() async throws {
        let files = try ["1.2.3", "1.2.4", "1.2.5"].map(deliveryPart10)
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        let receipt = DicomDeliveryReceipt(status: "partial", perObject: [
            .init(sopInstanceUID: "1.2.3", accepted: true),
            .init(sopInstanceUID: "1.2.4", accepted: false, reason: "busy", errorClass: .transient),
            .init(sopInstanceUID: "1.2.5", accepted: false, reason: "unsupported", errorClass: .permanent)
        ])
        let clock = DeliveryTestClock()
        let peer = DeliveryFake(results: [.partial(receipt)])
        let store = DicomInMemoryDeliveryOutbox()
        let engine = DicomDeliveryEngine(outbox: store, destinations: ["peer": peer],
            retryPolicy: .init(random: { 1 }), owner: "engine", clock: clock.now)
        var item = deliveryItem("a")
        item.payload = .objects(files)
        try await engine.enqueue([item])
        let report = await engine.runOnce(now: clock.now())
        XCTAssertTrue(report.errors.isEmpty)
        let waiting = try await store.fetch(states: [.retryWait])
        XCTAssertEqual(waiting.first?.idempotencyKey, "a#retry1")
        XCTAssertEqual(waiting.first?.payload, .objects([files[1]]))
        let rejected = try await store.fetch(states: [.deadLetter])
        XCTAssertEqual(rejected.map(\.idempotencyKey), ["a#rejected1"])
        XCTAssertEqual(rejected.first?.payload, .objects([files[2]]))
        XCTAssertEqual(rejected.first?.lastErrorClass, .permanent)
        XCTAssertEqual(rejected.first?.lastError, "permanent")
        let completed = try await store.fetch(states: [.delivered])
        XCTAssertEqual(completed.first?.receipt, receipt)
        clock.advance(2)
        let retried = await engine.runOnce(now: clock.now())
        XCTAssertEqual(retried.delivered, 1)
        let kept = try await store.fetch(states: [.deadLetter])
        XCTAssertEqual(kept, rejected)
    }
}

/// Issue #4251: a long send holds only its own slot.
extension DicomDeliveryEngineTests {
    func test_longSend_doesNotHoldTheStatDeliveryOfAnotherDestination() async throws {
        let gate = DeliveryGate()
        let store = DicomInMemoryDeliveryOutbox()
        let fast = DeliveryFake(id: "fast")
        let engine = DicomDeliveryEngine(outbox: store, destinations: [
            "slow": DeliveryGatedDestination(id: "slow", gate: gate), "fast": fast
        ], owner: "engine")
        try await engine.enqueue([deliveryItem("long", destination: "slow")])
        let stop = DicomDeliveryCancellation()
        let running = Task { await engine.run(until: { stop.isCancelled }) }
        try await waitUntil { await gate.active == 1 }
        try await engine.enqueue([deliveryItem("next", destination: "slow"),
                                  deliveryItem("urgent", destination: "fast", priority: .stat)])
        try await waitUntil { try await store.fetch(states: [.delivered]).map(\.deliveryID) == ["urgent"] }
        let sending = try await store.fetch(states: [.leased])
        XCTAssertEqual(sending.map(\.deliveryID), ["long"])
        let waiting = try await store.fetch(states: [.pending])
        XCTAssertEqual(waiting.map(\.deliveryID), ["next"])
        stop.cancel()
        // With "next" due the loop looks at `stop` every 0.1 s; it must leave before the slot is free.
        try await Task.sleep(for: .milliseconds(300))
        await gate.release()
        await running.value
        await engine.drain()
        let peaks = await gate.peakByDestination
        XCTAssertEqual(peaks, ["slow": 1])
        let counts = try await store.counts()
        XCTAssertEqual(counts, [.delivered: 2, .pending: 1])
    }

    func test_sendLongerThanItsLease_isRenewedAndNotStartedAgain() async throws {
        let gate = DeliveryGate()
        let clock = DeliveryTestClock()
        let store = DicomInMemoryDeliveryOutbox()
        let inProgress = DicomDeliveriesInProgress()
        let engines = ["first", "second"].map { owner in
            DicomDeliveryEngine(outbox: store, destinations: ["slow": DeliveryGatedDestination(id: "slow", gate: gate)],
                                limits: .init(leaseSeconds: 10), owner: owner, clock: clock.now, inProgress: inProgress)
        }
        try await store.enqueue([deliveryItem("long", destination: "slow")])
        let running = Task { await engines[0].runOnce(now: clock.now()) }
        try await waitUntil { await gate.active == 1 }
        // The second engine, built for a new configuration, looks after the send of the first.
        for engine in engines {
            clock.advance(11)
            let again = await engine.runOnce(now: clock.now())
            XCTAssertEqual(again.attempted, 0)
            let leased = try await store.fetch(states: [.leased])
            XCTAssertEqual(leased.first?.leaseUntil, clock.now().addingTimeInterval(10))
            XCTAssertEqual(leased.first?.attempts, 1)
        }
        await gate.release()
        let report = await running.value
        XCTAssertEqual(report.delivered, 1)
        XCTAssertTrue(inProgress.isEmpty)
    }

    func test_cancelledSend_keepsItsSlotUntilItStops() async throws {
        let gate = DeliveryGate()
        let store = DicomInMemoryDeliveryOutbox()
        let engine = DicomDeliveryEngine(outbox: store,
            destinations: ["slow": DeliveryGatedDestination(id: "slow", gate: gate)], owner: "engine")
        try await engine.enqueue([deliveryItem("long", destination: "slow")])
        let running = Task { await engine.runOnce(now: Date()) }
        try await waitUntil { await gate.active == 1 }
        try await engine.cancel(deliveryID: "long")
        try await engine.enqueue([deliveryItem("next", destination: "slow")])
        let early = await engine.runOnce(now: Date())
        XCTAssertEqual(early.attempted, 0)
        await gate.release()
        _ = await running.value
        let cycle = await engine.admit(now: Date())
        XCTAssertFalse(cycle.isEmpty)
        try await waitUntil { await gate.active == 1 }
        await gate.release()
        let report = await engine.finish(cycle)
        XCTAssertEqual(report.delivered, 1)
        let peak = await gate.maximum
        XCTAssertEqual(peak, 1)
    }

    func test_backpressureDuringALongSend_admitsNothingAndRenewsItsLease() async throws {
        let gate = DeliveryGate()
        let clock = DeliveryTestClock()
        let store = DicomInMemoryDeliveryOutbox()
        let pressure = SwitchedBackpressure()
        let engine = DicomDeliveryEngine(outbox: store, destinations: [
            "slow": DeliveryGatedDestination(id: "slow", gate: gate), "fast": DeliveryFake(id: "fast")
        ], limits: .init(leaseSeconds: 10), backpressure: pressure, owner: "engine", clock: clock.now)
        try await engine.enqueue([deliveryItem("long", destination: "slow")])
        let running = Task { await engine.runOnce(now: clock.now()) }
        try await waitUntil { await gate.active == 1 }
        try await engine.enqueue([deliveryItem("urgent", destination: "fast", priority: .stat)])
        await pressure.pause()
        clock.advance(11)
        let report = await engine.runOnce(now: clock.now())
        XCTAssertTrue(report.paused)
        let counts = try await store.counts()
        XCTAssertEqual(counts, [.leased: 1, .pending: 1])
        await gate.release()
        let long = await running.value
        XCTAssertEqual(long.delivered, 1)
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try await !condition() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private actor SwitchedBackpressure: DicomDeliveryBackpressure {
    private var paused = false
    func pause() { paused = true }
    func admission() async -> DicomDeliveryAdmission { paused ? .pause(retryAfter: 1) : .proceed }
}
