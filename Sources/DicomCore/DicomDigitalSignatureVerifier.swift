//
//  DicomDigitalSignatureVerifier.swift
//  DicomCore
//
//  Checks the Digital Signatures Sequence of an object against its signed Data Elements (issue #3412).
//
//  The verification flow follows DcmSwift's DICOMSignatureVerification (MIT License, Copyright (c) 2019-2026 OPALE);
//  the cryptography is the platform's Security framework.
//

import Foundation
import Security

/// Checks every Digital Signature of an object (PS3.3 C.12.1.1.3, PS3.15 Annex C): the RSA signatures of the Base,
/// Creator and Authorization RSA Digital Signature Profiles with a SHA-1, SHA-256, SHA-384 or SHA-512 MAC.
///
/// No certificate is checked against a trusted authority; see ``DicomDigitalSignatureVerification/Status``.
public enum DicomDigitalSignatureVerifier {
    /// Verifies the signatures of a Part 10 file, those inside Sequence Items too.
    ///
    /// - Returns: One result per Digital Signatures Sequence Item; empty when the object is not signed.
    /// - Throws: When the file cannot be parsed.
    public static func verify(part10 data: Data, limits: DicomDataSetParseLimits = .default) throws -> [DicomDigitalSignatureVerification] {
        let meta = try DicomPart10FileMetaParser.parse(data)
        guard let syntax = DicomTransferSyntax(rawValue: meta.transferSyntaxUID ?? "") else {
            throw DicomPart10FileMetaParser.ParserError.invalid("unknown transfer syntax")
        }
        let parse = try DicomDataSetParser.dataSetLocatingOmittedPixelData(from: data, startingAt: meta.dataSetOffset,
                                                                                transferSyntax: syntax, limits: limits)
        var pixelData: Source.PixelData = .absent
        if let header = parse.pixelDataHeader {
            if syntax.usesDataSetDeflate || syntax.isBigEndian {
                pixelData = .unavailable(.pixelDataNotReencoded)
            } else {
                let encapsulated = header.valueLength == UInt32.max
                let start = data.startIndex + header.valueOffset
                let end = encapsulated ? data.endIndex : start + Int(header.valueLength)
                let bitsAllocated = parse.dataSet.ints(for: .bitsAllocated).first ?? 16
                // Read in Implicit VR, native Pixel Data has no VR of its own: OB up to 8 Bits Allocated, OW above.
                let vr: DicomVR = encapsulated ? .OB : syntax.isExplicitVR ? header.vr : bitsAllocated <= 8 ? .OB : .OW
                pixelData = end <= data.endIndex
                    ? .present(.init(vr: vr, isEncapsulated: encapsulated, value: data[start..<end]))
                    : .unavailable(.pixelDataCutShort)
            }
        }
        let source = Source(pixelData: pixelData, omitsNestedPixelData: parse.omitsNestedPixelData)
        var results: [DicomDigitalSignatureVerification] = []
        // (data set, the sequence tags down to it, the inherited Specific Character Set); a stack keeps deep
        // objects off the call stack.
        var pending: [(DicomDataSet, [Int], DicomDataElement?)] = [(parse.dataSet, [], nil)]
        while let (dataSet, path, inherited) = pending.popLast() {
            let parameters = dataSet.sequenceItems(for: DicomDigitalSignatureMAC.macParametersSequence).map(\.dataSet)
            for signature in dataSet.sequenceItems(for: DicomDigitalSignatureMAC.digitalSignaturesSequence) {
                results.append(verify(signature.dataSet, parameters: parameters, in: dataSet, path: path,
                                      characterSet: inherited, source: source))
            }
            let characterSet = dataSet.element(for: .specificCharacterSet) ?? inherited
            for element in dataSet.elements.reversed() {
                guard case .sequence(let items) = element.value, element.tag != DicomDigitalSignatureMAC.macParametersSequence,
                      element.tag != DicomDigitalSignatureMAC.digitalSignaturesSequence else { continue }
                for item in items.reversed() { pending.append((item.dataSet, path + [element.tag], characterSet)) }
            }
        }
        return results
    }

    /// The DER object at the start of an OB value, without the byte that pads the value to an even length.
    private static func derObject(_ value: Data) -> Data {
        let bytes = [UInt8](value.prefix(6))
        guard bytes.count >= 2 else { return value }
        var length = Int(bytes[1]), header = 2
        if bytes[1] & 0x80 != 0 {
            let count = Int(bytes[1] & 0x7F)
            guard (1...4).contains(count), bytes.count >= 2 + count else { return value }
            length = bytes[2..<(2 + count)].reduce(0) { $0 << 8 | Int($1) }
            header += count
        }
        return header + length == value.count - 1 ? value.dropLast() : value
    }

