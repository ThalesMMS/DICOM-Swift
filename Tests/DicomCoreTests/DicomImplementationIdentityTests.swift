import XCTest
@testable import DicomCore

/// Issue #3414: an application announces its own Implementation Class UID and Version Name.
final class DicomImplementationIdentityTests: XCTestCase {
    private final class Wire: DicomAssociationTransport, @unchecked Sendable {
        private var input: [Data]
        private(set) var written: [Data] = []
        init(_ input: [Data] = []) { self.input = input }
        func readPDU() throws -> Data {
            guard !input.isEmpty else { throw DicomNetworkError.networkTimeout("scripted peer") }
            return input.removeFirst()
        }
        func writePDU(_ data: Data) throws { written.append(data) }
    }

    private let identity = DicomImplementationIdentity(classUID: "2.25.4242", versionName: "APP_7")!

    private func echoRequest() throws -> Data {
        try DicomPDUCodec.encode(.associationRequest(DicomAssociationRequest(
            calledAETitle: "SCP", callingAETitle: "SCU",
            presentationContexts: [.init(id: 1, abstractSyntaxUID: DicomNetworkUID.verificationSOPClass,
                                         transferSyntaxes: [.implicitVRLittleEndian])])))
    }

    private func accept(in wire: Wire) throws -> DicomAssociationAccept {
        guard case .associationAccept(let accept) = try DicomPDUCodec.decode(try XCTUnwrap(wire.written.first)) else {
            throw DicomNetworkError.malformedCommandSet("expected an A-ASSOCIATE-AC")
        }
        return accept
    }

    /// Issue #3432: the File Meta Information of written files carries the identity the application set.
    func test_fileMetaImplementation_setByTheApplication_isWrittenWhenOptionsNameNone() async throws {
        let toolkit = DicomDataSetWriter.fileMetaImplementation
        defer { DicomDataSetWriter.fileMetaImplementation = toolkit }
        XCTAssertEqual(toolkit.classUID, DicomDataSetWriter.defaultImplementationClassUID)
        XCTAssertEqual(toolkit.versionName, "DICOMCORE_1")
        DicomDataSetWriter.fileMetaImplementation = (classUID: "2.25.4242", versionName: "APP_7")

        func fileMeta(_ bytes: Data) async throws -> DicomDataSet {
            try await DicomSourceMetadata.readPart10(from: DicomByteSource(data: bytes), mode: .strict).fileMetaInformation
        }
        let dataSet = DicomDataSet(elements: [
            DicomDataElement(tag: 0x00080016, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            DicomDataElement(tag: 0x00080018, vr: .UI, value: .strings(["2.25.1"]))
        ])
        let written = try await fileMeta(DicomDataSetWriter.part10Data(from: dataSet))
        XCTAssertEqual(written.string(for: 0x00020012), "2.25.4242")
        XCTAssertEqual(written.string(for: 0x00020013), "APP_7")
        let wrapped = try await fileMeta(DicomDataSetWriter.part10Data(
            fromEncodedDataSet: DicomDataSetWriter.dataSetData(from: dataSet), transferSyntax: .explicitVRLittleEndian,
            mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.7", mediaStorageSOPInstanceUID: "2.25.1"))
        XCTAssertEqual(wrapped.string(for: 0x00020013), "APP_7")
        let named = try await fileMeta(DicomDataSetWriter.part10Data(from: dataSet, options: .init(
            implementationClassUID: "2.25.7", implementationVersionName: "OTHER")))
        XCTAssertEqual(named.string(for: 0x00020012), "2.25.7")
        XCTAssertEqual(named.string(for: 0x00020013), "OTHER")
    }

    func test_init_invalidClassUIDOrVersionName_isNil() {
        XCTAssertNil(DicomImplementationIdentity(classUID: "", versionName: nil))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2.25.01", versionName: nil))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2.25.x", versionName: nil))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2." + String(repeating: "1", count: 63), versionName: nil))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2.25.1", versionName: ""))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2.25.1", versionName: String(repeating: "A", count: 17)))
        XCTAssertNil(DicomImplementationIdentity(classUID: "2.25.1", versionName: "VERSÃO"))
        XCTAssertNotNil(DicomImplementationIdentity(classUID: "2.25.1", versionName: String(repeating: "A", count: 16)))
        XCTAssertNotNil(DicomImplementationIdentity(classUID: "2.25.0.1", versionName: nil))
    }

    func test_defaultConfigurations_announceDicomSwift() {
        XCTAssertEqual(DicomImplementationIdentity.dicomSwift.versionName, "DICOMCORE_1")
        XCTAssertEqual(DicomDIMSEConnectionConfiguration(host: "h", port: 1, calledAETitle: "A", callingAETitle: "B")
            .implementationIdentity, .dicomSwift)
        XCTAssertEqual(DicomStorageSCPConfiguration(aeTitle: "A").implementationIdentity, .dicomSwift)
    }

    func test_scu_associationRequest_carriesTheConfiguredIdentity() throws {
        var configuration = DicomDIMSEConnectionConfiguration(host: "fake", port: 1, calledAETitle: "SCP",
                                                              callingAETitle: "SCU")
        configuration.implementationIdentity = identity
        let wire = Wire()

        _ = try? DicomDIMSEServiceSCU(configuration: configuration).verify(using: wire, progress: nil)

        guard case .associationRequest(let request)? = try wire.written.first.map(DicomPDUCodec.decode) else {
            return XCTFail("expected an A-ASSOCIATE-RQ")
        }
        XCTAssertEqual(request.implementationClassUID, "2.25.4242")
        XCTAssertEqual(request.implementationVersionName, "APP_7")
    }

    func test_storageSCP_associationAccept_carriesTheConfiguredIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var configuration = DicomStorageSCPConfiguration(aeTitle: "SCP")
        configuration.implementationIdentity = identity
        let wire = Wire([try echoRequest()])

        _ = try? DicomStorageSCPService(configuration: configuration,
                                        storage: try DicomFileStorageCache(directoryURL: directory))
            .handleAssociation(using: wire)

        let accept = try accept(in: wire)
        XCTAssertEqual(accept.implementationClassUID, "2.25.4242")
        XCTAssertEqual(accept.implementationVersionName, "APP_7")
    }

    func test_dimseServer_associationAccept_carriesTheConfiguredIdentity() throws {
        var configuration = DicomDIMSEServerConfiguration(aeTitle: "SCP")
        configuration.storage.implementationIdentity = DicomImplementationIdentity(classUID: "2.25.4242",
                                                                                   versionName: nil)!
        let wire = Wire([try echoRequest()])

        try? DicomDIMSEServer(configuration: configuration).handleAssociation(using: wire, progress: nil)

        let accept = try accept(in: wire)
        XCTAssertEqual(accept.implementationClassUID, "2.25.4242")
        XCTAssertNil(accept.implementationVersionName)
    }
}
