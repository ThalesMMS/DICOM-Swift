//
//  DicomTLSSessionTests.swift
//  DicomCoreTests
//
//  Checks, on loopback, the TLS session a DICOM connection reports and the cipher suites the PS3.15 B.12
//  profile leaves a TLS 1.2 handshake.
//
//  Thales Matheus Mendonça Santos — December 2026
//

#if canImport(Network) && canImport(Security) && os(macOS)
import Network
import Security
import DicomTestSupport
import XCTest
@testable import DicomCore

/// Issue #3414.
final class DicomTLSSessionTests: XCTestCase {
    private actor ContextRecorder: DicomAuthorizing {
        let policyVersion: Int64 = 0
        private(set) var contexts: [DicomAccessContext] = []
        func decide(principal: DicomPrincipal?, operation: DicomAccessOperation, resource: DicomResourceRef,
                    context: DicomAccessContext) -> DicomAuthorizationDecision {
            contexts.append(context)
            return .init(outcome: .allow, reason: .allowed, policyVersion: 0, recheckInterval: 30,
                         evaluatedAt: context.at)
        }
    }

    private var fixture: DicomTLSTestMaterial!

    override func setUpWithError() throws {
        fixture = try DicomTLSTestMaterial.write()
    }

    override func tearDown() {
        fixture.remove()
    }

    private func serverTLS(profile: DicomTLSSecurityProfile = .bcp195RFC8996) -> DicomTLSConfiguration {
        DicomTLSConfiguration(mode: .enabled,
                              material: DicomTLSMaterial(certificatePath: fixture.serverCertificatePath,
                                                         privateKeyPath: fixture.serverPrivateKeyPath),
                              securityProfile: profile)
    }

    private var clientTLS: DicomTLSConfiguration {
        DicomTLSConfiguration(mode: .enabled, serverName: "localhost",
                              material: DicomTLSMaterial(trustStorePath: fixture.caCertificatePath),
                              securityProfile: .bcp195RFC8996)
    }

