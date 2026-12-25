//
//  DicomDIMSEServiceSCU.swift
//  DicomCore
//
//  Synchronous DIMSE SCU implementation.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

/// Synchronous DIMSE SCU implementation.
///
/// Network I/O, retry backoff, and bandwidth pacing block the calling thread. Callers that bridge
/// this API to Swift concurrency must run it on a dedicated blocking executor rather than a
/// cooperative executor thread.
public struct DicomDIMSEServiceSCU {
    public var configuration: DicomDIMSEConnectionConfiguration
    public var auditLogger: DicomNetworkAuditLogging?
    /// Receives every PDU this SCU sends and receives; nil, the default, installs nothing (issue #3381).
    public var pduTraceObserver: DicomPDUTraceObserver?
    /// The set to read the text of C-FIND responses in when they declare none, or one that it is not valid in.
    public var fallbackCharacterSet: DicomSpecificCharacterSet?
    let circuitBreaker: DicomNetworkCircuitBreaker?
    let transportFactory: (() throws -> DicomAssociationTransport)?
    let operationHandle: DicomDIMSEOperationHandle?
    let associationPool: DicomDIMSEAssociationPool?

    public init(configuration: DicomDIMSEConnectionConfiguration,
                auditLogger: DicomNetworkAuditLogging? = nil,
                circuitBreaker: DicomNetworkCircuitBreaker? = nil,
                operationHandle: DicomDIMSEOperationHandle? = nil) {
        self.init(configuration: configuration,
                  auditLogger: auditLogger,
                  circuitBreaker: circuitBreaker,
                  operationHandle: operationHandle,
                  transportFactory: nil,
                  associationPool: nil)
    }

    init(configuration: DicomDIMSEConnectionConfiguration,
         auditLogger: DicomNetworkAuditLogging? = nil,
         circuitBreaker: DicomNetworkCircuitBreaker? = nil,
         operationHandle: DicomDIMSEOperationHandle? = nil,
         transportFactory: (() throws -> DicomAssociationTransport)? = nil,
         associationPool: DicomDIMSEAssociationPool? = nil) {
        self.configuration = configuration
        self.auditLogger = auditLogger
        self.transportFactory = transportFactory
        self.operationHandle = operationHandle
        self.associationPool = associationPool
        if let circuitBreaker {
            self.circuitBreaker = circuitBreaker
        } else if let policy = configuration.circuitBreakerPolicy {
            self.circuitBreaker = DicomNetworkCircuitBreaker(policy: policy)
        } else {
            self.circuitBreaker = nil
        }
    }

    func replacingRuntimeDependencies(
        auditLogger: DicomNetworkAuditLogging?,
        circuitBreaker: DicomNetworkCircuitBreaker?,
        operationHandle: DicomDIMSEOperationHandle?
    ) -> DicomDIMSEServiceSCU {
        var scu = DicomDIMSEServiceSCU(
            configuration: configuration,
            auditLogger: auditLogger,
            circuitBreaker: circuitBreaker,
            operationHandle: operationHandle,
            transportFactory: transportFactory,
            associationPool: associationPool
        )
        scu.pduTraceObserver = pduTraceObserver
        scu.fallbackCharacterSet = fallbackCharacterSet
        return scu
    }
}
