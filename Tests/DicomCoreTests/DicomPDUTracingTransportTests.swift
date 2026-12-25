//
//  DicomPDUTracingTransportTests.swift
//  DicomCoreTests
//
//  Checks the PDU trace and the errors that name a TLS record met in place of a PDU and the reverse (issue #3381).
//

import XCTest
@testable import DicomCore
import DicomNetwork
import DicomTestSupport
#if canImport(Network)
import Network
#endif

final class DicomPDUTracingTransportTests: XCTestCase {
    func test_noObserver_returnsTheTransportItself() {
        let transport = TraceScriptedTransport(incoming: [])
        XCTAssertTrue(DicomPDUTracingTransport.wrapping(transport, observer: nil) === transport)
    }

    func test_sentAndReceivedPDUs_areReportedWithTypeSizeAndDirection() throws {
        let release = try DicomPDUCodec.encode(.releaseRequest)
        let answer = try DicomPDUCodec.encode(.releaseResponse)
        let records = DicomTestLockedValue<[DicomPDUTraceRecord]>([])
        let before = Date()
        let traced = DicomPDUTracingTransport.wrapping(TraceScriptedTransport(incoming: [answer])) { record in
            records.replace(with: records.value + [record])
        }
        try traced.writePDU(release)
        XCTAssertEqual(try traced.readPDU(), answer)

        XCTAssertEqual(records.value.map(\.direction), [.sent, .received])
        XCTAssertEqual(records.value.map(\.type), [DicomPDUType.releaseRequest, .releaseResponse])
        XCTAssertEqual(records.value.map(\.byteCount), [release.count, answer.count])
        XCTAssertEqual(records.value.map(\.bytes), [release, answer])
        XCTAssertTrue(records.value.allSatisfy { $0.time >= before })
    }

    func test_pData_isReportedWithoutItsContentUnlessAsked() throws {
        let pData = Data([0x04, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x04, 0x01, 0x03, 0x50, 0x41])
        for includesContent in [false, true] {
            let records = DicomTestLockedValue<[DicomPDUTraceRecord]>([])
            let traced = DicomPDUTracingTransport.wrapping(TraceScriptedTransport(incoming: [pData]),
                                                           includesPDataContent: includesContent) { record in
                records.replace(with: records.value + [record])
            }
            try traced.writePDU(pData)
            _ = try traced.readPDU()
            XCTAssertEqual(records.value.map(\.typeByte), [0x04, 0x04])
            XCTAssertEqual(records.value.map(\.byteCount), [pData.count, pData.count])
            let expected: [Data?] = includesContent ? [pData, pData] : [nil, nil]
            XCTAssertEqual(records.value.map(\.bytes), expected)
        }
    }

    func test_tlsAlertInPlaceOfAPDU_isNamed() {
        // A TLS 1.2 fatal alert, what a TLS listener answers to an A-ASSOCIATE-RQ sent in the clear.
        let alert = Data([0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x46])
        XCTAssertThrowsError(try DicomPDUCodec.decode(alert)) { error in
            XCTAssertEqual(error as? DicomNetworkError, .tlsRecordInPlaceOfPDU)
        }
        let unknownType = Data([0x09, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00])
        XCTAssertThrowsError(try DicomPDUCodec.decode(unknownType)) { error in
            XCTAssertEqual(error as? DicomNetworkError, .invalidPDUType(0x09))
        }
    }

    #if canImport(Network)
    func test_tlsRecordHeaderOnTheWire_isNamedBeforeItsLengthIsJudged() {
        XCTAssertThrowsError(try DicomTCPAssociationTransport.validatedPDUBodyLength(
            from: Data([0x15, 0x03, 0x03, 0x00, 0x02, 0x02]), maximumIncomingPDUSize: 16_384)) { error in
            XCTAssertEqual(error as? DicomNetworkError, .tlsRecordInPlaceOfPDU)
        }
        XCTAssertEqual(try DicomTCPAssociationTransport.validatedPDUBodyLength(
            from: Data([0x05, 0x00, 0x00, 0x00, 0x00, 0x04]), maximumIncomingPDUSize: 16_384), 4)
    }

    func test_tlsHandshakeAnsweredWithAPlainAbort_isNamed() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                // A-ABORT, unrecognized PDU: what a listener without TLS answers to a ClientHello.
                connection.send(content: Data([0x07, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x02, 0x01]),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)

        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 5,
                                                     tls: DicomTLSConfiguration(mode: .enabled))
        XCTAssertThrowsError(try transport.open()) { error in
            XCTAssertEqual(error as? DicomNetworkError, .tlsHandshakeAnsweredInClear("127.0.0.1"))
        }
    }
    #endif
}

private final class TraceScriptedTransport: DicomAssociationTransport {
    private var incoming: [Data]

    init(incoming: [Data]) {
        self.incoming = incoming
    }

    func writePDU(_ data: Data) throws {}

    func readPDU() throws -> Data {
        incoming.removeFirst()
    }
}
