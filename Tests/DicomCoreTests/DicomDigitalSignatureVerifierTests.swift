//
//  DicomDigitalSignatureVerifierTests.swift
//  DicomCoreTests
//
//  Digital Signatures of synthetic objects are checked against their signed elements (issue #3412). The key and
//  the certificate are generated at run time; nothing here is a real credential.
//

import Security
import XCTest
@testable import DicomCore

final class DicomDigitalSignatureVerifierTests: XCTestCase {
    // MARK: - A run-time signer

    private struct Signer {
        let key: SecKey
        let certificate: Data

        /// DER: tag, length, content.
        private static func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
            var length = [UInt8]()
            if content.count < 0x80 {
                length = [UInt8(content.count)]
            } else {
                var count = content.count
                while count > 0 { length.insert(UInt8(count & 0xFF), at: 0); count >>= 8 }
                length.insert(0x80 | UInt8(length.count), at: 0)
            }
            return [tag] + length + content
        }

        init() throws {
            var error: Unmanaged<CFError>?
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
            key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
            let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
            let pkcs1 = [UInt8](try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, &error)) as Data)
            // A self-signed X.509 v3 certificate for CN=Synthetic Signer.
            let sha256WithRSA = Self.der(0x30, [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00])
            let name = Self.der(0x30, Self.der(0x31, Self.der(0x30, [0x06, 0x03, 0x55, 0x04, 0x03] + Self.der(0x0C, Array("Synthetic Signer".utf8)))))
            let validity = Self.der(0x30, Self.der(0x17, Array("260101000000Z".utf8)) + Self.der(0x17, Array("460101000000Z".utf8)))
            let keyInfo = Self.der(0x30, Self.der(0x30, [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00])
                + Self.der(0x03, [0x00] + pkcs1))
            let tbs = Self.der(0x30, [0xA0, 0x03, 0x02, 0x01, 0x02, 0x02, 0x01, 0x01] + sha256WithRSA + name + validity + name + keyInfo)
            let signature = [UInt8](try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(tbs) as CFData, &error)) as Data)
            certificate = Data(Self.der(0x30, tbs + sha256WithRSA + Self.der(0x03, [0x00] + signature)))
        }

        /// Adds a MAC Parameters item and a Digital Signatures item that sign `tags` of `dataSet`.
        func sign(_ dataSet: DicomDataSet, tags: [Int], macAlgorithm: String = "SHA256",
                  pixelData: DicomDigitalSignatureMAC.PixelData? = nil) throws -> DicomDataSet {
            let mac = DicomDataSet(elements: [
                .init(tag: 0x04000005, vr: .US, value: .unsignedIntegers([7])),
                .init(tag: 0x04000010, vr: .UI, value: .strings([DicomTransferSyntax.explicitVRLittleEndian.rawValue])),
                .init(tag: 0x04000015, vr: .CS, value: .strings([macAlgorithm])),
                .init(tag: 0x04000020, vr: .AT, value: .unsignedIntegers(tags.map { UInt($0) }))
            ])
            var item = DicomDataSet(elements: [
                .init(tag: 0x04000005, vr: .US, value: .unsignedIntegers([7])),
                .init(tag: 0x04000100, vr: .UI, value: .strings(["2.25.341200"])),
                .init(tag: 0x04000105, vr: .DT, value: .strings(["20260102030405.000000+0000"])),
                .init(tag: 0x04000110, vr: .CS, value: .strings(["X509_1993_SIG"]))
            ])
            let stream = try DicomDigitalSignatureMAC.bytes(signed: tags, in: dataSet, pixelData: pixelData, signatureItem: item, characterSet: nil)
            let algorithms: [String: SecKeyAlgorithm] = ["SHA1": .rsaSignatureMessagePKCS1v15SHA1, "SHA512": .rsaSignatureMessagePKCS1v15SHA512]
            var error: Unmanaged<CFError>?
            let signature = try XCTUnwrap(SecKeyCreateSignature(key, algorithms[macAlgorithm] ?? .rsaSignatureMessagePKCS1v15SHA256, stream as CFData, &error)) as Data
            item.set(.init(tag: 0x04000115, vr: .OB, value: .bytes(certificate)))
            item.set(.init(tag: 0x04000120, vr: .OB, value: .bytes(signature)))
            return dataSet
                .setting(.init(tag: DicomDigitalSignatureMAC.macParametersSequence, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: mac)])))
                .setting(.init(tag: DicomDigitalSignatureMAC.digitalSignaturesSequence, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
        }
    }

    private static let signedTags = [0x00080016, 0x00080018, 0x00100010, 0x00100020, 0x00081140, 0x00280010, 0x00280011, 0x7FE00010]

    private func object() -> DicomDataSet {
        let reference = DicomDataSet(elements: [
            .init(tag: 0x00081150, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            .init(tag: 0x00081155, vr: .UI, value: .strings(["2.25.341209"]))
        ])
        return DicomDataSet(elements: [
            .init(tag: 0x00080005, vr: .CS, value: .strings(["ISO_IR 192"])),
            .init(tag: 0x00080016, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            .init(tag: 0x00080018, vr: .UI, value: .strings(["2.25.341201"])),
            .init(tag: 0x00080060, vr: .CS, value: .strings(["OT"])),
            .init(tag: 0x00081140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: reference)])),
            .init(tag: 0x00100010, vr: .PN, value: .strings(["Sintético^João"])),
            .init(tag: 0x00100020, vr: .LO, value: .strings(["SYN-3412"])),
            .init(tag: 0x0020000D, vr: .UI, value: .strings(["2.25.341202"])),
            .init(tag: 0x0020000E, vr: .UI, value: .strings(["2.25.341203"])),
            .init(tag: 0x00280002, vr: .US, value: .unsignedIntegers([1])),
            .init(tag: 0x00280004, vr: .CS, value: .strings(["MONOCHROME2"])),
            .init(tag: 0x00280010, vr: .US, value: .unsignedIntegers([2])),
            .init(tag: 0x00280011, vr: .US, value: .unsignedIntegers([3])),
            .init(tag: 0x00280100, vr: .US, value: .unsignedIntegers([16])),
            .init(tag: 0x00280101, vr: .US, value: .unsignedIntegers([16])),
            .init(tag: 0x00280102, vr: .US, value: .unsignedIntegers([15])),
            .init(tag: 0x00280103, vr: .US, value: .unsignedIntegers([0])),
            .init(tag: 0x7FE00010, vr: .OW, value: .bytes(Data([1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0])))
        ])
    }

    private func verify(_ dataSet: DicomDataSet, _ syntax: DicomTransferSyntax = .explicitVRLittleEndian) throws -> [DicomDigitalSignatureVerification] {
        try DicomDigitalSignatureVerifier.verify(part10: DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax)))
    }

    // MARK: - Tests

    func test_signedObject_matchesAndReportsTheSignerAndTheSignedElements() throws {
        let signer = try Signer()
        let results = try verify(signer.sign(object(), tags: Self.signedTags))
        XCTAssertEqual(results, [DicomDigitalSignatureVerification(
            path: [], uid: "2.25.341200", macAlgorithm: "SHA256", status: .signatureMatches, signer: "Synthetic Signer",
            certificate: signer.certificate, dateTime: "20260102030405.000000+0000", signedTags: Self.signedTags)])
        for algorithm in ["SHA1", "SHA512"] {
            XCTAssertEqual(try verify(signer.sign(object(), tags: Self.signedTags, macAlgorithm: algorithm)).map(\.status), [.signatureMatches], algorithm)
        }
    }

    func test_signedObjectReadInImplicitVR_stillMatches() throws {
        let signed = try Signer().sign(object(), tags: Self.signedTags)
        XCTAssertEqual(try verify(signed, .implicitVRLittleEndian).map(\.status), [.signatureMatches])
    }

    func test_changedOrRemovedSignedElement_isAMismatch() throws {
        let signed = try Signer().sign(object(), tags: Self.signedTags)
        let renamed = signed.setting(.init(tag: 0x00100020, vr: .LO, value: .strings(["SYN-3413"])))
        XCTAssertEqual(try verify(renamed).map(\.status), [.signatureMismatch])
        let repainted = signed.setting(.init(tag: 0x7FE00010, vr: .OW, value: .bytes(Data([1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 7, 0]))))
        XCTAssertEqual(try verify(repainted).map(\.status), [.signatureMismatch])
        let reference = DicomDataSet(elements: [.init(tag: 0x00081155, vr: .UI, value: .strings(["2.25.341299"]))])
        let rewired = signed.setting(.init(tag: 0x00081140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: reference)])))
        XCTAssertEqual(try verify(rewired).map(\.status), [.signatureMismatch])
        let removed = DicomDataSet(elements: signed.elements.filter { $0.tag != 0x00100010 })
        XCTAssertEqual(try verify(removed).map(\.status), [.signatureMismatch])
        // An element outside the signature may change.
        let unsigned = signed.setting(.init(tag: 0x00080060, vr: .CS, value: .strings(["SC"])))
        XCTAssertEqual(try verify(unsigned).map(\.status), [.signatureMatches])
    }

    func test_signatureOfAnotherKey_isAMismatch() throws {
        let signer = try Signer(), other = try Signer()
        var signed = try signer.sign(object(), tags: Self.signedTags)
        var item = try XCTUnwrap(signed.sequenceItems(for: DicomDigitalSignatureMAC.digitalSignaturesSequence).first?.dataSet)
        item.set(.init(tag: 0x04000115, vr: .OB, value: .bytes(other.certificate)))
        signed.set(.init(tag: DicomDigitalSignatureMAC.digitalSignaturesSequence, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
        XCTAssertEqual(try verify(signed).map(\.status), [.signatureMismatch])
    }

    func test_unsupportedAlgorithmOrMissingParameters_isUnverifiableNotAMismatch() throws {
        let signer = try Signer()
        let ripemd = try verify(signer.sign(object(), tags: Self.signedTags, macAlgorithm: "RIPEMD160"))
        XCTAssertEqual(ripemd.map(\.status), [.unverifiable(.unsupportedMACAlgorithm("RIPEMD160"))])
        XCTAssertEqual(ripemd.first?.signedTags, Self.signedTags)

        let signed = try signer.sign(object(), tags: Self.signedTags)
        let orphan = DicomDataSet(elements: signed.elements.filter { $0.tag != DicomDigitalSignatureMAC.macParametersSequence })
        XCTAssertEqual(try verify(orphan).map(\.status), [.unverifiable(.missingMACParameters)])

        var item = try XCTUnwrap(signed.sequenceItems(for: DicomDigitalSignatureMAC.digitalSignaturesSequence).first?.dataSet)
        item.set(.init(tag: 0x04000115, vr: .OB, value: .bytes(Data([1, 2, 3, 4]))))
        let broken = signed.setting(.init(tag: DicomDigitalSignatureMAC.digitalSignaturesSequence, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
        XCTAssertEqual(try verify(broken).map(\.status), [.unverifiable(.missingCertificateOfSigner)])
    }

    /// Issue #3438: the reason is a value; its description keeps the English wording.
    func test_unverifiableReason_describesItselfInEnglishWithTheTagOfASignedElement() {
        XCTAssertEqual("\(DicomDigitalSignatureUnverifiableReason.unsupportedMACAlgorithm("MD5"))", "MAC Algorithm MD5 is not supported")
        XCTAssertEqual(DicomDigitalSignatureUnverifiableReason.signedElementMissing(tag: 0x00080018).description,
                       "signed element (0008,0018) is not in the data set")
        XCTAssertEqual(DicomDigitalSignatureUnverifiableReason.signedElementNotEncodable(tag: 0x00100010, detail: "unsupported").description,
                       "signed element (0010,0010) cannot be encoded: unsupported")
    }

    func test_unsignedObject_hasNoResults() throws {
        XCTAssertEqual(try verify(object()), [])
    }

    func test_signatureInsideASequenceItem_isReportedWithItsPath() throws {
        let signer = try Signer()
        let item = DicomDataSet(elements: [
            .init(tag: 0x00081150, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            .init(tag: 0x00081155, vr: .UI, value: .strings(["2.25.341209"]))
        ])
        let signedItem = try signer.sign(item, tags: [0x00081150, 0x00081155])
        let dataSet = object().setting(.init(tag: 0x00081140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: signedItem)])))
        let results = try verify(dataSet)
        XCTAssertEqual(results.map(\.path), [[0x00081140]])
        XCTAssertEqual(results.map(\.status), [.signatureMatches])
    }

    func test_encapsulatedPixelData_isSignedAsItsFragments() throws {
        let fragment = Data([0xFF, 0xD8, 0xFF, 0xD9, 0x01, 0x02])
        let stream = try DicomEncapsulatedPixelDataWriter.encapsulate(fragments: [fragment], emptyBasicOffsetTable: true).pixelData
        let dataSet = object().setting(.init(tag: 0x7FE00010, vr: .OB, value: .bytes(stream)))
        let signed = try Signer().sign(dataSet, tags: Self.signedTags, pixelData: .init(vr: .OB, isEncapsulated: true, value: stream))
        XCTAssertEqual(try verify(signed, .jpegBaseline).map(\.status), [.signatureMatches])

        let other = try DicomEncapsulatedPixelDataWriter.encapsulate(fragments: [Data([0xFF, 0xD8, 0xFF, 0xD9, 0x01, 0x03])], emptyBasicOffsetTable: true).pixelData
        let repainted = signed.setting(.init(tag: 0x7FE00010, vr: .OB, value: .bytes(other)))
        XCTAssertEqual(try verify(repainted, .jpegBaseline).map(\.status), [.signatureMismatch])
    }

    func test_signedPixelDataInsideASequenceItem_isUnverifiableNotAMismatch() throws {
        let reason = DicomDigitalSignatureUnverifiableReason.nestedPixelDataNotKept
        let signer = try Signer()
        let pixels = Data([1, 2, 3, 4])
        let icon = DicomDataSet(elements: [
            .init(tag: 0x00280010, vr: .US, value: .unsignedIntegers([2])),
            .init(tag: 0x00280011, vr: .US, value: .unsignedIntegers([2])),
            .init(tag: 0x00280100, vr: .US, value: .unsignedIntegers([8])),
            .init(tag: 0x7FE00010, vr: .OB, value: .bytes(pixels))
        ])
        func withIcon(_ item: DicomDataSet) -> DicomDataSet {
            object().setting(.init(tag: 0x00880200, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
        }

        // The signature is in the item and names the item's Pixel Data.
        let signedIcon = try signer.sign(icon, tags: [0x00280010, 0x00280011, 0x7FE00010],
                                         pixelData: .init(vr: .OB, isEncapsulated: false, value: pixels))
        let inItem = try verify(withIcon(signedIcon))
        XCTAssertEqual(inItem.map(\.path), [[0x00880200]])
        XCTAssertEqual(inItem.map(\.status), [.unverifiable(reason)])

        // The signature is at the top and names the sequence whose item holds Pixel Data.
        let atTop = try verify(signer.sign(withIcon(icon), tags: [0x00080018, 0x00880200]))
        XCTAssertEqual(atTop.map(\.path), [[]])
        XCTAssertEqual(atTop.map(\.status), [.unverifiable(reason)])
    }

    // MARK: - Interoperability

    /// A signature made by DCMTK's dcmsign, with a key openssl generates here, when both tools are installed.
    func test_objectSignedByDCMTK_matchesAndATamperedCopyDoesNot() throws {
        func tool(_ name: String) -> URL? {
            ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        }
        guard let dcmsign = tool("dcmsign"), let openssl = tool("openssl") else {
            throw XCTSkip("dcmsign and openssl are not installed")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dicom-signature-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func run(_ executable: URL, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw XCTSkip("\(executable.lastPathComponent) \(arguments.first ?? "") failed") }
        }
        try run(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem",
                          "-subj", "/CN=Synthetic DCMTK Signer", "-days", "2"])
        try DicomDataSetWriter.part10Data(from: object(), options: .init(
            mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.7", mediaStorageSOPInstanceUID: "2.25.341201"))
            .write(to: directory.appendingPathComponent("plain.dcm"))
        try run(dcmsign, ["--sign", "key.pem", "cert.pem", "--mac-sha256", "plain.dcm", "signed.dcm"])

        let signed = try Data(contentsOf: directory.appendingPathComponent("signed.dcm"))
        let results = try DicomDigitalSignatureVerifier.verify(part10: signed)
        XCTAssertEqual(results.map(\.status), [.signatureMatches])
        XCTAssertEqual(results.first?.signer, "Synthetic DCMTK Signer")
        XCTAssertEqual(results.first?.signedTags.contains(0x7FE00010), true)

        var tampered = signed
        let range = try XCTUnwrap(tampered.range(of: Data("SYN-3412".utf8)))
        tampered.replaceSubrange(range, with: Data("SYN-3413".utf8))
        XCTAssertEqual(try DicomDigitalSignatureVerifier.verify(part10: tampered).map(\.status), [.signatureMismatch])
    }
}
