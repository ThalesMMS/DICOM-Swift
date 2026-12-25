//
//  DicomDIMSEServerTests.swift
//  DicomCoreTests
//
//  Checks server failure responses for commitment handlers and operation auditing for verification
//  requests.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

func a2String(_ tag: Int, _ vr: DicomVR, _ value: String) -> DicomDataElement {
    DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
}

struct A2QueryProvider: DicomQueryProviding {
    var count = 3
    var delay: UInt64 = 0
    var failure: UInt16?
    var paddingLength = 0
    var unsupportedOptionalKeys: Set<Int> = []
    func matches(for request: DicomQueryRequest) -> AsyncThrowingStream<DicomDataSet, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let failure { throw DicomDIMSEProviderError(status: failure) }
                    for index in 0..<count {
                        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                        try Task.checkCancellation()
                        var row = DicomDataSet(elements: [
                            a2String(0x00080052, .CS, request.level?.rawValue ?? "STUDY"),
                            a2String(0x00100010, .PN, "SYNTHETIC^A2"),
                            a2String(0x00100020, .LO, "A2"),
                            a2String(0x0020000D, .UI, "2.25.2350\(index)"),
                            a2String(0x00080020, .DA, "20260911"),
                            a2String(0x00400001, .AE, "ISIS")
                        ])
                        row.set(DicomDataElement(tag: 0x00400100, vr: .SQ, value: .sequence([
                            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                                a2String(0x00400001, .AE, "ISIS"), a2String(0x00400002, .DA, "20260911")
                            ]))
                        ])))
                        if request.model == .modalityWorklist { row.remove(0x00080052) }
                        if paddingLength > 0 {
                            row.set(a2String(0x00104000, .LT, String(repeating: "A", count: paddingLength)))
                        }
                        if try DicomQueryMatcher(dateTimeMatching: request.dateTimeMatching)
                            .matches(row, identifier: request.identifier) { continuation.yield(row) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct A2RetrieveProvider: DicomRetrieveProviding {
    var count = 2
    func instances(for request: DicomRetrieveRequest) -> AsyncThrowingStream<DicomRetrievableInstance, Error> {
        AsyncThrowingStream { continuation in
            for index in 0..<count {
                let uid = "2.25.235000\(index + 1)"
                continuation.yield(DicomRetrievableInstance(
                    sopClassUID: DicomStorageSOPClassUIDs.secondaryCaptureImageStorage,
                    sopInstanceUID: uid, transferSyntaxes: [.explicitVRLittleEndian, .implicitVRLittleEndian]) { syntax in
                        try Task.checkCancellation()
                        return try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: [
                            a2String(0x00080016, .UI, DicomStorageSOPClassUIDs.secondaryCaptureImageStorage),
                            a2String(0x00080018, .UI, uid), a2String(0x00100010, .PN, "SYNTHETIC^A2")
                        ]), transferSyntax: syntax)
                    })
            }
            continuation.finish()
        }
    }
}

actor A2MPPSProvider: DicomModalityPerformedProcedureStepProviding {
    var objects: [String: DicomDataSet] = [:]
    private func update(_ uid: String, mutation: DicomModalityPerformedProcedureStepProvider.Mutation) throws -> DicomDataSet {
        let result = try mutation(objects[uid])
        objects[uid] = result
        return result
    }
    private var provider: DicomModalityPerformedProcedureStepProvider {
        DicomModalityPerformedProcedureStepProvider { [self] uid, mutation in
            try await update(uid, mutation: mutation)
        }
    }
    func create(sopInstanceUID: String, attributes: DicomDataSet) async throws -> DicomPerformedProcedureStepState {
        try await provider.create(sopInstanceUID: sopInstanceUID, attributes: attributes)
    }
    func set(sopInstanceUID: String, attributes: DicomDataSet) async throws -> DicomPerformedProcedureStepState {
        try await provider.set(sopInstanceUID: sopInstanceUID, attributes: attributes)
    }
}

