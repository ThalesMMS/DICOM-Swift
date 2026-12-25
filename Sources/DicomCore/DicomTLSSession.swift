//
//  DicomTLSSession.swift
//  DicomCore
//
//  What a TLS handshake settled on a DICOM connection: the protocol version, the cipher suite and the
//  certificates the peer presented.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(Security)
import Security
#endif

/// What a TLS handshake settled on a DICOM connection (issue #3414): the protocol version, the cipher suite and the
/// certificates the peer presented. A listener reads the caller's certificate here to decide what it may do.
public struct DicomTLSSession: Equatable, Sendable {
    public enum ProtocolVersion: String, Equatable, Sendable {
        case tls10 = "TLS 1.0"
        case tls11 = "TLS 1.1"
        case tls12 = "TLS 1.2"
        case tls13 = "TLS 1.3"
    }

    public let protocolVersion: ProtocolVersion
    /// The negotiated cipher suite, as its IANA TLS Cipher Suite value (0x1301 is `TLS_AES_128_GCM_SHA256`).
    public let cipherSuite: UInt16
    /// The certificate chain the peer presented, each DER encoded, its own certificate first. Empty when the peer
    /// presented none, as a client does to a listener that does not ask for one.
    public let peerCertificates: [Data]

    public init(protocolVersion: ProtocolVersion, cipherSuite: UInt16, peerCertificates: [Data]) {
        self.protocolVersion = protocolVersion
        self.cipherSuite = cipherSuite
        self.peerCertificates = peerCertificates
    }
}

#if canImport(Network) && canImport(Security)
extension DicomTLSSession {
    /// The session of `connection`; nil when it does not use TLS or its handshake has not finished.
    init?(connection: NWConnection) {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        let security = metadata.securityProtocolMetadata
        let version: ProtocolVersion
        switch sec_protocol_metadata_get_negotiated_tls_protocol_version(security) {
        case .TLSv10: version = .tls10
        case .TLSv11: version = .tls11
        case .TLSv12: version = .tls12
        case .TLSv13: version = .tls13
        default: return nil
        }
        var certificates: [Data] = []
        _ = sec_protocol_metadata_access_peer_certificate_chain(security) { certificate in
            certificates.append(SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data)
        }
        self.init(protocolVersion: version,
                  cipherSuite: sec_protocol_metadata_get_negotiated_tls_ciphersuite(security).rawValue,
                  peerCertificates: certificates)
    }
}
#endif
