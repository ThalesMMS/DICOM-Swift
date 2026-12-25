//
//  DicomDIMSEServerIdleTimeoutTests.swift
//  DicomCoreTests
//
//  Checks, on loopback, that the listener's idle timeout leaves out the time a peer waits for the answer to its own
//  request (issue #4249): a C-MOVE or C-FIND longer than the timeout ends normally, and every other silence still
//  ends the association.
//
//  Thales Matheus Mendonça Santos — December 2026
//

#if canImport(Network)
import DicomTestSupport
import XCTest
@testable import DicomCore

final class DicomDIMSEServerIdleTimeoutTests: XCTestCase {
    func test_moveLongerThanTheTimeout_sendsEveryObjectAndTheFinalResponse() async throws {
        let received = DicomTestLockedValue(0)
        let destination = try DicomStorageSCPServer(service: DicomStorageSCPService(
            configuration: DicomStorageSCPConfiguration(aeTitle: "DEST", port: 0),
            storage: SlowDestination(delay: 0.3, received: received)))
        try destination.start()
        let resolver = A2DestinationResolver()
        await resolver.set("DEST", port: try XCTUnwrap(destination.listeningPort))
        let server = makeServer(timeout: 1, retrieve: A2RetrieveProvider(count: 8), moveDestinations: resolver)
        try server.start()
        let scu = DicomDIMSEServiceSCU(configuration: DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), calledAETitle: "ISIS",
            callingAETitle: "VIEWER", timeout: 10))
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.4249")])

        let result = try await Task.detached { try scu.move(identifier: identifier, moveDestinationAETitle: "DEST") }.value
        await server.stop()
        await destination.stop()

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.completedSuboperations, 8)
        XCTAssertEqual(received.value, 8)
    }

    func test_findSlowerThanTheTimeout_deliversEveryMatchAndTheFinalResponse() throws {
        let peer = try connect(to: makeServer(timeout: 0.3, query: A2QueryProvider(count: 2, delay: 900_000_000)),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveFind)
        try peer.sendFind()
        XCTAssertEqual(try peer.readStatus(), 0xFF00)
        XCTAssertEqual(try peer.readStatus(), 0xFF00)
        XCTAssertEqual(try peer.readStatus(), 0)
    }

    func test_cancelSentPastTheTimeout_endsTheOperation() throws {
        let peer = try connect(to: makeServer(timeout: 0.3, query: A2QueryProvider(count: 1, delay: 60_000_000_000)),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveFind)
        try peer.sendFind()
        Thread.sleep(forTimeInterval: 1)
        try peer.send(DicomDIMSECommandSet(commandField: DicomDIMSECommandField.cCancelRQ, messageIDBeingRespondedTo: 1))
        XCTAssertEqual(try peer.readStatus(), 0xFE00)
    }

    func test_peerClosingPastTheTimeout_cancelsTheOperation() throws {
        let cancelled = expectation(description: "the query ends with the association")
        let peer = try connect(to: makeServer(timeout: 0.3, query: EndlessQuery(ended: { cancelled.fulfill() })),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveFind)
        try peer.sendFind()
        Thread.sleep(forTimeInterval: 1)
        peer.transport.close()
        wait(for: [cancelled], timeout: 10)
    }

    func test_associationIdleAfterItsLastOperation_isClosedAWholeTimeoutLater() throws {
        let peer = try connect(to: makeServer(timeout: 1, query: A2QueryProvider(count: 1, delay: 1_500_000_000)),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveFind)
        try peer.sendFind()
        XCTAssertEqual(try peer.readStatus(), 0xFF00)
        XCTAssertEqual(try peer.readStatus(), 0)
        let answered = Date()
        XCTAssertThrowsError(try peer.readUntilClosed(), "the listener closes the idle association")
        let idle = Date().timeIntervalSince(answered)
        XCTAssertGreaterThan(idle, 0.7, "the idle time counts from the end of the operation")
        XCTAssertLessThan(idle, 8)
    }

    func test_pduInterruptedDuringAnOperation_keepsItsDeadline() throws {
        let peer = try connect(to: makeServer(timeout: 0.5, query: A2QueryProvider(count: 1, delay: 60_000_000_000)),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveFind)
        try peer.sendFind()
        try peer.transport.writePDU(Data([DicomPDUType.pData.rawValue, 0, 0]))
        let sent = Date()
        XCTAssertThrowsError(try peer.readUntilClosed())
        XCTAssertLessThan(Date().timeIntervalSince(sent), 8)
    }

    func test_getWhosePeerNeverAnswersAStore_endsAfterOneTimeout() throws {
        let storage = DicomStorageSOPClassUIDs.secondaryCaptureImageStorage
        let peer = try connect(to: makeServer(timeout: 1, retrieve: A2RetrieveProvider(count: 30)),
                               sopClass: DicomNetworkUID.studyRootQueryRetrieveGet, returnedStorage: storage)
        try peer.send(DicomDIMSECommandSet(affectedSOPClassUID: DicomNetworkUID.studyRootQueryRetrieveGet,
            commandField: DicomDIMSECommandField.cGetRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet), identifier: DicomDataSet(elements: [
                a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.4249")]))
        let sent = Date()
        XCTAssertThrowsError(try peer.readUntilClosed())
        XCTAssertLessThan(Date().timeIntervalSince(sent), 8, "not one timeout per object")
    }

    /// Issue #4166: the peer ends the association that the client's pool keeps idle.
    func test_operationAfterTheListenerEndedAnIdleAssociation_runsOnANewOne() throws {
        let received = DicomTestLockedValue(0)
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        configuration.storage.timeout = 0.3
        let server = DicomDIMSEServer(configuration: configuration, storage: DicomStorageSCPService(
            configuration: configuration.storage, storage: SlowDestination(delay: 0, received: received)),
            query: A2QueryProvider(count: 1))
        try server.start()
        addTeardownBlock { await server.stop() }
        let scuConfiguration = DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), calledAETitle: "ISIS",
            callingAETitle: "VIEWER", timeout: 10)
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")])
        let object = DicomDataSet(elements: [
            a2String(0x00080016, .UI, DicomStorageSOPClassUIDs.secondaryCaptureImageStorage),
            a2String(0x00080018, .UI, "2.25.4166")])
        let operations: [(DicomDIMSEServiceSCU) throws -> UInt16] = [
            { try $0.find(identifier: identifier).operation.status },
            { try $0.store(dataSet: object).status }
        ]
        for operation in operations {
            let log = DicomInMemoryAssociationPoolLog()
            let pool = DicomDIMSEAssociationPool(logger: log)
            let scu = pool.service(for: scuConfiguration)

            let first = try operation(scu)
            Thread.sleep(forTimeInterval: 1)
            let second = try operation(scu)
            pool.closeAll()

            XCTAssertEqual([first, second], [0, 0])
            XCTAssertEqual(log.events.filter { $0.kind == .reused }.count, 1)
            XCTAssertEqual(log.events.filter { $0.kind == .created }.count, 2)
        }
        XCTAssertEqual(received.value, 2)
    }

    // MARK: Helpers

    private func makeServer(timeout: TimeInterval, query: (any DicomQueryProviding)? = nil,
                            retrieve: (any DicomRetrieveProviding)? = nil,
                            moveDestinations: (any DicomMoveDestinationResolving)? = nil) -> DicomDIMSEServer {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        configuration.storage.timeout = timeout
        return DicomDIMSEServer(configuration: configuration, query: query, retrieve: retrieve,
                                moveDestinations: moveDestinations)
    }

    private func connect(to server: DicomDIMSEServer, sopClass: String,
                         returnedStorage: String? = nil) throws -> RawPeer {
        try server.start()
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), timeout: 20)
        addTeardownBlock {
            transport.close()
            await server.stop()
        }
        try transport.open()
        var contexts = [DicomPresentationContextRequest(id: 1, abstractSyntaxUID: sopClass,
                                                        transferSyntaxes: [.explicitVRLittleEndian])]
        if let returnedStorage {
            contexts.append(.init(id: 3, abstractSyntaxUID: returnedStorage, transferSyntaxes: [.explicitVRLittleEndian]))
        }
        try transport.writePDU(DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: contexts,
            roleSelections: returnedStorage.map { [.returnedStorage(sopClassUID: $0)] } ?? []))))
        guard case .associationAccept = try DicomPDUCodec.decode(transport.readPDU()) else {
            throw DicomStorageSCPError.associationRequestExpected
        }
        return RawPeer(transport: transport)
    }
}