/// A host whose storage cannot be reached.
private struct A2UnavailableMPPSProvider: DicomModalityPerformedProcedureStepProviding {
    func create(sopInstanceUID: String, attributes: DicomDataSet) async throws -> DicomPerformedProcedureStepState {
        throw URLError(.cannotOpenFile)
    }
    func set(sopInstanceUID: String, attributes: DicomDataSet) async throws -> DicomPerformedProcedureStepState {
        throw URLError(.cannotOpenFile)
    }
}

private struct A2UnavailableQueryProvider: DicomQueryProviding {
    func matches(for request: DicomQueryRequest) -> AsyncThrowingStream<DicomDataSet, Error> {
        AsyncThrowingStream { $0.finish(throwing: URLError(.cannotOpenFile)) }
    }
}

actor A2DestinationResolver: DicomMoveDestinationResolving {
    var destinations: [String: DicomMoveDestination] = [:]
    func set(_ ae: String, port: UInt16) { destinations[ae] = DicomMoveDestination(host: "127.0.0.1", port: port) }
    func resolve(aeTitle: String) -> DicomMoveDestination? { destinations[aeTitle] }
}

struct A2CommitmentProvider: DicomStorageCommitmentProviding {
    var failAll = false
    var delay: UInt64 = 0
    func verify(transactionUID: String, references: [DicomStorageCommitmentReference]) async -> DicomStorageCommitmentResult {
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return DicomStorageCommitmentReport(transactionUID: transactionUID, status: failAll ? .failed : .committed,
            references: references.map { reference in
                var reference = reference
                if failAll { reference.status = .failed; reference.failureReasonCode = 0x0112 }
                return reference
            })
    }
}

