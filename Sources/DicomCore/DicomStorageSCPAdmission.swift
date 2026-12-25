//
//  DicomStorageSCPAdmission.swift
//  DicomCore
//
//  Checks storage availability and authorization before admitting DICOM storage requests.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

public enum DicomStorageSCPPressureReason: String, Codable, Equatable, Sendable {
    case associationLimit
    case peerConnectionLimit
    case storeRequestLimit
    case stagedByteLimit
    case associationObjectLimit
    case associationByteLimit
    case insufficientStorage
    case shuttingDown
}

public enum DicomStorageSCPListenerFault: Equatable, Sendable {
    case portUnavailable(String)
    case tlsConfiguration(String)
    case workerTerminated(String)
}

public struct DicomStorageSCPMetrics: Equatable, Sendable {
    public var activeAssociations: Int
    public var queuedAssociations: Int
    public var admittedAssociations: Int
    public var rejectedAssociations: Int
    public var inFlightStoreRequests: Int
    public var outstandingOperations: Int
    public var stagedBytes: Int64
    public var recentFailureCount: Int
    public var lastActivity: Date?
    public var listenerFault: DicomStorageSCPListenerFault?

    public init(
        activeAssociations: Int = 0,
        queuedAssociations: Int = 0,
        admittedAssociations: Int = 0,
        rejectedAssociations: Int = 0,
        inFlightStoreRequests: Int = 0,
        outstandingOperations: Int = 0,
        stagedBytes: Int64 = 0,
        recentFailureCount: Int = 0,
        lastActivity: Date? = nil,
        listenerFault: DicomStorageSCPListenerFault? = nil
    ) {
        self.activeAssociations = activeAssociations
        self.queuedAssociations = queuedAssociations
        self.admittedAssociations = admittedAssociations
        self.rejectedAssociations = rejectedAssociations
        self.outstandingOperations = outstandingOperations
        self.inFlightStoreRequests = inFlightStoreRequests
        self.stagedBytes = stagedBytes
        self.recentFailureCount = recentFailureCount
        self.lastActivity = lastActivity
        self.listenerFault = listenerFault
    }
}

public protocol DicomStoragePreflightChecking: Sendable {
    func checkStorageAvailability(requiredBytes: Int64) throws
}

/// Checks the free space of a volume against a reserve. Copies share one measurement: asking the volume is slow,
/// and a fragment is checked with the governor's lock held, so the bytes admitted since the last answer are taken
/// from it instead, until `remeasureBytes` were admitted or `measurementLifetime` passed. A refusal always comes
/// from a new measurement, so freed space is seen at once.
public struct DicomFileStoragePreflight: DicomStoragePreflightChecking {
    public let directoryURL: URL
    public let reserveBytes: Int64
    private let budget: DicomVolumeCapacityBudget

    public init(directoryURL: URL, reserveBytes: Int64 = 64 * 1_024 * 1_024) {
        self.init(directoryURL: directoryURL, reserveBytes: reserveBytes, availableBytes: {
            // A URL keeps the resource values it already read.
            var url = directoryURL
            url.removeAllCachedResourceValues()
            let values = try url.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])
            return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
        })
    }

    init(directoryURL: URL, reserveBytes: Int64 = 64 * 1_024 * 1_024,
         remeasureBytes: Int64 = 16 * 1_024 * 1_024, measurementLifetime: TimeInterval = 1,
         availableBytes: @escaping @Sendable () throws -> Int64?) {
        self.directoryURL = directoryURL
        self.reserveBytes = reserveBytes
        budget = DicomVolumeCapacityBudget(remeasureBytes: remeasureBytes, measurementLifetime: measurementLifetime,
                                           availableBytes: availableBytes)
    }

    public func checkStorageAvailability(requiredBytes: Int64) throws {
        guard requiredBytes >= 0, try budget.admit(requiredBytes, reserve: reserveBytes) else {
            throw DicomStorageSCPAdmissionError.insufficientStorage(requiredBytes: requiredBytes)
        }
    }
}

/// The last measured capacity and the bytes admitted against it since, both under `lock`.
private final class DicomVolumeCapacityBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let remeasureBytes: Int64
    private let measurementLifetime: TimeInterval
    private let availableBytes: @Sendable () throws -> Int64?
    private var measurement: (available: Int64, taken: DispatchTime)?
    private var admittedBytes: Int64 = 0

    init(remeasureBytes: Int64, measurementLifetime: TimeInterval,
         availableBytes: @escaping @Sendable () throws -> Int64?) {
        self.remeasureBytes = remeasureBytes
        self.measurementLifetime = measurementLifetime
        self.availableBytes = availableBytes
    }

    func admit(_ bytes: Int64, reserve: Int64) throws -> Bool {
        try lock.withLock {
            if let measurement, measurement.taken.secondsElapsed < measurementLifetime,
               bytes <= remeasureBytes - admittedBytes,
               Self.fits(bytes, available: measurement.available - admittedBytes, reserve: reserve) {
                admittedBytes += bytes
                return true
            }
            measurement = nil
            guard let available = try availableBytes(),
                  Self.fits(bytes, available: available, reserve: reserve) else { return false }
            measurement = (available: available, taken: DispatchTime.now())
            admittedBytes = bytes
            return true
        }
    }

    private static func fits(_ bytes: Int64, available: Int64, reserve: Int64) -> Bool {
        available >= reserve && bytes <= available - reserve
    }
}

