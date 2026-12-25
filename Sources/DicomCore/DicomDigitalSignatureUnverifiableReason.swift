//
//  DicomDigitalSignatureUnverifiableReason.swift
//  DicomCore
//
//  Why a Digital Signature could not be checked, as a value a caller can switch over (issue #3438).
//

import Foundation

/// Why `DicomDigitalSignatureVerifier` could not check a Digital Signature. `description` is the reason in
/// English; a caller with its own wording switches over the case.
public enum DicomDigitalSignatureUnverifiableReason: Equatable, Sendable, CustomStringConvertible {
    /// No MAC Parameters Sequence (4FFE,0001) Item has the MAC ID Number (0400,0005) of the signature.
    case missingMACParameters
    /// MAC Algorithm (0400,0015), as written, is not one the verifier computes.
    case unsupportedMACAlgorithm(String)
    /// MAC Calculation Transfer Syntax UID (0400,0010) is not an Explicit VR Little Endian encoding.
    case macTransferSyntaxNotExplicitVRLittleEndian
    /// Certificate Type (0400,0110) is not X509_1993_SIG, or Certificate of Signer (0400,0115) is not one.
    case missingCertificateOfSigner
    /// The Certificate of Signer holds no RSA key for the MAC Algorithm.
    case certificateWithoutRSAKey
    /// The signature covers Pixel Data inside a Sequence Item, which the reader does not keep.
    case nestedPixelDataNotKept
    /// The signature covers the Pixel Data of a deflated or big endian object, which is not re-encoded.
    case pixelDataNotReencoded
    /// Pixel Data ends before the length it declares.
    case pixelDataCutShort
    /// Encapsulated Pixel Data is not a sequence of fragments.
    case encapsulatedPixelDataNotFragments
    /// A Data Element named in Data Elements Signed (0400,0020) is not where the MAC is rebuilt from.
    case signedElementMissing(tag: Int)
    /// A signed Data Element cannot be written in the MAC encoding; `detail` is the writer's error.
    case signedElementNotEncodable(tag: Int, detail: String)
    /// An error the verifier does not classify, as it came.
    case other(String)

    public var description: String {
        switch self {
        case .missingMACParameters: return "no MAC Parameters Sequence Item for this signature"
        case .unsupportedMACAlgorithm(let name): return "MAC Algorithm \(name) is not supported"
        case .macTransferSyntaxNotExplicitVRLittleEndian:
            return "the MAC Calculation Transfer Syntax is not Explicit VR Little Endian"
        case .missingCertificateOfSigner: return "no X509_1993_SIG Certificate of Signer"
        case .certificateWithoutRSAKey: return "the Certificate of Signer holds no RSA key"
        case .nestedPixelDataNotKept:
            return "Pixel Data inside a Sequence Item is not kept by the reader, so its MAC cannot be rebuilt"
        case .pixelDataNotReencoded: return "Pixel Data of a deflated or big endian object is not re-encoded"
        case .pixelDataCutShort: return "Pixel Data is cut short"
        case .encapsulatedPixelDataNotFragments: return "encapsulated Pixel Data is not a sequence of fragments"
        case .signedElementMissing(let tag):
            return String(format: "signed element (%04X,%04X) is not in the data set", tag >> 16, tag & 0xFFFF)
        case .signedElementNotEncodable(let tag, let detail):
            return String(format: "signed element (%04X,%04X) cannot be encoded: ", tag >> 16, tag & 0xFFFF) + detail
        case .other(let text): return text
        }
    }
}