final class DicomDIMSEServerTests: XCTestCase {
    func test_receivedCommitmentReport_handlerFailureReturnsFailure() throws {
        let uid = DicomNetworkUID.storageCommitmentPushModelSOPClass
        let report = DicomStorageCommitmentReport(transactionUID: "2.25.235090", status: .committed,
            references: [.init(sopClassUID: DicomStorageSOPClassUIDs.secondaryCaptureImageStorage, sopInstanceUID: "2.25.1")])
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.nEventReportRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
            affectedSOPInstanceUID: DicomNetworkUID.storageCommitmentPushModelSOPInstance, eventTypeID: 1),
            DicomStorageCommitmentTracker.eventReportDataSet(for: report))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitmentResultHandler: { _ in
            throw DicomDIMSEProviderError(status: 0x0110)
        }).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0x0110)
    }

    func test_echo_recordsOperationAudit() throws {
        let uid = DicomNetworkUID.verificationSOPClass
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cEchoRQ, messageID: 1), nil)])
        let audit = DicomInMemoryNetworkAuditLog()
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), auditLogger: audit).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0)
        XCTAssertEqual(audit.events.map(\.outcome), [.started, .succeeded])
    }

    func test_echo_auditOutcome_carriesTheDurationSinceTheRequestStarted() throws {
        let uid = DicomNetworkUID.verificationSOPClass
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cEchoRQ, messageID: 7), nil)])
        let audit = DicomInMemoryNetworkAuditLog()
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), auditLogger: audit).handleAssociation(using: transport)
        XCTAssertEqual(audit.events.map(\.outcome), [.started, .succeeded])
        XCTAssertNil(audit.events.first?.duration)
        let duration = try XCTUnwrap(audit.events.last?.duration)
        XCTAssertTrue(duration >= 0 && duration < 60)
    }

    func test_auditEvent_duration_roundTripsThroughCodable() throws {
        let event = DicomNetworkAuditEvent(operation: .verification, outcome: .succeeded, host: "h", port: 104,
                                           calledAETitle: "SCP", attempt: 1, duration: 0.25)
        XCTAssertEqual(try JSONDecoder().decode(DicomNetworkAuditEvent.self, from: JSONEncoder().encode(event)), event)
    }

    func test_store_delegatesToExistingPersistencePath() throws {
        let uid = DicomStorageSOPClassUIDs.secondaryCaptureImageStorage
        let identifier = DicomDataSet(elements: [a2String(0x00080016, .UI, uid), a2String(0x00080018, .UI, "2.25.1")])
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cStoreRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, affectedSOPInstanceUID: "2.25.1"), identifier)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("a2-store-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = try DicomFileStorageCache(directoryURL: directory)
        let config = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        try DicomDIMSEServer(configuration: config,
            storage: DicomStorageSCPService(configuration: config.storage, storage: storage)).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0)
        let storedFiles = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
        ).filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        XCTAssertEqual(storedFiles.count, 1)
    }

    func test_commitment_invalidActionIsRefused() throws {
        let uid = DicomNetworkUID.storageCommitmentPushModelSOPClass
        let transport = try A2Transport(uid: uid, commands: [(.init(requestedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.nActionRQ, messageID: 1,
            requestedSOPInstanceUID: DicomNetworkUID.storageCommitmentPushModelSOPInstance, actionTypeID: 2), nil)])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: A2CommitmentProvider())
            .handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0x0106)
    }

    func test_mwl_unsupportedOptionalKeyUsesFF01() throws {
        let uid = DicomNetworkUID.modalityWorklistInformationModelFind
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00101000, .LO, "")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"),
            worklist: A2QueryProvider(count: 1, unsupportedOptionalKeys: [0x00101000])).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().compactMap(\.status), [0xFF01, 0])
    }

    func test_find_streamsPendingAndFinalWithFragmentation() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), query: A2QueryProvider(paddingLength: 4096))
            .handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().compactMap(\.status), [0xFF00, 0xFF00, 0xFF00, 0])
    }

    /// Issue #4165: 0 means that the peer sets no limit.
    func test_reply_toAPeerWithoutAUsefulLimit_fragmentsAtTheOwnCeiling() throws {
        let ceiling = 256 * 1_024
        let identifier = DicomDataSet(elements: [a2String(0x0040A160, .UT, String(repeating: "A", count: 2 * ceiling + 1_000))])
        let expected = try DicomDataSetWriter.dataSetData(from: identifier, transferSyntax: .explicitVRLittleEndian)
        for (limit, longest) in [(0, ceiling), (.max, ceiling), (16_384, 16_384)] as [(UInt32, Int)] {
            let uid = DicomNetworkUID.studyRootQueryRetrieveFind
            let request = DicomAssociationRequest(calledAETitle: "ISIS", callingAETitle: "PEER",
                presentationContexts: [.init(id: 1, abstractSyntaxUID: uid, transferSyntaxes: [.explicitVRLittleEndian])],
                maximumPDULength: limit)
            let accept = DicomAssociationAccept(calledAETitle: "ISIS", callingAETitle: "PEER",
                presentationContexts: [.init(id: 1, result: .acceptance, transferSyntax: .explicitVRLittleEndian)])
            let transport = PDVRecordingTransport()
            let session = DicomDIMSEServerSession(transport: transport,
                association: DicomAssociation(request: request, accept: accept), timeout: 1,
                governor: DicomStorageSCPResourceGovernor(configuration: DicomDIMSEServerConfiguration(aeTitle: "ISIS").storage),
                maximumOutstanding: 1, auditLogger: nil)

            try session.reply(.init(affectedSOPClassUID: uid, commandField: DicomDIMSECommandField.cFindRQ, messageID: 1),
                              contextID: 1, status: 0xFF00, identifier: identifier)

            let pdvs = transport.pdvs.filter { !$0.isCommand }
            XCTAssertEqual(pdvs.map { $0.data.count + 6 }.max(), longest, "limit \(limit)")
            XCTAssertEqual(pdvs.reduce(into: Data()) { $0.append($1.data) }, expected)
            XCTAssertEqual(pdvs.filter(\.isLastFragment).count, 1)
            XCTAssertEqual(pdvs.last?.isLastFragment, true)
        }
    }

    func test_store_sharedOperationLimitRepliesAndKeepsAssociationUsable() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        configuration.maximumOutstandingOperations = 1
        let governor = DicomStorageSCPResourceGovernor(configuration: configuration.storage)
        XCTAssertTrue(governor.beginOperation(limit: 1))
        let uid = DicomStorageSOPClassUIDs.secondaryCaptureImageStorage
        let commands: [(DicomDIMSECommandSet, DicomDataSet?)] = [UInt16(1), 2].map { id in
            let instance = "2.25.\(id)"
            return (.init(affectedSOPClassUID: uid, commandField: DicomDIMSECommandField.cStoreRQ,
                          messageID: id, commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
                          affectedSOPInstanceUID: instance),
                    DicomDataSet(elements: [a2String(0x00080016, .UI, uid), a2String(0x00080018, .UI, instance)]))
        }
        let transport = try A2Transport(uid: uid, commands: commands, onWrite: { data in
            guard case .pData(let pdvs) = try? DicomPDUCodec.decode(data),
                  let pdv = pdvs.first, pdv.isCommand,
                  let response = try? DicomDIMSECommandSet.decode(pdv.data),
                  response.status == 0xA700 else { return }
            governor.endOperation()
        })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("a2-admission-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = try DicomFileStorageCache(directoryURL: directory)
        try DicomDIMSEServer(configuration: configuration,
            storage: DicomStorageSCPService(configuration: configuration.storage, storage: storage),
            resourceGovernor: governor).handleAssociation(using: transport)
        let responses = try transport.commands()
        XCTAssertEqual(responses.map(\.commandField), Array(repeating: DicomDIMSECommandField.cStoreRSP, count: 2))
        XCTAssertEqual(responses.compactMap(\.messageIDBeingRespondedTo), [1, 2])
        XCTAssertEqual(responses.compactMap(\.status), [0xA700, 0])
        let storedFiles = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
        ).filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        XCTAssertEqual(storedFiles.count, 1)
        let storedFile = try XCTUnwrap(storedFiles.first)
        XCTAssertEqual(try DicomPart10FileMetaParser.parse(Data(contentsOf: storedFile)).mediaStorageSOPInstanceUID, "2.25.2")
    }

    func test_store_malformedIDsAndNegotiatedWindowRemainProtocolErrors() throws {
        let configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        let request = DicomAssociationRequest(calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: [])
        let accept = DicomAssociationAccept(calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: [])
        let transport = try A2Transport(uid: DicomNetworkUID.verificationSOPClass, commands: [])
        let session = DicomDIMSEServerSession(transport: transport,
            association: DicomAssociation(request: request, accept: accept), timeout: 1,
            governor: DicomStorageSCPResourceGovernor(configuration: configuration.storage),
            maximumOutstanding: 1, auditLogger: nil)
        try session.begin(command: .init(commandField: DicomDIMSECommandField.cFindRQ, messageID: 1), contextID: 1) {
            try? await Task.sleep(for: .seconds(60))
        }
        defer { session.cancelAll(); session.waitForOperations() }
        for id: UInt16? in [nil, 1, 2] {
            XCTAssertThrowsError(try session.performSynchronousOperation(
                .init(commandField: DicomDIMSECommandField.cStoreRQ, messageID: id)
            ) { XCTFail("Malformed requests must not reach storage") }) { error in
                guard case DicomNetworkError.malformedCommandSet = error else {
                    return XCTFail("Expected a protocol error, got \(error)")
                }
            }
        }
    }

    /// Issue #3735: the peer sends its next request as soon as it reads the final response, while the task that wrote
    /// it is still held.
    func test_requestRightAfterTheFinalResponse_isAcceptedWithoutANegotiatedWindow() throws {
        let storageClass = DicomStorageSOPClassUIDs.secondaryCaptureImageStorage
        let findClass = DicomNetworkUID.studyRootQueryRetrieveFind
        let level = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")])
        let echo = PromptPeerTransport.Request(contextID: 1, command: .init(
            affectedSOPClassUID: DicomNetworkUID.verificationSOPClass,
            commandField: DicomDIMSECommandField.cEchoRQ, messageID: 1))
        let store = PromptPeerTransport.Request(contextID: 3, command: .init(
            affectedSOPClassUID: storageClass, commandField: DicomDIMSECommandField.cStoreRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, affectedSOPInstanceUID: "2.25.3735"),
            dataSet: DicomDataSet(elements: [a2String(0x00080016, .UI, storageClass),
                                             a2String(0x00080018, .UI, "2.25.3735")]))
        let finds = [UInt16(1), 2, 2].map { id in
            PromptPeerTransport.Request(contextID: 5, command: .init(
                affectedSOPClassUID: findClass, commandField: DicomDIMSECommandField.cFindRQ, messageID: id,
                commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet), dataSet: level)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prompt-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        let storage = DicomStorageSCPService(configuration: configuration.storage,
                                             storage: try DicomFileStorageCache(directoryURL: directory))
        for requests in [[echo, store], finds] {
            let audit = DicomInMemoryNetworkAuditLog()
            let transport = try PromptPeerTransport(sopClasses: [DicomNetworkUID.verificationSOPClass, storageClass, findClass],
                                                    requests: requests)

            try DicomDIMSEServer(configuration: configuration, storage: storage, query: A2QueryProvider(count: 0),
                                 auditLogger: audit).handleAssociation(using: transport)

            XCTAssertEqual(transport.finalStatuses, Array(repeating: 0, count: requests.count))
            let ended = audit.events.filter { $0.outcome == .succeeded }
            XCTAssertEqual(ended.count, requests.count)
            XCTAssertTrue(ended.allSatisfy { $0.duration != nil })
        }
    }

    func test_operationEndingAfterItsFinalResponse_leavesTheNewerOneOfItsMessageIDAndDelaysTheRelease() async throws {
        let request = DicomAssociationRequest(calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: [
            .init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass, transferSyntaxes: [.explicitVRLittleEndian])])
        let accept = DicomAssociationAccept(calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: [
            .init(id: 1, result: .acceptance, transferSyntax: .explicitVRLittleEndian)])
        let session = DicomDIMSEServerSession(
            transport: try A2Transport(uid: DicomNetworkUID.verificationSOPClass, commands: []),
            association: DicomAssociation(request: request, accept: accept), timeout: 1,
            governor: DicomStorageSCPResourceGovernor(configuration: DicomDIMSEServerConfiguration(aeTitle: "ISIS").storage),
            maximumOutstanding: 4, auditLogger: nil)
        let echo = DicomDIMSECommandSet(affectedSOPClassUID: DicomNetworkUID.verificationSOPClass,
                                        commandField: DicomDIMSECommandField.cEchoRQ, messageID: 1)
        let (oldMayAnswer, answerOld) = AsyncStream<Void>.makeStream()
        let (oldAnswered, didAnswerOld) = AsyncStream<Void>.makeStream()
        let (oldMayEnd, endOld) = AsyncStream<Void>.makeStream()
        let (oldEnded, didEndOld) = AsyncStream<Void>.makeStream()
        let newerCancelled = expectation(description: "the newer operation is still known by its Message ID")
        func refusesAnother(_ line: UInt = #line) {
            XCTAssertThrowsError(try session.begin(command: echo, contextID: 1) {}, line: line)
        }

        try session.begin(command: echo, contextID: 1) {
            for await _ in oldMayAnswer { break }
            try? session.reply(echo, contextID: 1, status: 0)
            didAnswerOld.yield()
            for await _ in oldMayEnd { break }
            didEndOld.finish()
        }
        refusesAnother()
        answerOld.yield()
        for await _ in oldAnswered { break }
        try session.begin(command: echo, contextID: 1) {
            await withTaskCancellationHandler {
                _ = try? await Task.sleep(for: .seconds(60))
            } onCancel: {
                newerCancelled.fulfill()
            }
        }
        refusesAnother()
        let released = Task.detached { session.waitForOperations() }
        endOld.yield()
        for await _ in oldEnded {}
        try await Task.sleep(for: .milliseconds(100))
        refusesAnother()

        session.cancel(1, contextID: 1)
        await fulfillment(of: [newerCancelled], timeout: 10)
        await released.value
    }

    func test_find_providerFailureRetainsStatusClass() throws {
        for status: UInt16 in [0xA700, 0xA900, 0xC001] {
            let uid = DicomNetworkUID.patientRootQueryRetrieveFind
            let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
                commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
                commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
                DicomDataSet(elements: [a2String(0x00080052, .CS, "PATIENT")]))])
            try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), query: A2QueryProvider(failure: status))
                .handleAssociation(using: transport)
            XCTAssertEqual(try transport.commands().compactMap(\.status), [status])
        }
    }

    func test_find_sharedOperationLimitRepliesAndKeepsAssociationUsable() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        configuration.maximumOutstandingOperations = 1
        let governor = DicomStorageSCPResourceGovernor(configuration: configuration.storage)
        XCTAssertTrue(governor.beginOperation(limit: 1))
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let commands: [(DicomDIMSECommandSet, DicomDataSet?)] = [UInt16(1), 2].map { id in
            (.init(affectedSOPClassUID: uid, commandField: DicomDIMSECommandField.cFindRQ,
                   messageID: id, commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
             DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))
        }
        let transport = try A2Transport(uid: uid, commands: commands, onWrite: { data in
            guard case .pData(let pdvs) = try? DicomPDUCodec.decode(data),
                  let pdv = pdvs.first, pdv.isCommand,
                  let response = try? DicomDIMSECommandSet.decode(pdv.data),
                  response.status == 0xA700 else { return }
            governor.endOperation()
        })
        try DicomDIMSEServer(configuration: configuration, query: A2QueryProvider(count: 0),
                             resourceGovernor: governor).handleAssociation(using: transport)
        let responses = try transport.commands()
        XCTAssertEqual(responses.compactMap(\.messageIDBeingRespondedTo), [1, 2])
        XCTAssertEqual(responses.compactMap(\.status), [0xA700, 0])
    }

    func test_findCancel_correlatesMessageID() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 7,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")])),
            (.init(commandField: DicomDIMSECommandField.cCancelRQ, messageIDBeingRespondedTo: 7), nil)])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), query: A2QueryProvider(delay: 100_000_000))
            .handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().compactMap(\.status), [0xFE00])
    }

    func test_get_isolatesFailureAndPreservesCounters() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveGet
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cGetRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.2350")]))])
        // No returned-storage SCP role was proposed: every object is counted as failed.
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), retrieve: A2RetrieveProvider())
            .handleAssociation(using: transport)
        let final = try XCTUnwrap(transport.commands().last)
        XCTAssertEqual(final.status, 0xB000)
        XCTAssertEqual(final.failedSuboperations, 2)
        XCTAssertEqual(final.completedSuboperations, 0)
        XCTAssertNil(final.remainingSuboperations)
    }

    func test_move_unknownDestinationUsesA801() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveMove
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cMoveRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, moveDestination: "UNKNOWN"),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), retrieve: A2RetrieveProvider(),
            moveDestinations: A2DestinationResolver()).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0xA801)
    }

    func test_mpps_invalidCreateUses0106() throws {
        let uid = DicomNetworkUID.modalityPerformedProcedureStepSOPClass
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.nCreateRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, affectedSOPInstanceUID: "2.25.1"),
            DicomDataSet(elements: [a2String(0x00400252, .CS, "COMPLETED")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), mpps: A2MPPSProvider())
            .handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0x0106)
    }

    /// An error with no status of its own: Processing failure in a normalized service, 0xC000 only in a composite one.
    func test_providerErrorWithoutAStatus_answersProcessingFailureToNormalizedRequests() throws {
        let mppsUID = DicomNetworkUID.modalityPerformedProcedureStepSOPClass
        let create = DicomDIMSECommandSet(affectedSOPClassUID: mppsUID, commandField: DicomDIMSECommandField.nCreateRQ,
            messageID: 1, commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, affectedSOPInstanceUID: "2.25.1")
        let set = DicomDIMSECommandSet(requestedSOPClassUID: mppsUID, commandField: DicomDIMSECommandField.nSetRQ,
            messageID: 1, commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet, requestedSOPInstanceUID: "2.25.1")
        for (command, state) in [(create, "IN PROGRESS"), (set, "COMPLETED")] {
            let transport = try A2Transport(uid: mppsUID, commands: [
                (command, DicomDataSet(elements: [a2String(0x00400252, .CS, state)]))
            ])
            try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), mpps: A2UnavailableMPPSProvider())
                .handleAssociation(using: transport)
            XCTAssertEqual(try transport.commands().last?.status, 0x0110, state)
        }

        let commitmentUID = DicomNetworkUID.storageCommitmentPushModelSOPClass
        let action = try A2Transport(uid: commitmentUID, commands: [(.init(requestedSOPClassUID: commitmentUID,
            commandField: DicomDIMSECommandField.nActionRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
            requestedSOPInstanceUID: DicomNetworkUID.storageCommitmentPushModelSOPInstance, actionTypeID: 1),
            DicomDataSet(elements: [a2String(0x00081195, .UI, "2.25.4713")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: A2CommitmentProvider())
            .handleAssociation(using: action)
        XCTAssertEqual(try action.commands().last?.status, 0x0110, "a request that names no instance")

        let findUID = DicomNetworkUID.studyRootQueryRetrieveFind
        let find = try A2Transport(uid: findUID, commands: [(.init(affectedSOPClassUID: findUID,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), query: A2UnavailableQueryProvider())
            .handleAssociation(using: find)
        XCTAssertEqual(try find.commands().last?.status, 0xC000)
    }

    func test_find_hierarchyRequiresUniqueAncestorKey() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let transport = try A2Transport(uid: uid, commands: [(.init(affectedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.cFindRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
            DicomDataSet(elements: [a2String(0x00080052, .CS, "SERIES")]))])
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), query: A2QueryProvider())
            .handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0xA900)
    }

    func test_asyncWindow_fourFindsRunConcurrently() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let commands: [(DicomDIMSECommandSet, DicomDataSet?)] = (1...4).map { id in
            (.init(affectedSOPClassUID: uid, commandField: DicomDIMSECommandField.cFindRQ,
                   messageID: UInt16(id), commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet),
             DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))
        }
        let window = DicomAsynchronousOperationsWindow(maximumInvoked: 4, maximumPerformed: 4)
        let transport = try A2Transport(uid: uid, commands: commands, window: window)
        try DicomDIMSEServer(configuration: .init(aeTitle: "ISIS", asynchronousOperationsWindow: window),
            query: A2QueryProvider(count: 1, delay: 50_000_000)).handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().filter { $0.status == 0 }.count, 4)
    }
}

