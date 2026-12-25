//
//  DicomDIMSEServerCallingAETitleProviderTests.swift
//  DicomCoreTests
//
//  Issue #3386: the listener asks who may connect at every association request, so the list changes without a
//  restart; and it never answers fuzzy person name matching or timezone adjustment as supported.
//

import XCTest
import DicomTestSupport
@testable import DicomCore

final class DicomDIMSEServerCallingAETitleProviderTests: XCTestCase {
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

    func test_listChangedBetweenAssociations_isAppliedToTheNextRequest() throws {
        let allowed = DicomTestLockedValue<Set<String>>(["PACS"])
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), allowedCallingAETitles: { allowed.value })

        XCTAssertTrue(try answer(of: server, calling: "PACS").isAccept)
        XCTAssertEqual(try answer(of: server, calling: "MODALITY").rejectReason, .callingAENotRecognized)

        allowed.replace(with: ["MODALITY"])
        XCTAssertEqual(try answer(of: server, calling: "PACS").rejectReason, .callingAENotRecognized)
        XCTAssertTrue(try answer(of: server, calling: "MODALITY").isAccept)

        allowed.replace(with: [])
        XCTAssertTrue(try answer(of: server, calling: "PACS").isAccept, "an empty list accepts any caller")
    }

    func test_listedTitle_isAcceptedInAnyLetterCase() throws {
        for listed in ["CT_Sala1", "CT_SALA1"] {
            let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), allowedCallingAETitles: { [listed] })
            for calling in ["CT_Sala1", "CT_SALA1", "ct_sala1"] {
                XCTAssertTrue(try answer(of: server, calling: calling).isAccept, "\(calling) with \(listed) listed")
            }
            XCTAssertEqual(try answer(of: server, calling: "CT_Sala2").rejectReason, .callingAENotRecognized)
        }
    }

    func test_titlesPaddedWithNUL_areAcceptedWithAndWithoutAList() throws {
        for listed in [[], ["PACS"]] as [Set<String>] {
            let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), allowedCallingAETitles: { listed })
            XCTAssertTrue(try answer(of: server, calling: "PACS", paddedWithNUL: true).isAccept)
            XCTAssertEqual(try answer(of: server, called: "ISIX", calling: "PACS", paddedWithNUL: true).rejectReason,
                           .calledAENotRecognized)
        }
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS"), allowedCallingAETitles: { ["PACS"] })
        XCTAssertEqual(try answer(of: server, calling: "PACS2", paddedWithNUL: true).rejectReason, .callingAENotRecognized)
    }

    func test_provider_replacesTheListOfTheConfiguration() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "ISIS")
        configuration.storage.allowedCallingAETitles = ["PACS"]

        let fixed = DicomDIMSEServer(configuration: configuration)
        XCTAssertEqual(try answer(of: fixed, calling: "MODALITY").rejectReason, .callingAENotRecognized)

        let provided = DicomDIMSEServer(configuration: configuration, allowedCallingAETitles: { ["MODALITY"] })
        XCTAssertTrue(try answer(of: provided, calling: "MODALITY").isAccept)
        XCTAssertEqual(try answer(of: provided, calling: "PACS").rejectReason, .callingAENotRecognized)
    }

    func test_fuzzyPersonNameAndTimezoneAdjustment_areAnsweredAsNotSupportedEvenWhenConfigured() throws {
        let uid = DicomNetworkUID.studyRootQueryRetrieveFind
        let everything = DicomSOPClassExtendedNegotiation(sopClassUID: uid, relationalQueries: true, dateTimeMatching: true,
                                                          fuzzyPersonNameMatching: true, timezoneQueryAdjustment: true)
        let server = DicomDIMSEServer(configuration: .init(aeTitle: "ISIS", extendedNegotiations: [everything]),
                                      query: A2QueryProvider())
        let wire = Wire([try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PACS",
            presentationContexts: [.init(id: 1, abstractSyntaxUID: uid, transferSyntaxes: [.implicitVRLittleEndian])],
            extendedNegotiations: [everything])))])
        try? server.handleAssociation(using: wire, progress: nil)

        guard case .associationAccept(let accept) = try DicomPDUCodec.decode(try XCTUnwrap(wire.written.first)) else {
            return XCTFail("expected an A-ASSOCIATE-AC")
        }
        let answered = try XCTUnwrap(accept.extendedNegotiation(for: uid))
        XCTAssertTrue(answered.relationalQueries)
        XCTAssertTrue(answered.dateTimeMatching)
        XCTAssertFalse(answered.fuzzyPersonNameMatching)
        XCTAssertFalse(answered.timezoneQueryAdjustment)
    }

    private func answer(of server: DicomDIMSEServer, called: String = "ISIS", calling: String,
                        paddedWithNUL: Bool = false) throws -> DicomPDU {
        let request = try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: called, callingAETitle: calling,
            presentationContexts: [.init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass,
                                         transferSyntaxes: [.implicitVRLittleEndian])])))
        let wire = Wire([paddedWithNUL ? request.paddingAETitlesWithNUL() : request])
        try? server.handleAssociation(using: wire, progress: nil)
        return try DicomPDUCodec.decode(try XCTUnwrap(wire.written.first))
    }
}

private extension DicomPDU {
    var isAccept: Bool {
        if case .associationAccept = self { return true }
        return false
    }

    var rejectReason: DicomAssociationRejectReason? {
        if case .associationReject(let reject) = self { return reject.reason }
        return nil
    }
}
