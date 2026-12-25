//
//  DicomDIMSEServerCommitmentTests.swift
//  DicomCoreTests
//
//  Checks which Storage Commitment requests the server accepts and when their report leaves (issue #3972): an
//  instance the host does not have is reported, not refused, and one it is still importing delays the report.
//
//  Thales Matheus Mendonça Santos — December 2026
//

#if canImport(Network)
import DicomTestSupport
import XCTest
@testable import DicomCore

final class DicomDIMSEServerCommitmentTests: XCTestCase {
    private let sopClass = DicomStorageSOPClassUIDs.secondaryCaptureImageStorage

    func test_requestWithAMissingInstance_isAcceptedAndOnlyThatInstanceFails() async throws {
        let requester = try await Requester()
        addTeardownBlock { await requester.server.stop() }
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), moveDestinations: requester.resolver,
            commitment: CommitmentHost(), peerPrincipalResolver: { _, _, _ in authorizationPrincipal() },
            authorizer: AuthorizationTestPolicy(), resourceResolver: Self.knowsOnlyTheFirstInstance)
        let transport = try request(["2.25.1", "2.25.2"])

        try server.handleAssociation(using: transport)

        XCTAssertEqual(try transport.commands().last?.status, 0)
        let received = await requester.nextReport()
        let report = try XCTUnwrap(received)
        XCTAssertEqual(report.references.filter { $0.status == .committed }.map(\.sopInstanceUID), ["2.25.1"])
        let failed = report.references.filter { $0.status == .failed }
        XCTAssertEqual(failed.map(\.sopInstanceUID), ["2.25.2"])
        XCTAssertEqual(failed.map(\.failureReasonCode), [0x0112])
    }

    func test_requestWithAnUnauthorizedInstance_isRefusedAndNotRecorded() async throws {
        let policy = AuthorizationTestPolicy()
        await policy.deny("2.25.1")
        let host = CommitmentHost()
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: host,
            peerPrincipalResolver: { _, _, _ in authorizationPrincipal() }, authorizer: policy,
            resourceResolver: Self.knowsOnlyTheFirstInstance)
        let transport = try request(["2.25.2", "2.25.1"])

        try server.handleAssociation(using: transport)

        XCTAssertEqual(try transport.commands().last?.status, 0x0124)
        XCTAssertEqual(host.prepared.value, [])
    }

    /// Issue #4574: a catalog that cannot be read does not say that an instance is not stored.
    func test_requestWhoseLookupFails_isAProcessingFailureAndNotRecorded() throws {
        let host = CommitmentHost()
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: host,
                                      resourceResolver: { _ in throw URLError(.cannotOpenFile) })
        let transport = try request(["2.25.1"])

        try server.handleAssociation(using: transport)

        XCTAssertEqual(try transport.commands().last?.status, 0x0110)
        XCTAssertEqual(host.prepared.value, [])
    }

    func test_reportWhoseLookupFails_waitsForTheNextAttempt() async throws {
        let requester = try await Requester()
        addTeardownBlock { await requester.server.stop() }
        let host = CommitmentHost()
        host.importing.replace(with: true)
        let isFailing = DicomTestLockedValue(false)
        let failures = DicomTestLockedValue(0)
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), moveDestinations: requester.resolver,
                                      commitment: host, resourceResolver: { uid in
            guard isFailing.value else { return await Self.knowsOnlyTheFirstInstance(uid) }
            failures.withValue { $0 += 1 }
            throw URLError(.cannotOpenFile)
        })
        let transport = try request(["2.25.1"])
        try server.handleAssociation(using: transport)
        XCTAssertEqual(try transport.commands().last?.status, 0)
        isFailing.replace(with: true)
        host.importing.replace(with: false)
        for _ in 0 ..< 500 where failures.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(failures.value, 1)
        XCTAssertEqual(requester.reports.value, [])

        isFailing.replace(with: false)
        try await server.deliverPendingCommitmentReport(transactionUID: "2.25.3972", to: "PEER")

        let received = await requester.nextReport()
        XCTAssertEqual(received?.references.map(\.status), [.committed])
    }

    func test_importLongerThanTheTimeout_keepsTheAssociationOfARequesterWithNoDestinationForItsReport() async throws {
        let host = CommitmentHost()
        host.importing.replace(with: true)
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        configuration.storage.timeout = 0.5
        let server = DicomDIMSEServer(configuration: configuration, moveDestinations: A2DestinationResolver(),
                                      commitment: host)
        try server.start()
        let peer = LoopbackRequester(port: try XCTUnwrap(server.listeningPort))
        addTeardownBlock {
            peer.transport.close()
            await server.stop()
        }
        let action = DicomStorageCommitmentTracker.actionDataSet(transactionUID: "2.25.3972", references: [
            DicomStorageCommitmentReference(sopClassUID: sopClass, sopInstanceUID: "2.25.1")
        ])
        let accepted = try await Task.detached { try peer.requestCommitment(action) }.value
        XCTAssertEqual(accepted, 0)
        try await Task.sleep(for: .seconds(1.5))
        host.importing.replace(with: false)

        let report = try await Task.detached { try peer.readReport() }.value

        XCTAssertEqual(report.references.map(\.status), [.committed])
        let reported = Date()
        let isClosed = await Task.detached { peer.waitsUntilClosed() }.value
        XCTAssertTrue(isClosed)
        XCTAssertLessThan(Date().timeIntervalSince(reported), 8, "the idle timeout runs again after the report")
    }

    func test_reportWaitsForTheImportOfTheReceivedInstances() async throws {
        let requester = try await Requester()
        addTeardownBlock { await requester.server.stop() }
        let host = CommitmentHost()
        host.importing.replace(with: true)
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), moveDestinations: requester.resolver,
                                      commitment: host)
        try server.handleAssociation(using: try request(["2.25.1"]))
        do {
            try await server.deliverPendingCommitmentReport(transactionUID: "2.25.3972", to: "PEER")
            XCTFail("A retry must not report an instance that is still being imported")
        } catch let error as DicomDIMSEProviderError { XCTAssertEqual(error.status, 0xA700) }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(requester.reports.value, [])

        host.importing.replace(with: false)

        let received = await requester.nextReport()
        XCTAssertEqual(received?.references.map(\.status), [.committed])
    }

    /// Issue #3952: a silent return reads as a delivery to the durable retry.
    func test_pendingReport_withoutProviderOrReportThrows_andAlreadyDeliveredReturns() async throws {
        let withoutProvider = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"))
        let withoutReport = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: CommitmentHost())
        for server in [withoutProvider, withoutReport] {
            do {
                try await server.deliverPendingCommitmentReport(transactionUID: "2.25.3952", to: "PEER")
                XCTFail("Nothing was delivered")
            } catch let error as DicomDIMSEProviderError { XCTAssertEqual(error.status, 0xA700) }
        }
        let host = CommitmentHost()
        host.delivered.replace(with: true)
        try await DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), commitment: host)
            .deliverPendingCommitmentReport(transactionUID: "2.25.3952", to: "PEER")
    }

    // MARK: Helpers

    private static let knowsOnlyTheFirstInstance: @Sendable (String) async -> DicomResourceRef? = { uid in
        uid == "2.25.1" ? .instance(study: "2.25.10", series: "2.25.20", instance: uid) : nil
    }

    private func request(_ instances: [String]) throws -> A2Transport {
        let uid = DicomNetworkUID.storageCommitmentPushModelSOPClass
        return try A2Transport(uid: uid, commands: [(.init(requestedSOPClassUID: uid,
            commandField: DicomDIMSECommandField.nActionRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
            requestedSOPInstanceUID: DicomNetworkUID.storageCommitmentPushModelSOPInstance, actionTypeID: 1),
            DicomStorageCommitmentTracker.actionDataSet(transactionUID: "2.25.3972", references: instances.map {
                DicomStorageCommitmentReference(sopClassUID: sopClass, sopInstanceUID: $0)
            }))])
    }
}