    private func startServer(tls: DicomTLSConfiguration, query: (any DicomQueryProviding)? = nil,
                             authorizer: (any DicomAuthorizing)? = nil) throws -> UInt16 {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0, tls: tls)
        configuration.bindAddress = "127.0.0.1"
        let server = DicomDIMSEServer(configuration: configuration, query: query,
                                      peerPrincipalResolver: { _, _, _ in authorizationPrincipal() },
                                      authorizer: authorizer, exposure: .defaults(for: .localOnly))
        addTeardownBlock { await server.stop() }
        try server.start()
        return try XCTUnwrap(server.listeningPort)
    }

    /// Whether a client that offers only `suite`, in TLS 1.2, completes a handshake with the listener at `port`.
    private func tls12Handshake(offering suite: tls_ciphersuite_t, port: UInt16) -> Bool {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options.securityProtocolOptions, suite)
        let queue = DispatchQueue(label: "DicomTLSSessionTests.client")
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(true) }, queue)
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                                      using: NWParameters(tls: options, tcp: NWProtocolTCP.Options()))
        defer { connection.cancel() }
        let finished = DispatchSemaphore(value: 0)
        let ready = DicomSynchronousResult<Bool>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: if ready.resolve(.success(true)) { finished.signal() }
            case .failed, .waiting: if ready.resolve(.success(false)) { finished.signal() }
            default: break
            }
        }
        connection.start(queue: queue)
        guard finished.wait(timeout: .now() + 5) == .success else { return false }
        return (try? ready.get()) == true
    }

    func test_profileCipherSuites_areTheAEADSuitesWithEphemeralKeyExchange() {
        XCTAssertNil(DicomTLSSecurityProfile.none.cipherSuites)
        XCTAssertEqual(DicomTLSSecurityProfile.bcp195RFC8996.cipherSuites,
                       [0x1302, 0x1303, 0x1301, 0xC02C, 0xC030, 0xCCA9, 0xCCA8, 0xC02B, 0xC02F])
    }

    func test_clientTransport_reportsTheVersionTheSuiteAndTheServerCertificate() throws {
        let port = try startServer(tls: serverTLS())
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: port, timeout: 5, tls: clientTLS)
        XCTAssertNil(transport.tlsSession)
        try transport.open()
        defer { transport.close() }

        let session = try XCTUnwrap(transport.tlsSession)

        XCTAssertTrue([.tls12, .tls13].contains(session.protocolVersion))
        XCTAssertTrue(try XCTUnwrap(DicomTLSSecurityProfile.bcp195RFC8996.cipherSuites).contains(session.cipherSuite))
        let pem = try String(contentsOfFile: fixture.serverCertificatePath, encoding: .utf8)
        let base64 = pem.components(separatedBy: "-----END CERTIFICATE-----")[0]
            .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
            .filter { !$0.isWhitespace }
        XCTAssertEqual(session.peerCertificates.first, Data(base64Encoded: base64))
    }

    /// Issue #3802: a destination that asks who connects receives the identity its resolver gave.
    func test_moveAndCommitmentReport_sendTheUserIdentityOfTheDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("destination-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var destinationConfiguration = DicomDIMSEServerConfiguration(aeTitle: "DEST", port: 0, tls: serverTLS())
        destinationConfiguration.bindAddress = "127.0.0.1"
        let identities = DicomTestLockedValue<[DicomUserIdentity]>([])
        let reports = DicomTestLockedValue<[String]>([])
        let destination = DicomDIMSEServer(configuration: destinationConfiguration,
            storage: DicomStorageSCPService(configuration: destinationConfiguration.storage,
                                            storage: try DicomFileStorageCache(directoryURL: directory)),
            commitmentResultHandler: { report in reports.withValue { $0.append(report.transactionUID) } },
            identity: RecordingAuthenticator(identities: identities))
        addTeardownBlock { await destination.stop() }
        try destination.start()
        let identity = DicomUserIdentity.usernameAndPasscode("reader", passcode: "synthetic")
        let resolver = FixedMoveDestination(destination: DicomMoveDestination(
            host: "127.0.0.1", port: try XCTUnwrap(destination.listeningPort), tls: clientTLS, userIdentity: identity))
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        let server = DicomDIMSEServer(configuration: configuration, retrieve: A2RetrieveProvider(count: 2),
                                      moveDestinations: resolver, commitment: PendingCommitment())
        addTeardownBlock { await server.stop() }
        try server.start()
        let scu = DicomDIMSEServiceSCU(configuration: DicomDIMSEConnectionConfiguration(
            host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort), calledAETitle: "ISIS",
            callingAETitle: "VIEWER", timeout: 10))
        let identifier = DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY"), a2String(0x0020000D, .UI, "2.25.3802")])

        let move = try await Task.detached { try scu.move(identifier: identifier, moveDestinationAETitle: "DEST") }.value
        try await server.deliverPendingCommitmentReport(transactionUID: "2.25.38021", to: "DEST")

        XCTAssertEqual(move.status, 0)
        XCTAssertEqual(move.completedSuboperations, 2)
        XCTAssertEqual(reports.value, ["2.25.38021"])
        XCTAssertEqual(identities.value, [identity, identity])
    }

    private struct RecordingAuthenticator: DicomUserIdentityAuthenticating {
        let identities: DicomTestLockedValue<[DicomUserIdentity]>
        func authenticate(_ identity: DicomUserIdentity) throws -> DicomUserIdentityServerResponse? {
            identities.withValue { $0.append(identity) }
            return nil
        }
    }

    private struct FixedMoveDestination: DicomMoveDestinationResolving {
        let destination: DicomMoveDestination
        func resolve(aeTitle: String) async throws -> DicomMoveDestination? { destination }
    }

    private struct PendingCommitment: DicomStorageCommitmentProviding {
        func verify(transactionUID: String, references: [DicomStorageCommitmentReference]) async -> DicomStorageCommitmentResult {
            DicomStorageCommitmentReport(transactionUID: transactionUID, status: .committed, references: references)
        }
        func pendingReport(transactionUID: String) async throws -> DicomStorageCommitmentResult? {
            DicomStorageCommitmentReport(transactionUID: transactionUID, status: .committed, references: [
                DicomStorageCommitmentReference(sopClassUID: DicomStorageSOPClassUIDs.secondaryCaptureImageStorage, sopInstanceUID: "2.25.38022")])
        }
    }

    func test_clearTextTransport_reportsNoSession() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS", port: 0)
        configuration.bindAddress = "127.0.0.1"
        let server = DicomDIMSEServer(configuration: configuration, exposure: .defaults(for: .localOnly))
        addTeardownBlock { await server.stop() }
        try server.start()
        let transport = DicomTCPAssociationTransport(host: "127.0.0.1", port: try XCTUnwrap(server.listeningPort),
                                                     timeout: 5)
        try transport.open()
        defer { transport.close() }

        XCTAssertNil(transport.tlsSession)
    }

    func test_listener_handsTheSessionToTheAuthorizer() async throws {
        let recorder = ContextRecorder()
        let port = try startServer(tls: serverTLS(), query: A2QueryProvider(count: 1), authorizer: recorder)
        let scu = DicomDIMSEServiceSCU(configuration: .init(host: "127.0.0.1", port: port, calledAETitle: "ISIS",
                                                            callingAETitle: "PEER", timeout: 5, tls: clientTLS))

        _ = try scu.find(identifier: DicomDataSet(elements: [a2String(0x00080052, .CS, "STUDY")]))

        let recorded = await recorder.contexts.first?.tlsSession
        let session = try XCTUnwrap(recorded)
        XCTAssertTrue([.tls12, .tls13].contains(session.protocolVersion))
        XCTAssertEqual(session.peerCertificates, [], "The client presented no certificate")
    }

    func test_profile_refusesATLS12SuiteWithoutAEAD() throws {
        let restricted = try startServer(tls: serverTLS())
        let unrestricted = try startServer(tls: serverTLS(profile: .none))

        XCTAssertTrue(tls12Handshake(offering: .ECDHE_RSA_WITH_AES_256_GCM_SHA384, port: restricted))
        XCTAssertFalse(tls12Handshake(offering: .ECDHE_RSA_WITH_AES_256_CBC_SHA, port: restricted))
        XCTAssertFalse(tls12Handshake(offering: .RSA_WITH_AES_256_GCM_SHA384, port: restricted))
        XCTAssertTrue(tls12Handshake(offering: .ECDHE_RSA_WITH_AES_256_CBC_SHA, port: unrestricted),
                      "Without the profile the operating system still negotiates the suite")
    }
}
#endif
