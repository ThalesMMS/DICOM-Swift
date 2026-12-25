//
//  DicomDigitalSignatureVerification.swift
//  DicomCore
//
//  The outcome of checking one Digital Signature of an object (issue #3412).
//

import Foundation

/// The outcome of checking one item of a Digital Signatures Sequence (FFFA,FFFA).
public struct DicomDigitalSignatureVerification: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// The signature matches the signed Data Elements under the public key of the Certificate of Signer. The
        /// certificate itself is not checked against any trusted authority, validity period or revocation list:
        /// this says the signed elements are unchanged since that key signed them, not who holds the key.
        case signatureMatches
        /// The signature does not match: a signed Data Element changed or is gone, or the key is another one.
        case signatureMismatch
        /// The signature cannot be checked, for the reason given.
        case unverifiable(DicomDigitalSignatureUnverifiableReason)
    }

    /// The sequence tags from the top level down to the Sequence Item that holds the signature; empty at the top.
    public let path: [Int]
    /// Digital Signature UID (0400,0100).
    public let uid: String
    /// MAC Algorithm (0400,0015), as written.
    public let macAlgorithm: String
    public let status: Status
    /// The subject summary of the Certificate of Signer, when it is an X.509 certificate.
    public let signer: String?
    /// The Certificate of Signer (0400,0115), DER, for a caller that evaluates trust itself.
    public let certificate: Data?
    /// Digital Signature DateTime (0400,0105), as written.
    public let dateTime: String?
    /// Data Elements Signed (0400,0020).
    public let signedTags: [Int]

    public init(path: [Int], uid: String, macAlgorithm: String, status: Status, signer: String?, certificate: Data?,
                dateTime: String?, signedTags: [Int]) {
        self.path = path
        self.uid = uid
        self.macAlgorithm = macAlgorithm
        self.status = status
        self.signer = signer
        self.certificate = certificate
        self.dateTime = dateTime
        self.signedTags = signedTags
    }
}
