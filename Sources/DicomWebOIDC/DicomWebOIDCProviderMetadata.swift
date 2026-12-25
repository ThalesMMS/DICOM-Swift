//
//  DicomWebOIDCProviderMetadata.swift
//  DicomWebOIDC
//
//  The members of an OpenID Provider discovery document the sign-in uses.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

/// The members of an OpenID Provider discovery document the sign-in uses.
struct DicomWebOIDCProviderMetadata: Decodable, Sendable {
    /// As the provider publishes it, with the trailing slash some have; its ID tokens carry the same text.
    let issuer: String
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
    let jwksURI: URL
    /// Optional (RFC 8414): Microsoft Entra ID, among others, supports PKCE and does not publish it.
    let codeChallengeMethodsSupported: [String]?
    let idTokenSigningAlgValuesSupported: [String]

    private enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case jwksURI = "jwks_uri"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
        case idTokenSigningAlgValuesSupported = "id_token_signing_alg_values_supported"
    }

    /// Whether the document is the one of `configuration`, whose validated issuer keeps no trailing slash.
    func isIssued(for configuration: DicomWebOIDCConfiguration) -> Bool {
        issuer == configuration.issuerURL || issuer == configuration.issuerURL + "/"
    }
}
