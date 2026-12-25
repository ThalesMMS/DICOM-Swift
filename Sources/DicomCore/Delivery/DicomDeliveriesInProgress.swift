//
//  DicomDeliveriesInProgress.swift
//  DicomCore
//
//  Sends that one or more engines admitted and that have not settled yet.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The sends in progress of a host. Engines that follow one another over the same outbox, for example after a change of
/// configuration, share one instance: each renews the leases, counts the sends and cancels the deliveries of the others.
public final class DicomDeliveriesInProgress: @unchecked Sendable {
    struct Delivery: Sendable {
        let id: UUID
        let item: DicomDeliveryItem
        let leaseOwner: String
        var leaseUntil: Date
        let cancellation: DicomDeliveryCancellation
        let task: Task<DicomDeliveryAttemptResult, Never>
    }

    private let lock = NSLock()
    private var deliveries: [UUID: Delivery] = [:]
    private var waiters: [(ids: Set<UUID>, continuation: CheckedContinuation<Void, Never>)] = []

    public init() {}

    public var isEmpty: Bool { lock.withLock { deliveries.isEmpty } }

    /// Asks the sends of a delivery to stop. The outbox keeps its own state, which the caller changes.
    public func cancel(deliveryID: String) {
        for delivery in all where delivery.item.deliveryID == deliveryID {
            delivery.cancellation.cancel()
            delivery.task.cancel()
        }
    }

    var all: [Delivery] { lock.withLock { Array(deliveries.values) } }

    func insert(_ delivery: Delivery) { lock.withLock { deliveries[delivery.id] = delivery } }

    func remove(_ id: UUID) {
        let finished = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            deliveries[id] = nil
            for index in waiters.indices { waiters[index].ids.remove(id) }
            let finished = waiters.filter { $0.ids.isEmpty }.map { $0.continuation }
            waiters.removeAll { $0.ids.isEmpty }
            return finished
        }
        for continuation in finished { continuation.resume() }
    }

    /// Extends the leases past their half-life. A lease that expired while the process was suspended still belongs to
    /// its send as long as nobody released it.
    func renewLeases(in outbox: any DicomDeliveryOutboxStoring, now: Date, leaseSeconds: TimeInterval) async throws {
        for delivery in all where !delivery.cancellation.isCancelled
            && delivery.leaseUntil.timeIntervalSince(now) < leaseSeconds / 2 {
            let until = now.addingTimeInterval(leaseSeconds)
            try await outbox.renewLease(deliveryID: delivery.item.deliveryID, leaseOwner: delivery.leaseOwner,
                                        until: until)
            lock.withLock { () -> Void in deliveries[delivery.id]?.leaseUntil = until }
        }
    }

    /// Waits for the sends in progress now, and not for the ones admitted later.
    func waitForCurrent() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isIdle = lock.withLock { () -> Bool in
                guard !deliveries.isEmpty else { return true }
                waiters.append((Set(deliveries.keys), continuation))
                return false
            }
            if isIdle { continuation.resume() }
        }
    }
}