/// Writes requests as they are and reads the statuses of their responses, with no timers of its own but the transport's.
private struct RawPeer {
    let transport: DicomTCPAssociationTransport

    func send(_ command: DicomDIMSECommandSet, identifier: DicomDataSet? = nil) throws {
        try transport.writePDU(DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: 1, isCommand: true,
            isLastFragment: true, data: command.encoded())])))
        guard let identifier else { return }
        try transport.writePDU(DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: 1, isCommand: false,
            isLastFragment: true, data: DicomDataSetWriter.dataSetData(from: identifier))])))
    }

    func sendFind() throws {
        try send(DicomDIMSECommandSet(affectedSOPClassUID: DicomNetworkUID.studyRootQueryRetrieveFind,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            identifier: DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))
    }

    func readUntilClosed() throws {
        while true { _ = try transport.readPDU() }
    }

    /// The status of the next response; the identifiers in between are skipped.
    func readStatus() throws -> UInt16? {
        while true {
            guard case .pData(let pdvs) = try DicomPDUCodec.decode(transport.readPDU()) else {
                throw DicomStorageSCPError.associationRequestExpected
            }
            if let command = pdvs.first(where: \.isCommand) { return try DicomDIMSECommandSet.decode(command.data).status }
        }
    }
}

private final class SlowDestination: DicomStorageInstanceStoring {
    private let delay: TimeInterval
    private let received: DicomTestLockedValue<Int>

    init(delay: TimeInterval, received: DicomTestLockedValue<Int>) {
        self.delay = delay
        self.received = received
    }

    func store(_ instance: DicomStorageReceivedInstance) throws -> DicomStoredInstance {
        Thread.sleep(forTimeInterval: delay)
        received.withValue { $0 += 1 }
        return DicomStoredInstance(sopClassUID: instance.sopClassUID, sopInstanceUID: instance.sopInstanceUID,
                                   transferSyntax: instance.transferSyntax, fileURL: URL(fileURLWithPath: "/dev/null"))
    }
}

/// A query with no match that goes on until its consumer leaves.
private struct EndlessQuery: DicomQueryProviding {
    let ended: @Sendable () -> Void

    func matches(for request: DicomQueryRequest) -> AsyncThrowingStream<DicomDataSet, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in ended() }
        }
    }
}
#endif
