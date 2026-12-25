//
//  DicomSCPARTIMTimerTests.swift
//  DicomCoreTests
//
//  Checks, on loopback, that the listener's ARTIM timer bounds the wait for the A-ASSOCIATE-RQ apart from
//  the idle timeout of an established association.
//
//  Thales Matheus Mendonça Santos — December 2026
//

#if canImport(Network)
import XCTest
@testable import DicomCore

/// Issue #3414.
final class DicomSCPARTIMTimerTests: XCTestCase {
    private func startServer(timeout: TimeInterval, artimTimeout: TimeInterval?) throws -> UInt16 {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        configuration.storage.timeout = timeout
        configuration.storage.artimTimeout = artimTimeout
        let server = DicomDIMSEServer(configuration: configuration, exposure: .defaults(for: .localOnly))
        addTeardownBlock { await server.stop() }
        try server.start()
        return try XCTUnwrap(server.listeningPort)
    }

    private func associationRequest() throws -> Data {
        try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PEER",
            presentationContexts: [.init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass,
                                         transferSyntaxes: [.implicitVRLittleEndian])])))
    }

    func test_configuration_artimTimeoutDefaultsToTheTimeout() {
        var configuration = DicomStorageSCPConfiguration(aeTitle: "ISIS", timeout: 7)
        XCTAssertNil(configuration.artimTimeout)
        XCTAssertEqual(configuration.effectiveARTIMTimeout, 7)
        configuration.artimTimeout = 2
        XCTAssertEqual(configuration.effectiveARTIMTimeout, 2)
    }

    func test_connectionWithoutAnAssociationRequest_isClosedWhenTheARTIMTimerExpires() throws {
        let port = try startServer(timeout: 20, artimTimeout: 0.3)
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 10)
        try transport.open()
        defer { transport.close() }
        let opened = Date()

        XCTAssertThrowsError(try transport.readPDU(), "The listener closes the connection and sends nothing")

        XCTAssertLessThan(Date().timeIntervalSince(opened), 5, "Closed by the ARTIM timer, not by the idle timeout")
    }

    func test_establishedAssociation_idleBeyondTheARTIMTimer_staysOpen() throws {
        let port = try startServer(timeout: 20, artimTimeout: 0.3)
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 10)
        try transport.open()
        defer { transport.close() }
        try transport.writePDU(try associationRequest())
        guard case .associationAccept = try DicomPDUCodec.decode(transport.readPDU()) else {
            return XCTFail("Expected A-ASSOCIATE-AC")
        }

        Thread.sleep(forTimeInterval: 1.2)
        try transport.writePDU(try DicomPDUCodec.encode(.releaseRequest))

        guard case .releaseResponse = try DicomPDUCodec.decode(transport.readPDU()) else {
            return XCTFail("Expected A-RELEASE-RP")
        }
    }

    func test_associationRequestWithinTheARTIMTimer_isAccepted() throws {
        let port = try startServer(timeout: 1, artimTimeout: 20)
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 10)
        try transport.open()
        defer { transport.close() }

        Thread.sleep(forTimeInterval: 2.5)
        try transport.writePDU(try associationRequest())

        guard case .associationAccept = try DicomPDUCodec.decode(transport.readPDU()) else {
            return XCTFail("Expected A-ASSOCIATE-AC")
        }
    }
}
#endif
