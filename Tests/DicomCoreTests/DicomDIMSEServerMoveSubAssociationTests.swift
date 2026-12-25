//
//  DicomDIMSEServerMoveSubAssociationTests.swift
//  DicomCoreTests
//
//  Issue #2817: a C-MOVE serves all its objects over one sub-association to the destination, each
//  C-STORE-RQ carries Move Originator (0000,1030/1031), and the retrieve limit is its own, apart
//  from C-STORE admission.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

/// Issue #2817: a C-MOVE serves all its objects over one sub-association to the destination, each C-STORE-RQ carries
/// Move Originator (0000,1030/1031), and the retrieve limit is its own, apart from C-STORE admission.
final class DicomDIMSEServerMoveSubAssociationTests: XCTestCase {
    func test_move_sendsEveryObjectOnOneAssociationWithMoveOriginator() async throws {
        #if canImport(Network)
        let recorder = MoveDestinationRecorder()
        let destination = try DicomStorageSCPServer(service: DicomStorageSCPService(
            configuration: DicomStorageSCPConfiguration(aeTitle: "DEST", port: 0), storage: recorder))
        try destination.start { event in
            if case .associationAccepted = event { recorder.countAssociation() }
        }
        let destinationPort = try XCTUnwrap(destination.listeningPort)
        let resolver = A2DestinationResolver()
        await resolver.set("DEST", port: destinationPort)

        // An admission limit far below the retrieve: C-STORE admission no longer caps C-MOVE.
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.storage.maximumObjectsPerAssociation = 3
        let server = DicomDIMSEServer(configuration: configuration, retrieve: A2RetrieveProvider(count: 12),
                                      moveDestinations: resolver)
        try server.start()
        let serverPort = try XCTUnwrap(server.listeningPort)

        let scu = DicomDIMSEServiceSCU(configuration: DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: serverPort, calledAETitle: "ISIS", callingAETitle: "VIEWER", timeout: 10))
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.2817")])
        let pending = MovePendingCounter()
        let result = try await Task.detached {
            try scu.move(identifier: identifier, moveDestinationAETitle: "DEST") { event in
                if case .pending = event { pending.increment() }
            }
        }.value
        await server.stop()
        await destination.stop()

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.completedSuboperations, 12)
        XCTAssertEqual(pending.value, 12)
        XCTAssertEqual(recorder.associations, 1, "one sub-association for the whole C-MOVE")
        XCTAssertEqual(recorder.received.count, 12)
        XCTAssertTrue(recorder.received.allSatisfy { $0.aeTitle == "VIEWER" && $0.messageID == 1 },
                      "every C-STORE-RQ names the C-MOVE it serves")
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// Issue #3386: an association holds 128 presentation contexts; a move whose classes and syntaxes need more
    /// goes on over a second association instead of failing.
    func test_moveNeedingMoreThan128Contexts_sendsEveryObjectOverMoreThanOneAssociation() async throws {
        #if canImport(Network)
        let recorder = MoveDestinationRecorder()
        let destination = try DicomStorageSCPServer(service: DicomStorageSCPService(
            configuration: DicomStorageSCPConfiguration(aeTitle: "DEST", port: 0, acceptsAnyStorageSOPClass: true),
            storage: recorder))
        try destination.start { event in
            if case .associationAccepted = event { recorder.countAssociation() }
        }
        let resolver = A2DestinationResolver()
        await resolver.set("DEST", port: try XCTUnwrap(destination.listeningPort))
        // 70 classes in two syntaxes each: 140 class and syntax pairs.
        let server = DicomDIMSEServer(configuration: DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0),
                                      retrieve: ManyClassesRetrieveProvider(classCount: 70), moveDestinations: resolver)
        try server.start()
        let scu = DicomDIMSEServiceSCU(configuration: DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), calledAETitle: "ISIS",
            callingAETitle: "VIEWER", timeout: 10))
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.3386")])

        let result = try await Task.detached { try scu.move(identifier: identifier, moveDestinationAETitle: "DEST") }.value
        await server.stop()
        await destination.stop()

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.completedSuboperations, 70)
        XCTAssertEqual(result.failedSuboperations, 0)
        XCTAssertEqual(recorder.received.count, 70)
        XCTAssertEqual(recorder.associations, 2, "64 classes fill the first association, 6 go on the second")
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    /// Issue #4229: an instance that cannot be read, alone in its SOP class, fails by itself.
    func test_moveWithAnUnreadableInstance_sendsTheOthersAndListsTheFailure() async throws {
        #if canImport(Network)
        let recorder = MoveDestinationRecorder()
        let destination = try DicomStorageSCPServer(service: DicomStorageSCPService(
            configuration: DicomStorageSCPConfiguration(aeTitle: "DEST", port: 0), storage: recorder))
        try destination.start()
        let resolver = A2DestinationResolver()
        await resolver.set("DEST", port: try XCTUnwrap(destination.listeningPort))
        let server = DicomDIMSEServer(configuration: DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0),
                                      retrieve: UnreadableInstanceProvider(), moveDestinations: resolver)
        try server.start()
        let scu = DicomDIMSEServiceSCU(configuration: DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), calledAETitle: "ISIS",
            callingAETitle: "VIEWER", timeout: 10))
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.4229")])

        let result = try await Task.detached { try scu.move(identifier: identifier, moveDestinationAETitle: "DEST") }.value
        await server.stop()
        await destination.stop()

        XCTAssertEqual(result.status, 0xB000)
        XCTAssertEqual(result.completedSuboperations, 2)
        XCTAssertEqual(result.failedSuboperations, 1)
        XCTAssertEqual(result.failedSOPInstanceUIDs, ["2.25.42290"])
        XCTAssertEqual(recorder.received.count, 2)
        #else
        throw XCTSkip("Network framework is unavailable on this platform.")
        #endif
    }

    func test_subOperationBatches_keepClassesInOrderAndWithinTheContextLimit() {
        let two: [DicomTransferSyntax] = [.explicitVRLittleEndian, .implicitVRLittleEndian]
        let proposals = (1...5).map { (sopClassUID: "1.2.840.10008.5.1.4.1.1.999.\($0)", transferSyntaxes: two) }

        let batches = DicomDIMSEServer.subOperationBatches(proposals, maximumContexts: 4)

        XCTAssertEqual(batches.map { $0.map(\.sopClassUID) }, [
            ["1.2.840.10008.5.1.4.1.1.999.1", "1.2.840.10008.5.1.4.1.1.999.2"],
            ["1.2.840.10008.5.1.4.1.1.999.3", "1.2.840.10008.5.1.4.1.1.999.4"],
            ["1.2.840.10008.5.1.4.1.1.999.5"]
        ])
        XCTAssertEqual(DicomDIMSEServer.subOperationBatches(proposals).count, 1)
        XCTAssertEqual(DicomDIMSEServer.subOperationBatches([]).count, 0)
    }

    func test_moveOriginator_roundTripsThroughTheCommandSet() throws {
        var command = DicomDIMSECommandSet(affectedSOPClassUID: "1.2.840.10008.5.1.4.1.1.7",
            commandField: DicomDIMSECommandField.cStoreRQ, messageID: 7,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, priority: 0,
            affectedSOPInstanceUID: "2.25.1")
        command.moveOriginatorAETitle = "VIEWER"
        command.moveOriginatorMessageID = 42
        let decoded = try DicomDIMSECommandSet.decode(try command.encoded())
        XCTAssertEqual(decoded.moveOriginatorAETitle, "VIEWER")
        XCTAssertEqual(decoded.moveOriginatorMessageID, 42)
    }
}

