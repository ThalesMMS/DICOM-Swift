import XCTest
@testable import DicomCore

/// Issue #3379: a request received with even presentation context identifiers is negotiated, not dropped.
final class DicomEvenPresentationContextIDTests: XCTestCase {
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

    /// An A-ASSOCIATE-RQ proposing Verification on contexts 1 and 3, with those identifiers rewritten.
    private func request(identifiers: [UInt8]) throws -> Data {
        var pdu = try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "ISIS", callingAETitle: "PEER",
            presentationContexts: [
                .init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass, transferSyntaxes: [.implicitVRLittleEndian]),
                .init(id: 3, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass, transferSyntaxes: [.explicitVRLittleEndian])
            ])))
        // Variable items start after the 6-byte PDU header and the 68 fixed bytes; each is type, reserved, length.
        var offset = 74, found = 0
        while offset + 4 <= pdu.count, found < identifiers.count {
            let length = Int(pdu[offset + 2]) << 8 | Int(pdu[offset + 3])
            if pdu[offset] == 0x20 {
                pdu[offset + 4] = identifiers[found]
                found += 1
            }
            offset += 4 + length
        }
        XCTAssertEqual(found, identifiers.count)
        return pdu
    }

    func test_decode_requestWithEvenIdentifiers_keepsThem() throws {
        guard case .associationRequest(let decoded) = try DicomPDUCodec.decode(request(identifiers: [2, 4])) else {
            return XCTFail("expected an A-ASSOCIATE-RQ")
        }
        XCTAssertEqual(decoded.presentationContexts.map(\.id), [2, 4])
    }

    func test_decode_requestWithZeroOrDuplicateIdentifiers_isStillRefused() throws {
        XCTAssertThrowsError(try DicomPDUCodec.decode(request(identifiers: [0, 2]))) {
            XCTAssertEqual($0 as? DicomNetworkError, .invalidPresentationContextID(0))
        }
        XCTAssertThrowsError(try DicomPDUCodec.decode(request(identifiers: [2, 2]))) {
            XCTAssertEqual($0 as? DicomNetworkError, .invalidPresentationContextID(2))
        }
    }

    func test_encode_requestWithEvenIdentifier_isStillRefused() {
        let even = DicomAssociationRequest(calledAETitle: "ISIS", callingAETitle: "PEER", presentationContexts: [
            .init(id: 2, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass, transferSyntaxes: [.implicitVRLittleEndian])
        ])
        XCTAssertThrowsError(try DicomPDUCodec.encode(.associationRequest(even))) {
            XCTAssertEqual($0 as? DicomNetworkError, .invalidPresentationContextID(2))
        }
    }

    func test_listener_answersWithTheEvenIdentifiersProposed() throws {
        let wire = Wire([try request(identifiers: [2, 4])])
        try? DicomDIMSEServer(configuration: .init(aeTitle: "ISIS")).handleAssociation(using: wire)

        guard case .associationAccept(let accept)? = try wire.written.first.map(DicomPDUCodec.decode) else {
            return XCTFail("expected an A-ASSOCIATE-AC")
        }
        XCTAssertEqual(accept.presentationContexts.map(\.id), [2, 4])
        XCTAssertEqual(accept.presentationContexts.map(\.result), [.acceptance, .acceptance])
    }
}