/// A requester that is no node of the server, so its report can only come back on its own association.
private struct LoopbackRequester: Sendable {
    let transport: DicomTCPAssociationTransport
    private static let commitment = DicomNetworkUID.storageCommitmentPushModelSOPClass

    init(port: UInt16) { transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 20) }

    /// Associates, sends the N-ACTION and returns the status of its response.
    func requestCommitment(_ action: DicomDataSet) throws -> UInt16? {
        try transport.open()
        try transport.writePDU(DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "MODALITY", presentationContexts: [
                .init(id: 1, abstractSyntaxUID: Self.commitment, transferSyntaxes: [.explicitVRLittleEndian])
            ]))))
        guard case .associationAccept = try DicomPDUCodec.decode(transport.readPDU()) else {
            throw DicomStorageSCPError.associationRequestExpected
        }
        try send(DicomDIMSECommandSet(requestedSOPClassUID: Self.commitment,
            commandField: DicomDIMSECommandField.nActionRQ, messageID: 1,
            commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
            requestedSOPInstanceUID: DicomNetworkUID.storageCommitmentPushModelSOPInstance, actionTypeID: 1).encoded(),
            isCommand: true)
        try send(DicomDataSetWriter.dataSetData(from: action, transferSyntax: .explicitVRLittleEndian), isCommand: false)
        return try DicomDIMSECommandSet.decode(read(command: true)).status
    }

    /// Takes the N-EVENT-REPORT and confirms it.
    func readReport() throws -> DicomStorageCommitmentReport {
        let event = try DicomDIMSECommandSet.decode(read(command: true))
        let report = try DicomStorageCommitmentTracker.parseEventReportDataSet(
            DicomDataSetParser.dataSet(from: read(command: false), transferSyntax: .explicitVRLittleEndian))
        try send(DicomDIMSECommandSet(affectedSOPClassUID: Self.commitment,
            commandField: DicomDIMSECommandField.nEventReportRSP, messageIDBeingRespondedTo: event.messageID,
            status: 0, affectedSOPInstanceUID: event.affectedSOPInstanceUID, eventTypeID: event.eventTypeID).encoded(),
            isCommand: true)
        return report
    }

    /// True once the server ends the association.
    func waitsUntilClosed() -> Bool {
        while (try? transport.readPDU()) != nil {}
        return true
    }

    private func send(_ data: Data, isCommand: Bool) throws {
        try transport.writePDU(DicomPDUCodec.encode(.pData([DicomPDV(presentationContextID: 1, isCommand: isCommand,
                                                                     isLastFragment: true, data: data)])))
    }

    /// The next message part. The server sends each fragment in a PDU of its own.
    private func read(command: Bool) throws -> Data {
        var data = Data()
        while true {
            guard case .pData(let pdvs) = try DicomPDUCodec.decode(transport.readPDU()), let pdv = pdvs.first,
                  pdv.isCommand == command else { throw DicomStorageSCPError.associationRequestExpected }
            data.append(pdv.data)
            if pdv.isLastFragment { return data }
        }
    }
}

