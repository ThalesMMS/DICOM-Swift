import XCTest
@testable import DicomCore

/// Issue #3378: the listener says why it refused an association, and which presentation contexts it did not accept.
final class DicomDIMSEServerRefusalEventTests: XCTestCase {
    private final class Wire: DicomAssociationTransport, @unchecked Sendable {
        private var input: [Data]
        private(set) var written: [Data] = []
        init(_ input: [Data]) { self.input = input }
        func readPDU() throws -> Data {
            guard !input.isEmpty else { throw DicomNetworkError.networkTimeout("scripted peer") }
            return input.removeFirst()
        }
        func writePDU(_ data: Data) throws { written.append(data) }
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [DicomStorageSCPProgress] = []
        func append(_ value: DicomStorageSCPProgress) { lock.withLock { values.append(value) } }
        var refusals: [DicomAssociationRefusal] {
            lock.withLock { values.compactMap { if case .associationRefused(let refusal) = $0 { refusal } else { nil } } }
        }
        var all: [DicomStorageSCPProgress] { lock.withLock { values } }
    }

    private func request(called: String = "ISIS", calling: String = "PACS",
                         contexts: [DicomPresentationContextRequest]? = nil) throws -> Data {
        try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: called, callingAETitle: calling,
            presentationContexts: contexts ?? [.init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass,
                                                     transferSyntaxes: [.implicitVRLittleEndian])])))
    }

    private func serve(_ server: DicomDIMSEServer, _ pdus: [Data]) -> (Events, Wire) {
        let events = Events(), wire = Wire(pdus)
        try? server.handleAssociation(using: wire, progress: { events.append($0) })
        return (events, wire)
    }

    func test_wrongCalledAETitle_reportsTheReasonAndBothTitles() throws {
        let (events, wire) = serve(DicomDIMSEServer(configuration: .init(aeTitle: "ISIS")), [try request(called: "ISIX")])

        XCTAssertEqual(events.refusals, [.init(reason: .calledAETitleNotRecognized, callingAETitle: "PACS",
                                               calledAETitle: "ISIX")])
        guard case .associationReject(let reject)? = try wire.written.first.map(DicomPDUCodec.decode) else {
            return XCTFail("expected an A-ASSOCIATE-RJ")
        }
        XCTAssertEqual(reject.reason, .calledAENotRecognized)
    }

    func test_callingAETitleOutsideTheAllowedList_reportsTheReason() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        configuration.storage.allowedCallingAETitles = ["TRUSTED"]
        let (events, _) = serve(DicomDIMSEServer(configuration: configuration), [try request(calling: "UNTRUSTED")])

        XCTAssertEqual(events.refusals, [.init(reason: .callingAETitleNotAllowed, callingAETitle: "UNTRUSTED",
                                               calledAETitle: "ISIS")])
    }

    private struct Authenticator: DicomUserIdentityAuthenticating {
        func authenticate(_ identity: DicomUserIdentity) throws -> DicomUserIdentityServerResponse? {
            throw DicomNetworkError.networkTimeout("wrong credentials")
        }
    }

    func test_userIdentityMissingOrRejected_reportsWhich() throws {
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), identity: Authenticator())
        XCTAssertEqual(serve(server, [try request()]).0.refusals.map(\.reason), [.userIdentityMissing])

        let withIdentity = try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PACS",
            presentationContexts: [.init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass,
                                         transferSyntaxes: [.implicitVRLittleEndian])],
            userIdentity: .username("reader"))))
        let refusal = try XCTUnwrap(serve(server, [withIdentity]).0.refusals.first)
        XCTAssertEqual(refusal.reason, .userIdentityRejected)
        XCTAssertNil(refusal.detail, "nothing of the credentials or of the authenticator's error is reported")
    }

    func test_unreadableFirstPDU_reportsAnInvalidRequestWithTheError() {
        let (events, _) = serve(DicomDIMSEServer(configuration: .init(aeTitle: "ISIS")), [Data([0x47, 0x45, 0x54, 0x20, 0x2F, 0x20])])

        XCTAssertEqual(events.refusals.map(\.reason), [.invalidAssociationRequest])
        XCTAssertNil(events.refusals.first?.callingAETitle)
        XCTAssertFalse(events.refusals.first?.detail?.isEmpty ?? true)
    }

    func test_unsupportedAbstractSyntax_isReportedAfterTheAcceptance() throws {
        let unknown = "1.2.840.10008.5.1.4.1.1.999999"
        let (events, _) = serve(DicomDIMSEServer(configuration: .init(aeTitle: "ISIS")), [try request(contexts: [
            .init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass, transferSyntaxes: [.implicitVRLittleEndian]),
            .init(id: 3, abstractSyntaxUID: unknown, transferSyntaxes: [.implicitVRLittleEndian])
        ])])

        XCTAssertTrue(events.refusals.isEmpty)
        XCTAssertTrue(events.all.contains(.associationAccepted(callingAETitle: "PACS")))
        XCTAssertTrue(events.all.contains(.presentationContextsRefused(callingAETitle: "PACS", contexts: [
            .init(abstractSyntaxUID: unknown, result: .abstractSyntaxNotSupported)
        ])))
    }
}
