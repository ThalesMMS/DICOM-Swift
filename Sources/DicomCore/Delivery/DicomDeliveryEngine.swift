//
//  DicomDeliveryEngine.swift
//  DicomCore
//
//  Queues DICOM deliveries, executes pending transfers, and settles cancellation or retry outcomes.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Deliveries leased together, whose sends have started. `DicomDeliveryEngine.finish(_:)` records their outcomes.
public struct DicomDeliveryCycle: Sendable {
    public internal(set) var report = DicomDeliveryCycleReport()
    var deliveries: [DicomDeliveriesInProgress.Delivery] = []
    public var isEmpty: Bool { deliveries.isEmpty }
}

public actor DicomDeliveryEngine {
    private let authorizer: (any DicomAuthorizing)?
    private let principalProvider: (@Sendable (DicomDeliveryItem) async -> DicomPrincipal?)?
    private let audit: DicomAuditRecorder?
    private let outbox: any DicomDeliveryOutboxStoring
    private let destinations: [String: any DicomDeliveryDestination]
    private let retryPolicy: DicomDeliveryRetryPolicy
    private let limits: DicomDeliveryLimits
    private let backpressure: any DicomDeliveryBackpressure
    private let owner: String
    private let clock: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let globalBandwidth: DicomBandwidthLimiter?
    private let destinationBandwidth: [String: DicomBandwidthLimiter]
    private let inProgress: DicomDeliveriesInProgress

    public init(outbox: any DicomDeliveryOutboxStoring,
                destinations: [String: any DicomDeliveryDestination], retryPolicy: DicomDeliveryRetryPolicy = .init(),
                limits: DicomDeliveryLimits = .init(),
                backpressure: any DicomDeliveryBackpressure = DicomDeliveryNoBackpressure(), owner: String,
                clock: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
                    try await Task.sleep(for: .seconds($0))
                }, authorizer: (any DicomAuthorizing)? = nil,
                principalProvider: (@Sendable (DicomDeliveryItem) async -> DicomPrincipal?)? = nil,
                audit: DicomAuditRecorder? = nil, inProgress: DicomDeliveriesInProgress = .init()) {
        self.inProgress = inProgress
        self.authorizer = authorizer; self.principalProvider = principalProvider; self.audit = audit
        self.outbox = outbox
        self.destinations = destinations
        self.retryPolicy = retryPolicy
        self.limits = limits
        self.backpressure = backpressure
        self.owner = owner
        self.clock = clock
        self.sleep = sleep
        globalBandwidth = limits.globalBytesPerSecond.map {
            DicomBandwidthLimiter(bytesPerSecond: $0, clock: clock, sleep: sleep)
        }
        destinationBandwidth = limits.perDestinationBytesPerSecond.mapValues {
            DicomBandwidthLimiter(bytesPerSecond: $0, clock: clock, sleep: sleep)
        }
    }

    public func enqueue(_ items: [DicomDeliveryItem]) async throws {
        guard items.allSatisfy({ destinations[$0.destinationID] != nil }) else {
            throw DicomDeliveryOutboxError.invalidItem
        }
        try await outbox.enqueue(items)
    }

    /// Leases what is due and has a free slot, sends it and waits for the outcomes. Another call may run meanwhile: it
    /// takes only the slots still free.
    public func runOnce(now: Date) async -> DicomDeliveryCycleReport {
        await finish(admit(now: now))
    }

    /// Leases what is due and has a free slot, and starts sending it. Pass the result to `finish(_:)`; a host that
    /// admits again before that keeps a slow destination from holding the others.
    public func admit(now: Date) async -> DicomDeliveryCycle {
        var cycle = DicomDeliveryCycle()
        do {
            // Before the expired leases are released: a send longer than its lease must not start a second time.
            try await inProgress.renewLeases(in: outbox, now: now, leaseSeconds: limits.leaseSeconds)
            try await outbox.releaseExpiredLeases(now: now)
            if case .pause(let seconds) = await backpressure.admission() {
                cycle.report.paused = true
                cycle.report.retryAfter = seconds
                return cycle
            }
            let leaseOwner = owner + ":" + UUID().uuidString
            var slots = destinations.mapValues { limits.perDestinationMaxConcurrent[$0.id, default: 1] }
            // The outbox counts the live leases. A cancelled send has none, and uses its slot until it stops.
            let stopping = inProgress.all.filter { $0.cancellation.isCancelled }
            for delivery in stopping { slots[delivery.item.destinationID]? -= 1 }
            let items = try await outbox.lease(max: limits.globalMaxConcurrent - stopping.count, owner: leaseOwner,
                now: now, leaseSeconds: limits.leaseSeconds, statShare: limits.statShare, destinationSlots: slots)
            for item in items {
                let cancellation = DicomDeliveryCancellation()
                let delivery = DicomDeliveriesInProgress.Delivery(id: UUID(), item: item, leaseOwner: leaseOwner,
                    leaseUntil: item.leaseUntil ?? now.addingTimeInterval(limits.leaseSeconds),
                    cancellation: cancellation, task: send(item, cancellation: cancellation))
                inProgress.insert(delivery)
                cycle.deliveries.append(delivery)
            }
        } catch { cycle.report.errors.append(String(describing: error)) }
        return cycle
    }

    private func send(_ item: DicomDeliveryItem,
                      cancellation: DicomDeliveryCancellation) -> Task<DicomDeliveryAttemptResult, Never> {
        let destination = destinations[item.destinationID]!
        let global = globalBandwidth
        let bandwidth = destinationBandwidth[item.destinationID]
        let store = outbox
        let authorizer = self.authorizer
        let principalProvider = self.principalProvider
        let audit = self.audit
        return Task {
            do {
                if try await store.isDelivered(destinationID: item.destinationID,
                                               idempotencyKey: item.idempotencyKey) {
                    return .delivered(.init(status: "alreadyDelivered"))
                }
                if cancellation.isCancelled { return .failed(.cancelled, "Cancelled", retryAfter: nil) }
                try await global?.acquire(bytes: item.byteCount)
                try await bandwidth?.acquire(bytes: item.byteCount)
                if cancellation.isCancelled || Task.isCancelled {
                    return .failed(.cancelled, "Cancelled", retryAfter: nil)
                }
                if let authorizer {
                    guard let resource = item.resource,
                          let principal = await principalProvider?(item) else {
                        return .failed(.cancelled, "authorizationRevoked", retryAfter: nil)
                    }
                    let access = DicomEnforcement(principal: principal, authorizer: authorizer,
                        audit: audit, context: .init(protocol: .local))
                    guard try await access.check(.route, resource, filtering: true) else {
                        return .failed(.cancelled, "authorizationRevoked", retryAfter: nil)
                    }
                }
                return await destination.deliver(item, isCancelled: { cancellation.isCancelled })
            } catch is CancellationError {
                return .failed(.cancelled, "Cancelled", retryAfter: nil)
            } catch { return .failed(.transient, String(describing: error), retryAfter: nil) }
        }
    }

    /// Waits for the sends of a cycle and records their outcomes. Cancelling the caller cancels the sends.
    public func finish(_ cycle: DicomDeliveryCycle) async -> DicomDeliveryCycleReport {
        var report = cycle.report
        await withTaskGroup(of: (DicomDeliveriesInProgress.Delivery, DicomDeliveryAttemptResult).self) { group in
            for delivery in cycle.deliveries {
                group.addTask {
                    await withTaskCancellationHandler {
                        (delivery, await delivery.task.value)
                    } onCancel: { delivery.task.cancel() }
                }
            }
            for await (delivery, result) in group {
                report.attempted += 1
                do {
                    let settlement: DicomDeliverySettlement
                    if delivery.cancellation.isCancelled {
                        settlement = .cancel
                    } else {
                        settlement = try self.settlement(result, item: delivery.item, now: clock())
                    }
                    try await outbox.settle(deliveryID: delivery.item.deliveryID, leaseOwner: delivery.leaseOwner,
                                            settlement: settlement)
                    if case .complete = settlement { report.delivered += 1 }
                } catch { report.errors.append(String(describing: error)) }
                inProgress.remove(delivery.id)
            }
        }
        return report
    }

    private func settlement(_ result: DicomDeliveryAttemptResult, item: DicomDeliveryItem,
                            now: Date) throws -> DicomDeliverySettlement {
        switch result {
        case .delivered(let receipt): return .complete(receipt, derived: [])
        case .partial(let receipt):
            guard case .objects(let files) = item.payload else { return .complete(receipt, derived: []) }
            let refused = receipt.perObject.filter { !$0.accepted }
            var derived: [DicomDeliveryItem] = []
            let transient = refused.filter { $0.errorClass == .transient }
            if !transient.isEmpty {
                var retry = try self.item(derivedFrom: item, suffix: "#retry\(item.attempts)", files: files,
                    objects: transient, now: now)
                let retryAt = retryPolicy.nextAttempt(after: item.attempts, class: .transient, now: now)
                retry.state = retryAt == nil ? .deadLetter : .retryWait
                retry.nextAttemptAt = retryAt ?? now
                retry.lastErrorClass = .transient
                retry.lastError = retryAt == nil ? "Per-object retry budget exhausted" : "Transient per-object refusal"
                derived.append(retry)
            }
            // Repeating a definitive refusal cannot help, but the operator must know the peer lacks these objects.
            let rejected = refused.filter { $0.errorClass != .transient }
            if let first = rejected.first {
                var dead = try self.item(derivedFrom: item, suffix: "#rejected\(item.attempts)", files: files,
                    objects: rejected, now: now)
                let errorClass = first.errorClass ?? .rejectedByDestination
                dead.state = .deadLetter
                dead.lastErrorClass = errorClass
                dead.lastError = errorClass.rawValue
                derived.append(dead)
            }
            return .complete(receipt, derived: derived)
        case .failed(let errorClass, let message, let retryAfter):
            if errorClass == .cancelled, message == "authorizationRevoked" {
                return .cancelWithReason("authorizationRevoked")
            }
            return .fail(errorClass, message, retryAt: retryPolicy.nextAttempt(after: item.attempts,
                class: errorClass, previousClass: item.lastErrorClass, retryAfter: retryAfter, now: now))
        case .uncertain(let message):
            return .fail(.uncertain, message, retryAt: retryPolicy.nextAttempt(after: item.attempts,
                class: .uncertain, previousClass: item.lastErrorClass, now: now))
        }
    }

    /// A new item with only the files of `objects`, under its own idempotency key.
    private func item(derivedFrom item: DicomDeliveryItem, suffix: String, files: [URL],
                      objects: [DicomDeliveryReceipt.Object], now: Date) throws -> DicomDeliveryItem {
        let uids = Set(objects.map(\.sopInstanceUID))
        let subset = try files.filter { uids.contains(try DicomStoreRequest(part10FileAt: $0).sopInstanceUID) }
        guard !subset.isEmpty else { throw DicomDeliveryOutboxError.invalidItem }
        var derived = DicomDeliveryItem(eventID: item.eventID, destinationID: item.destinationID,
            destinationKind: item.destinationKind, idempotencyKey: item.idempotencyKey + suffix,
            priority: item.priority, payload: .objects(subset), byteCount: try subset.reduce(0) {
                $0 + Int64(try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }, now: now, resource: item.resource)
        derived.attempts = item.attempts
        return derived
    }

    public func cancel(deliveryID: String) async throws {
        inProgress.cancel(deliveryID: deliveryID)
        try await outbox.cancel(deliveryID: deliveryID)
    }
    /// Existing uncertain deadlines are durable and must not be shortened on restart.
    public func resume(now: Date) async throws { try await outbox.releaseExpiredLeases(now: now) }
    /// Waits for admitted attempts; queued retries are left durable for a subsequent run.
    public func drain() async { await inProgress.waitForCurrent() }
    /// Admits deliveries as slots become free, and returns once the sends it started have settled.
    public func run(until stop: @Sendable () -> Bool) async {
        await withDiscardingTaskGroup { group in
            while !stop() && !Task.isCancelled {
                let cycle = await admit(now: clock())
                if !cycle.isEmpty { group.addTask { _ = await self.finish(cycle) } }
                do {
                    let due = try await outbox.fetch(states: [.pending, .retryWait, .uncertain])
                        .filter { destinations[$0.destinationID] != nil }
                        .map(\.nextAttemptAt).min()
                    let delay = cycle.report.retryAfter ?? due.map { $0.timeIntervalSince(clock()) } ?? 1
                    // What is due and was not admitted waits for the slot of a send in progress.
                    let shortest = cycle.isEmpty && !inProgress.isEmpty ? 0.1 : 0.01
                    try await sleep(min(1, max(shortest, delay)))
                } catch { return }
            }
        }
    }
}