/// A peer that sends each request once it has the final response to the one before, and whose reading is so prompt that
/// the listener's writer is still inside the write of that response.
private final class PromptPeerTransport: DicomAssociationTransport, @unchecked Sendable {
    struct Request {
        var contextID: UInt8
        var command: DicomDIMSECommandSet
        var dataSet: DicomDataSet?
    }

    private let condition = NSCondition()
    /// Each PDU, with how many final responses have to be in before it is sent.
    private var input: [(responses: Int, pdu: Data)]
    private var statuses: [UInt16] = []

    init(sopClasses: [String], requests: [Request]) throws {
        input = [(0, try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PEER",
            presentationContexts: sopClasses.enumerated().map { index, uid in
                .init(id: UInt8(index * 2 + 1), abstractSyntaxUID: uid, transferSyntaxes: [.explicitVRLittleEndian])
            }))))]
        for (index, request) in requests.enumerated() {
            input.append((index, try DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: request.contextID,
                isCommand: true, isLastFragment: true, data: request.command.encoded())]))))
            if let dataSet = request.dataSet {
                input.append((index, try DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: request.contextID,
                    isCommand: false, isLastFragment: true, data: DicomDataSetWriter.dataSetData(from: dataSet))]))))
            }
        }
        input.append((requests.count, try DicomPDUCodec.encode(.releaseRequest)))
    }

    var finalStatuses: [UInt16] { condition.withLock { statuses } }

    func readPDU() throws -> Data {
        try condition.withLock {
            guard let next = input.first else { throw DicomNetworkError.networkUnavailable("no more requests") }
            let deadline = Date().addingTimeInterval(10)
            while statuses.count < next.responses {
                guard condition.wait(until: deadline) else { throw DicomNetworkError.networkTimeout("final response") }
            }
            input.removeFirst()
            return next.pdu
        }
    }

    func writePDU(_ data: Data) throws {
        guard case .pData(let pdvs) = try DicomPDUCodec.decode(data), let pdv = pdvs.first, pdv.isCommand,
              let status = try DicomDIMSECommandSet.decode(pdv.data).status, status != 0xFF00 else { return }
        condition.withLock {
            statuses.append(status)
            condition.broadcast()
        }
        Thread.sleep(forTimeInterval: 0.3)
    }
}