    private struct Source {
        enum PixelData {
            case absent
            case present(DicomDigitalSignatureMAC.PixelData)
            case unavailable(DicomDigitalSignatureUnverifiableReason)
        }

        let pixelData: PixelData
        let omitsNestedPixelData: Bool
    }

    private static func verify(_ signature: DicomDataSet, parameters: [DicomDataSet], in dataSet: DicomDataSet, path: [Int],
                               characterSet: DicomDataElement?, source: Source) -> DicomDigitalSignatureVerification {
        let certificateBytes = signature.element(for: 0x04000115)?.bytesValue.map(derObject)
        var algorithmName = "", tags: [Int] = [], signer: String?
        func result(_ status: DicomDigitalSignatureVerification.Status) -> DicomDigitalSignatureVerification {
            .init(path: path, uid: signature.string(for: 0x04000100) ?? "", macAlgorithm: algorithmName, status: status,
                  signer: signer, certificate: certificateBytes, dateTime: signature.string(for: 0x04000105), signedTags: tags)
        }
        guard let macID = signature.ints(for: 0x04000005).first,
              let mac = parameters.first(where: { $0.ints(for: 0x04000005).first == macID }) else {
            return result(.unverifiable(.missingMACParameters))
        }
        algorithmName = mac.string(for: 0x04000015) ?? ""
        tags = mac.ints(for: 0x04000020)
        let algorithms: [String: SecKeyAlgorithm] = [
            "SHA1": .rsaSignatureMessagePKCS1v15SHA1, "SHA256": .rsaSignatureMessagePKCS1v15SHA256,
            "SHA384": .rsaSignatureMessagePKCS1v15SHA384, "SHA512": .rsaSignatureMessagePKCS1v15SHA512
        ]
        guard let algorithm = algorithms[algorithmName] else {
            return result(.unverifiable(.unsupportedMACAlgorithm(algorithmName)))
        }
        // PS3.3 C.12.1.1.3: the MAC is calculated in an Explicit VR Little Endian encoding.
        guard let macSyntax = DicomTransferSyntax(rawValue: mac.string(for: 0x04000010) ?? ""), macSyntax.isExplicitVR,
              !macSyntax.isBigEndian, !macSyntax.usesDataSetDeflate else {
            return result(.unverifiable(.macTransferSyntaxNotExplicitVRLittleEndian))
        }
        guard signature.string(for: 0x04000110) == "X509_1993_SIG", let certificateBytes,
              let certificate = SecCertificateCreateWithData(nil, certificateBytes as CFData) else {
            return result(.unverifiable(.missingCertificateOfSigner))
        }
        signer = SecCertificateCopySubjectSummary(certificate) as String?
        guard let key = SecCertificateCopyKey(certificate), SecKeyIsAlgorithmSupported(key, .verify, algorithm) else {
            return result(.unverifiable(.certificateWithoutRSAKey))
        }
        guard let signatureValue = signature.element(for: 0x04000120)?.bytesValue, !tags.isEmpty else {
            return result(.signatureMismatch)
        }
        var pixelData: DicomDigitalSignatureMAC.PixelData?
        if tags.contains(DicomTag.pixelData.rawValue) {
            guard path.isEmpty else { return result(.unverifiable(.nestedPixelDataNotKept)) }
            switch source.pixelData {
            case .absent: return result(.signatureMismatch)
            case .unavailable(let reason): return result(.unverifiable(reason))
            case .present(let value): pixelData = value
            }
        }
        // A signed Data Element that is gone is a change to the signed content.
        guard tags.allSatisfy({ $0 == DicomTag.pixelData.rawValue || dataSet.element(for: $0) != nil }) else {
            return result(.signatureMismatch)
        }
        let stream: Data
        do {
            stream = try DicomDigitalSignatureMAC.bytes(signed: tags, in: dataSet, pixelData: pixelData, signatureItem: signature,
                                                        characterSet: characterSet)
        } catch {
            return result(.unverifiable((error as? DicomDigitalSignatureMAC.Unencodable)?.reason ?? .other("\(error)")))
        }
        // An OB value of odd length is padded with one byte; the signature is the length of the key.
        let keyLength = SecKeyGetBlockSize(key)
        let candidates = signatureValue.count == keyLength + 1 ? [signatureValue.dropLast(), signatureValue] : [signatureValue]
        if candidates.contains(where: { SecKeyVerifySignature(key, algorithm, stream as CFData, Data($0) as CFData, nil) }) {
            return result(.signatureMatches)
        }
        let signsSequence = tags.contains { tag in
            if case .sequence = dataSet.element(for: tag)?.value { return true }
            return false
        }
        return result(source.omitsNestedPixelData && signsSequence ? .unverifiable(.nestedPixelDataNotKept) : .signatureMismatch)
    }
}
