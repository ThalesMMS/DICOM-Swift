//
//  DicomRecallCoordinator.swift
//  DicomCore
//
//  Coordinates retrieval of archived DICOM objects and validates the recalled representations.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public actor DicomRecallCoordinator {
    public struct Quotas: Sendable {
        public let maxConcurrentTransfers: Int
        public let maxInFlightBytes: Int64
        public let maxQueuedItems: Int
        public init(maxConcurrentTransfers: Int = 2, maxInFlightBytes: Int64 = 1_073_741_824,
                    maxQueuedItems: Int = 10_000) {
            self.maxConcurrentTransfers = maxConcurrentTransfers
            self.maxInFlightBytes = maxInFlightBytes
            self.maxQueuedItems = maxQueuedItems
        }
    }
    public enum Priority: Int, Sendable { case interactive, prefetch }
    private struct Waiter: Hashable {
        let transferID: String
        let index: Int
    }
    private struct Request {
        var manifest: DicomTransferManifest
        var remaining: Set<Int>
        /// When the manifest was last saved with a started item; nil until then.
        var savedAt: ContinuousClock.Instant?
        let continuation: CheckedContinuation<DicomTransferManifest, any Error>
    }
    private struct Flight {
        let id: UUID
        let item: DicomTransferManifest.Item
        let source: String
        let destination: String
        let order: Int
        /// An interrupted run may have started this item, whatever its manifest says.
        let isResumed: Bool
        var priority: Priority
        var waiters: Set<Waiter>
        var task: Task<Void, Never>?
    }
    private let lifecycle: (any DicomLifecycleEventEmitting)?
    private let providers: [String: any DicomStorageProvider]
    private let journal: DicomTransferJournal
    private let quotas: Quotas
    private let fileSystem: any DicomIngestFileSystem
    private var requests: [String: Request] = [:]
    private var flights: [UUID: Flight] = [:]
    private var byKey: [String: UUID] = [:]
    /// The flights not started when the last request came, the next one at the end. An aborted one stays until reached.
    private var queue: [UUID] = []
    private var sequence = 0
    private var activeCount = 0
    private var activeBytes: Int64 = 0
    private var placements: [DicomTransferManifest.Item: DicomObjectPlacement] = [:]
    /// The manifest names every item, so it is not saved for each one. What an interruption leaves out is checked at
    /// the destination by the resumed transfer, which copies nothing that is already there.
    private static let journalInterval: Duration = .seconds(1)

    public init(providers: [String: any DicomStorageProvider], journal: DicomTransferJournal,
                quotas: Quotas = .init(), fileSystem: any DicomIngestFileSystem = DicomLocalIngestFileSystem(),
                lifecycle: (any DicomLifecycleEventEmitting)? = nil) {
        self.lifecycle = lifecycle
        self.providers = providers
        self.journal = journal
        self.quotas = quotas
        self.fileSystem = fileSystem
    }

    public func recall(items: [DicomTransferManifest.Item], from sourceProviderID: String,
                       to destinationProviderID: String, priority: Priority = .interactive) async throws -> DicomTransferManifest {
        let fresh = items.map { item in var item = item; item.state = .pending; return item }
        let manifest = DicomTransferManifest(kind: priority == .interactive ? .recall : .prefetch,
            sourceProviderID: sourceProviderID, destinationProviderID: destinationProviderID, items: fresh)
        return try await submit(manifest, priority: priority)
    }

    private func validate(_ manifest: DicomTransferManifest) throws {
        guard providers[manifest.sourceProviderID] != nil else {
            throw DicomPlacementError.unknownProvider(manifest.sourceProviderID)
        }
        guard let destination = providers[manifest.destinationProviderID] else {
            throw DicomPlacementError.unknownProvider(manifest.destinationProviderID)
        }
        guard destination.tier == .online else { throw DicomStorageProviderError.io("Recall destination must be online") }
        guard quotas.maxConcurrentTransfers > 0, quotas.maxInFlightBytes >= 0, quotas.maxQueuedItems >= 0 else {
            throw DicomPlacementError.quotaExceeded("Invalid quotas")
        }
        var newKeys: Set<String> = []
        var descriptions: [String: DicomTransferManifest.Item] = [:]
        for item in manifest.items where item.state == .pending || item.state == .inFlight {
            guard item.byteCount >= 0, item.byteCount <= quotas.maxInFlightBytes else {
                throw DicomPlacementError.quotaExceeded("Object exceeds byte quota")
            }
            guard !item.objectKey.isEmpty, item.sha256.count == 64,
                  item.sha256.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
                throw DicomStorageProviderError.integrity("Invalid object identity")
            }
            if let prior = descriptions[item.objectKey], !Self.matches(prior, item) {
                throw DicomStorageProviderError.integrity("Conflicting object key")
            }
            descriptions[item.objectKey] = item
            if let id = byKey[item.objectKey], let flight = flights[id] {
                guard flight.source == manifest.sourceProviderID, flight.destination == manifest.destinationProviderID,
                      Self.matches(flight.item, item) else {
                    throw DicomStorageProviderError.integrity("Conflicting in-flight object key")
                }
            } else { newKeys.insert(item.objectKey) }
        }
        guard flights.values.filter({ $0.task == nil }).count + newKeys.count <= quotas.maxQueuedItems else {
            throw DicomPlacementError.quotaExceeded("Queue is full")
        }
    }

    private static func matches(_ a: DicomTransferManifest.Item, _ b: DicomTransferManifest.Item) -> Bool {
        a.sourceLocator == b.sourceLocator && a.destinationLocator == b.destinationLocator
            && a.byteCount == b.byteCount && a.sha256 == b.sha256
    }

    private func submit(_ submitted: DicomTransferManifest, priority: Priority,
                        isResumed: Bool = false) async throws -> DicomTransferManifest {
        var manifest = submitted
        try StoragePath.checkCancellation { false }
        guard requests[manifest.transferID] == nil else { throw DicomPlacementError.journal("Transfer already active") }
        try validate(manifest)
        let pending = Set(manifest.items.indices.filter {
            manifest.items[$0].state == .pending || manifest.items[$0].state == .inFlight
        })
        for index in pending {
            if let id = byKey[manifest.items[index].objectKey], flights[id]?.task != nil {
                manifest.items[index].state = .inFlight
            }
        }
        try journal.save(manifest)
        for item in manifest.items where item.state == .verified {
            placements[item] = .init(objectKey: item.objectKey, tier: .online,
                providerID: manifest.destinationProviderID, locator: item.destinationLocator,
                byteCount: item.byteCount, sha256: item.sha256, recordedAt: manifest.createdAt)
        }
        if pending.isEmpty { return manifest }
        let transfer = manifest
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: DicomStorageProviderError.cancelled); return }
                requests[transfer.transferID] = Request(manifest: transfer, remaining: pending, continuation: continuation)
                for index in pending.sorted() {
                    let item = transfer.items[index]
                    let waiter = Waiter(transferID: transfer.transferID, index: index)
                    if let id = byKey[item.objectKey], var flight = flights[id] {
                        flight.waiters.insert(waiter)
                        if priority.rawValue < flight.priority.rawValue { flight.priority = priority }
                        flights[id] = flight
                    } else {
                        let id = UUID()
                        sequence += 1
                        flights[id] = Flight(id: id, item: item, source: transfer.sourceProviderID,
                            destination: transfer.destinationProviderID, order: sequence, isResumed: isResumed,
                            priority: priority, waiters: [waiter], task: nil)
                        byKey[item.objectKey] = id
                    }
                }
                queue = flights.values.filter { $0.task == nil }
                    .sorted { ($0.priority.rawValue, $0.order) > ($1.priority.rawValue, $1.order) }.map(\.id)
                pump()
            }
        } onCancel: { Task { await self.cancel(transferID: transfer.transferID) } }
    }

    /// Saves the manifest of a transfer, unless it was saved less than an interval ago.
    private func checkpoint(_ transferID: String, isLast: Bool = false) throws {
        guard let request = requests[transferID] else { return }
        if !isLast, let savedAt = request.savedAt, savedAt.duration(to: .now) < Self.journalInterval { return }
        try journal.save(request.manifest)
        requests[transferID]?.savedAt = .now
    }

    private func pump() {
        var starting: [Flight] = []
        var transferIDs: Set<String> = []
        while activeCount < quotas.maxConcurrentTransfers, let id = queue.last {
            if let flight = flights[id], flight.task == nil, !flight.waiters.isEmpty {
                guard flight.item.byteCount <= quotas.maxInFlightBytes - activeBytes else { break }
                activeCount += 1
                activeBytes += flight.item.byteCount
                starting.append(flight)
                for waiter in flight.waiters {
                    requests[waiter.transferID]?.manifest.items[waiter.index].state = .inFlight
                    transferIDs.insert(waiter.transferID)
                }
            }
            queue.removeLast()
        }
        // Saved before the first item of a transfer starts.
        for transferID in transferIDs {
            do { try checkpoint(transferID) } catch { abort(transferID, error: error) }
        }
        var hasRoom = false
        for flight in starting {
            if flights[flight.id] == nil {
                activeCount -= 1
                activeBytes -= flight.item.byteCount
                hasRoom = true
            } else {
                start(flight)
            }
        }
        if hasRoom { pump() }
    }

    private func start(_ flight: Flight) {
        let source = providers[flight.source]!
        let destination = providers[flight.destination]!
        let stage = journal.directory.appendingPathComponent("staging").appendingPathComponent(flight.id.uuidString)
        let fileSystem = self.fileSystem
        flights[flight.id]?.task = Task.detached {
            let result: Result<Void, any Error>
            do {
                try await Self.transfer(flight.item, isResumed: flight.isResumed, source: source, destination: destination,
                                        stage: stage, fileSystem: fileSystem)
                result = .success(())
            } catch { result = .failure(error) }
            await self.finish(flight.id, result: result)
        }
    }

    private static func transfer(_ item: DicomTransferManifest.Item, isResumed: Bool,
                                 source: any DicomStorageProvider, destination: any DicomStorageProvider, stage: URL,
                                 fileSystem: any DicomIngestFileSystem) async throws {
        try StoragePath.checkCancellation { false }
        try fileSystem.createDirectory(stage)
        defer { try? fileSystem.remove(stage) }
        let download = stage.appendingPathComponent("object")
        if isResumed, let cleaner = destination as? any StoragePartialCleaning {
            try await cleaner.discardPartial(item.destinationLocator)
        }
        if try await destination.head(item.destinationLocator) == nil {
            guard let sourceInfo = try await source.head(item.sourceLocator) else {
                throw DicomStorageProviderError.notFound(item.sourceLocator)
            }
            guard sourceInfo.byteCount == item.byteCount else { throw DicomStorageProviderError.integrity("Source size") }
            _ = try await source.get(item.sourceLocator, to: download, expectedSHA256: item.sha256, isCancelled: { Task.isCancelled })
            try verify(download, item: item, fileSystem: fileSystem)
            try StoragePath.checkCancellation { false }
            _ = try await destination.put(download, locator: item.destinationLocator, expectedSHA256: item.sha256,
                                          isCancelled: { Task.isCancelled })
        }
        // Also handles publication completed just before an interrupted journal update.
        let verification = stage.appendingPathComponent("verification")
        _ = try await destination.get(item.destinationLocator, to: verification, expectedSHA256: item.sha256,
                                      isCancelled: { Task.isCancelled })
        try verify(verification, item: item, fileSystem: fileSystem)
        try StoragePath.checkCancellation { false }
    }

    private static func verify(_ url: URL, item: DicomTransferManifest.Item,
                               fileSystem: any DicomIngestFileSystem) throws {
        let actual = try StoragePath.info(url, locator: item.destinationLocator, fileSystem: fileSystem)
        guard actual.sha256 == item.sha256, actual.byteCount == item.byteCount else {
            throw DicomStorageProviderError.integrity(item.objectKey)
        }
    }

    private func finish(_ id: UUID, result: Result<Void, any Error>) async {
        var events: [DicomLifecycleEvent] = []
        var completed: [Request] = []
        guard let flight = flights.removeValue(forKey: id) else { return }
        if byKey[flight.item.objectKey] == id { byKey.removeValue(forKey: flight.item.objectKey) }
        activeCount -= 1
        activeBytes -= flight.item.byteCount
        for waiter in flight.waiters {
            guard requests[waiter.transferID] != nil else { continue }
            let state: DicomTransferManifest.RecallState
            switch result {
            case .success: state = .verified
            case .failure(let error): state = .failed(String(describing: error))
            }
            // In place, without a copy of the items for each one that finishes.
            requests[waiter.transferID]?.manifest.items[waiter.index].state = state
            requests[waiter.transferID]?.remaining.remove(waiter.index)
            let isLast = requests[waiter.transferID]?.remaining.isEmpty == true
            do {
                try checkpoint(waiter.transferID, isLast: isLast)
                if state == .verified, let item = requests[waiter.transferID]?.manifest.items[waiter.index] {
                    events.append(try DicomLifecycleEvent(kind: .available, subject: .init(objectCount: 1),
                        sourceKind: "recall", sourceRef: waiter.transferID + ":" + item.objectKey,
                        durability: .fileSynced))
                    placements[item] = .init(objectKey: item.objectKey, tier: .online, providerID: flight.destination,
                        locator: item.destinationLocator, byteCount: item.byteCount, sha256: item.sha256)
                }
                if isLast, let request = requests.removeValue(forKey: waiter.transferID) { completed.append(request) }
            } catch { abort(waiter.transferID, error: error) }
        }
        for event in events { await lifecycle?.emit(event) }
        for request in completed { request.continuation.resume(returning: request.manifest) }
        pump()
    }

    public func cancel(transferID: String) {
        abort(transferID, error: DicomStorageProviderError.cancelled)
        pump()
    }

    private func abort(_ transferID: String, error: any Error) {
        guard let request = requests.removeValue(forKey: transferID) else { return }
        for id in Array(flights.keys) {
            guard var flight = flights[id] else { continue }
            flight.waiters = flight.waiters.filter { $0.transferID != transferID }
            flights[id] = flight
            if flight.waiters.isEmpty {
                if let task = flight.task {
                    // Keep ownership until cooperative cancellation has finished all destination I/O.
                    task.cancel()
                } else {
                    if byKey[flight.item.objectKey] == id { byKey.removeValue(forKey: flight.item.objectKey) }
                    flights.removeValue(forKey: id)
                }
            }
        }
        // Leave pending/inFlight states durable for resume; cancellation is not object failure. Without this save, a
        // resume verifies again what finished since the last one.
        try? journal.save(request.manifest)
        request.continuation.resume(throwing: error)
    }

    /// Runs the manifests of the journal that have unfinished items. With `isInterrupted`, a run that ended may have
    /// left partial files at the destination, and they are removed. Without it nothing of these manifests has started:
    /// a partial file is of another transfer, which may still be writing it.
    public func resume(isInterrupted: Bool = true) async throws -> [DicomTransferManifest] {
        guard requests.isEmpty, activeCount == 0 else { throw DicomPlacementError.journal("Coordinator is active") }
        // A new owner restarts incomplete downloads, never trusts leftover partial bytes.
        let stage = journal.directory.appendingPathComponent("staging")
        if try fileSystem.exists(stage) { try fileSystem.remove(stage) }
        let pending = try journal.pending()
        let results = await withTaskGroup(of: (Int, Result<DicomTransferManifest, any Error>).self) { group in
            for (index, manifest) in pending.enumerated() {
                group.addTask {
                    do {
                        let result = try await self.submit(manifest,
                            priority: manifest.kind == .prefetch ? .prefetch : .interactive, isResumed: isInterrupted)
                        return (index, .success(result))
                    } catch { return (index, .failure(error)) }
                }
            }
            var results: [(Int, Result<DicomTransferManifest, any Error>)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }
        }
        return try results.map { try $0.1.get() }
    }

    public func placement(after item: DicomTransferManifest.Item) throws -> DicomObjectPlacement {
        guard item.state == .verified, let placement = placements[item] else {
            throw DicomStorageProviderError.integrity("Item has no verified placement in this coordinator")
        }
        return placement
    }
}