/// The node that asked for the commitment, `PEER` as `A2Transport` names it, taking the reports.
private struct Requester {
    let server: DicomDIMSEServer
    let resolver = A2DestinationResolver()
    let reports = DicomTestLockedValue<[DicomStorageCommitmentReport]>([])

    init() async throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "PEER", port: 0)
        configuration.bindAddress = "127.0.0.1"
        server = DicomDIMSEServer(configuration: configuration, commitmentResultHandler: { [reports] report in
            reports.withValue { $0.append(report) }
        })
        try server.start()
        await resolver.set("PEER", port: try XCTUnwrap(server.listeningPort))
    }

    func nextReport() async -> DicomStorageCommitmentReport? {
        for _ in 0 ..< 500 {
            if let report = reports.value.first { return report }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

/// Confirms every reference; `importing` stands for the import of what was just received.
private struct CommitmentHost: DicomStorageCommitmentProviding {
    let prepared = DicomTestLockedValue<[String]>([])
    let importing = DicomTestLockedValue(false)
    let delivered = DicomTestLockedValue(false)

    func prepare(transactionUID: String, references: [DicomStorageCommitmentReference],
                 context: DicomStorageCommitmentRequestContext) async throws {
        prepared.withValue { $0.append(transactionUID) }
    }

    func verify(transactionUID: String, references: [DicomStorageCommitmentReference]) async -> DicomStorageCommitmentResult {
        DicomStorageCommitmentReport(transactionUID: transactionUID, status: .committed, references: references)
    }

    func awaitsImport(transactionUID: String) async throws -> Bool { importing.value }

    func shouldDeliverReport(transactionUID: String) async throws -> Bool { !delivered.value }
}
#endif