/// Keeps the PDVs written to it.
private final class PDVRecordingTransport: DicomAssociationTransport {
    private(set) var pdvs: [DicomPDV] = []
    func readPDU() throws -> Data { throw DicomNetworkError.networkUnavailable("write only") }
    func writePDU(_ data: Data) throws {
        if case .pData(let written) = try DicomPDUCodec.decode(data) { pdvs += written }
    }
}

final class A2Transport: DicomAssociationTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var input: [Data]
    private var output: [Data] = []
    private let onWrite: (@Sendable (Data) -> Void)?
    init(uid: String, commands: [(DicomDIMSECommandSet, DicomDataSet?)],
         window: DicomAsynchronousOperationsWindow? = nil,
         onWrite: (@Sendable (Data) -> Void)? = nil) throws {
        self.onWrite = onWrite
        let request = DicomAssociationRequest(calledAETitle: "ISIS", callingAETitle: "PEER",
            presentationContexts: [.init(id: 1, abstractSyntaxUID: uid, transferSyntaxes: [.explicitVRLittleEndian])],
            maximumPDULength: 1024, asynchronousOperationsWindow: window)
        input = [try DicomPDUCodec.encode(.associationRequest(request))]
        for (command, identifier) in commands {
            input.append(try DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: 1, isCommand: true,
                isLastFragment: true, data: command.encoded())])))
            if let identifier {
                input.append(try DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: 1, isCommand: false,
                    isLastFragment: true, data: DicomDataSetWriter.dataSetData(from: identifier))])))
            }
        }
        input.append(try DicomPDUCodec.encode(.releaseRequest))
    }
    func readPDU() throws -> Data { lock.withLock { input.removeFirst() } }
    func writePDU(_ data: Data) {
        lock.withLock { output.append(data) }
        onWrite?(data)
    }
    func commands() throws -> [DicomDIMSECommandSet] {
        var bytes = Data(), result: [DicomDIMSECommandSet] = []
        for data in output {
            if case .pData(let pdvs) = try DicomPDUCodec.decode(data) {
                XCTAssertLessThanOrEqual(data.count - 6, 1024)
                for pdv in pdvs where pdv.isCommand {
                    bytes.append(pdv.data)
                    if pdv.isLastFragment { result.append(try DicomDIMSECommandSet.decode(bytes)); bytes.removeAll() }
                }
            }
        }
        return result
    }
}