public struct NoopDicomStoragePreflight: DicomStoragePreflightChecking {
    public init() {}
    public func checkStorageAvailability(requiredBytes: Int64) throws {}
}

public enum DicomStorageSCPAdmissionError: LocalizedError, Equatable, Sendable {
    case refused(DicomStorageSCPPressureReason)
    case messageTooLarge(limit: Int64)
    case insufficientStorage(requiredBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case .refused(let reason):
            return "Storage SCP refused work because the \(reason.rawValue) limit was reached."
        case .messageTooLarge(let limit):
            return "The incoming DICOM object exceeds the \(limit)-byte receive limit."
        case .insufficientStorage(let requiredBytes):
            return "The Storage SCP does not have reserved capacity for a \(requiredBytes)-byte object."
        }
    }
}

public final class DicomStorageSCPResourceGovernor: @unchecked Sendable {
    private let lock = NSLock()
    private let configuration: DicomStorageSCPConfiguration
    private var metrics = DicomStorageSCPMetrics()
    private var activePeers: [String: Int] = [:]
    private var accepting = true

    public init(configuration: DicomStorageSCPConfiguration) {
        self.configuration = configuration
    }

    func admitAssociation(peer: String) -> DicomStorageSCPPressureReason? {
        lock.withLock {
            guard accepting else { return .shuttingDown }
            guard metrics.activeAssociations < configuration.maximumConcurrentAssociations else {
                rejectLocked()
                return .associationLimit
            }
            guard activePeers[peer, default: 0] < configuration.maximumConnectionsPerPeer else {
                rejectLocked()
                return .peerConnectionLimit
            }
            metrics.activeAssociations += 1
            metrics.admittedAssociations += 1
            metrics.lastActivity = Date()
            activePeers[peer, default: 0] += 1
            return nil
        }
    }

    func releaseAssociation(peer: String) {
        lock.withLock {
            metrics.activeAssociations = max(0, metrics.activeAssociations - 1)
            if let count = activePeers[peer], count > 1 {
                activePeers[peer] = count - 1
            } else {
                activePeers.removeValue(forKey: peer)
            }
            metrics.lastActivity = Date()
        }
    }

    func beginOperation(limit: Int) -> Bool {
        lock.withLock {
            guard accepting, metrics.outstandingOperations < limit else { return false }
            metrics.outstandingOperations += 1
            metrics.lastActivity = Date()
            return true
        }
    }

    func endOperation() {
        lock.withLock {
            metrics.outstandingOperations = max(0, metrics.outstandingOperations - 1)
            metrics.lastActivity = Date()
        }
    }

    func beginStore() -> DicomStorageSCPPressureReason? {
        lock.withLock {
            guard accepting else { return .shuttingDown }
            guard metrics.inFlightStoreRequests < configuration.maximumInFlightStoreRequests else {
                return .storeRequestLimit
            }
            metrics.inFlightStoreRequests += 1
            metrics.lastActivity = Date()
            return nil
        }
    }

    func endStore() {
        lock.withLock {
            metrics.inFlightStoreRequests = max(0, metrics.inFlightStoreRequests - 1)
            metrics.lastActivity = Date()
        }
    }

    func reserveStagedBytes(_ bytes: Int64) -> Bool {
        lock.withLock {
            guard bytes >= 0, metrics.stagedBytes <= configuration.maximumStagedBytes - bytes else {
                return false
            }
            metrics.stagedBytes += bytes
            metrics.lastActivity = Date()
            return true
        }
    }

    func releaseStagedBytes(_ bytes: Int64) {
        lock.withLock {
            metrics.stagedBytes = max(0, metrics.stagedBytes - bytes)
            metrics.lastActivity = Date()
        }
    }

    /// Serialize capacity checks and writes across associations sharing this governor.
    func appendReceivedFragment(_ fragment: Data, to file: DicomReceivedPart10File,
                                preflight: any DicomStoragePreflightChecking) throws {
        try lock.withLock {
            try preflight.checkStorageAvailability(requiredBytes: Int64(fragment.count))
            try file.append(fragment)
        }
    }

    func recordFailure() {
        lock.withLock { failureLocked() }
    }

    func stopAccepting() {
        lock.withLock {
            accepting = false
            metrics.lastActivity = Date()
        }
    }

    func setFault(_ fault: DicomStorageSCPListenerFault) {
        lock.withLock {
            metrics.listenerFault = fault
            failureLocked()
        }
    }

    func snapshot() -> DicomStorageSCPMetrics {
        lock.withLock { metrics }
    }

    private func rejectLocked() {
        metrics.rejectedAssociations += 1
        failureLocked()
    }

    private func failureLocked() {
        metrics.recentFailureCount += 1
        metrics.lastActivity = Date()
    }
}


extension DicomFileStoragePreflight: DicomIngestDiskCapacityChecking {
    public func checkCapacity(required: Int64, at root: URL) throws {
        do { try checkStorageAvailability(requiredBytes: required) }
        catch is DicomStorageSCPAdmissionError { throw DicomIngestError.diskFull(required: required, available: nil) }
        catch { throw DicomIngestError.mapped(error, path: root, required: required) }
    }
}
