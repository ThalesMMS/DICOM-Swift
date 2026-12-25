//
//  DicomPDUTracingTransport.swift
//  DicomCore
//
//  Hands every PDU an association sends and receives to an observer (issue #3381). The idea of a PDU trace
//  comes from DcmSwift 2.x (OPALE-dev/DcmSwift, MIT); the code is written for `DicomAssociationTransport`.
//

import Foundation
import DicomNetwork

/// One PDU as it crossed the connection.
public struct DicomPDUTraceRecord: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        case sent, received
    }

    public let direction: Direction
    public let time: Date
    /// The first byte of the PDU; `type` is nil when it names no PDU.
    public let typeByte: UInt8
    /// The whole PDU, six-byte header included.
    public let byteCount: Int
    /// The bytes of the PDU. Nil for a P-DATA-TF unless the trace was asked for its content, because P-DATA
    /// carries the patient's data.
    public let bytes: Data?

    public var type: DicomPDUType? { DicomPDUType(rawValue: typeByte) }

    public init(direction: Direction, time: Date = Date(), typeByte: UInt8, byteCount: Int, bytes: Data?) {
        self.direction = direction
        self.time = time
        self.typeByte = typeByte
        self.byteCount = byteCount
        self.bytes = bytes
    }
}

public typealias DicomPDUTraceObserver = @Sendable (DicomPDUTraceRecord) -> Void

public final class DicomPDUTracingTransport: DicomCancellableAssociationTransport {
    private let wrapped: DicomAssociationTransport
    private let includesPDataContent: Bool
    private let observer: DicomPDUTraceObserver

    public var isOpen: Bool { wrapped.isOpen }

    public init(wrapping wrapped: DicomAssociationTransport, includesPDataContent: Bool = false,
                observer: @escaping DicomPDUTraceObserver) {
        self.wrapped = wrapped
        self.includesPDataContent = includesPDataContent
        self.observer = observer
    }

    /// The transport itself when there is no observer, so an untraced association pays nothing.
    public static func wrapping(_ transport: DicomAssociationTransport, includesPDataContent: Bool = false,
                                observer: DicomPDUTraceObserver?) -> DicomAssociationTransport {
        guard let observer else { return transport }
        return DicomPDUTracingTransport(wrapping: transport, includesPDataContent: includesPDataContent,
                                        observer: observer)
    }

    public func writePDU(_ data: Data) throws {
        try wrapped.writePDU(data)
        report(data, direction: .sent)
    }

    public func readPDU() throws -> Data {
        let data = try wrapped.readPDU()
        report(data, direction: .received)
        return data
    }

    public func close() {
        (wrapped as? DicomCancellableAssociationTransport)?.close()
    }

    private func report(_ data: Data, direction: DicomPDUTraceRecord.Direction) {
        let typeByte = data.first ?? 0
        let isPData = typeByte == DicomPDUType.pData.rawValue
        observer(DicomPDUTraceRecord(direction: direction, typeByte: typeByte, byteCount: data.count,
                                     bytes: isPData && !includesPDataContent ? nil : data))
    }
}