/// Records the Move Originator of every object a destination receives, and its associations.
private struct ManyClassesRetrieveProvider: DicomRetrieveProviding {
    var classCount: Int

    func instances(for request: DicomRetrieveRequest) -> AsyncThrowingStream<DicomRetrievableInstance, Error> {
        AsyncThrowingStream { continuation in
            for index in 1...classCount {
                let sopClassUID = "1.2.840.10008.5.1.4.1.1.999.\(index)"
                let uid = "2.25.3386000\(index)"
                continuation.yield(DicomRetrievableInstance(
                    sopClassUID: sopClassUID, sopInstanceUID: uid,
                    transferSyntaxes: [.explicitVRLittleEndian, .implicitVRLittleEndian]) { syntax in
                        try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: [
                            a2String(0x00080016, .UI, sopClassUID), a2String(0x00080018, .UI, uid)
                        ]), transferSyntax: syntax)
                    })
            }
            continuation.finish()
        }
    }
}

/// Two readable instances after one of another class whose file is gone; its class is not even a valid UID.
private struct UnreadableInstanceProvider: DicomRetrieveProviding {
    func instances(for request: DicomRetrieveRequest) -> AsyncThrowingStream<DicomRetrievableInstance, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(DicomRetrievableInstance(sopClassUID: "", sopInstanceUID: "2.25.42290",
                    transferSyntaxes: []) { _ in throw DicomDIMSEProviderError(status: 0xA702) })
                do {
                    for try await instance in A2RetrieveProvider(count: 2).instances(for: request) {
                        continuation.yield(instance)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private final class MoveDestinationRecorder: DicomStorageInstanceStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [(aeTitle: String?, messageID: UInt16?)] = []
    private var associationCount = 0

    var received: [(aeTitle: String?, messageID: UInt16?)] { lock.withLock { records } }
    var associations: Int { lock.withLock { associationCount } }

    func countAssociation() { lock.withLock { associationCount += 1 } }

    func store(_ instance: DicomStorageReceivedInstance) throws -> DicomStoredInstance {
        lock.withLock { records.append((instance.moveOriginatorAETitle, instance.moveOriginatorMessageID)) }
        return DicomStoredInstance(sopClassUID: instance.sopClassUID, sopInstanceUID: instance.sopInstanceUID,
                                   transferSyntax: instance.transferSyntax,
                                   fileURL: URL(fileURLWithPath: "/dev/null"))
    }
}

// All counter access is protected by the lock, including the detached callback.
private final class MovePendingCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
