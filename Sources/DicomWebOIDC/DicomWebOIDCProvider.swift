//
//  DicomWebOIDCProvider.swift
//  DicomWebOIDC
//
//  OpenID Connect sign-in for a public client (authorization code with PKCE S256), and the access
//  tokens of the signed-in keys, renewed with their refresh tokens. It has no user interface: the
//  host opens the authorization URL in its own browser session and returns the callback here.
//
//  Thales Matheus Mendonça Santos — October 2026
//

import CryptoKit
import DicomWebClient
import Foundation
import Security

/// OpenID Connect sign-in for a public client (authorization code with PKCE S256), and the access tokens of the
/// signed-in keys, renewed with their refresh tokens. It has no user interface: the host opens the authorization URL
/// in its own browser session and returns the callback here.
///
/// - Discovery and the token endpoint must be HTTPS. Their requests use an ephemeral session without cookies or cache
///   that refuses redirects, unless the host passes its own session.
/// - The callback must match the redirect URI and the pending login's state (compared in constant time). The ID token
///   must verify with RS256 or ES256 against the provider's JWKS, which is fetched again once when the token names a
///   key ID it does not have, and must carry the login's nonce.
/// - Discovery documents are kept for `discoveryLifetime` seconds, then fetched again.
/// - An access token is used until 60 seconds before it expires; then, or after a 401, it is refreshed. Concurrent
///   refreshes of one key share a single token request.
/// - Signing out or in again, here or at the token store, ends a refresh of the key in flight, whose tokens are never
///   stored: its callers get the tokens of the new sign-in, or `signInRequired`.
/// - A refresh token the provider refuses with `invalid_grant` is deleted with its access token, and the callers get
///   `signInRequired`. Any other failed refresh keeps the tokens for a later attempt; one the provider answers with
///   408, 429 or 5xx throws `providerUnavailable`.
/// - Use one provider for a key: two that share a token store each refresh it, and the one whose refresh token the
///   identity provider no longer accepts signs the key out.
public actor DicomWebOIDCProvider {
    private struct PendingLogin: Sendable {
        let key: String
        let configuration: DicomWebOIDCConfiguration
        let metadata: DicomWebOIDCProviderMetadata
        let state: String
        let nonce: String
        let codeVerifier: String
    }

    private struct TokenResponse: Decodable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let tokenType: String
        /// Only recommended (RFC 6749): nil when the provider does not say how long the access token lasts.
        let expiresIn: TimeInterval?
        let idToken: String?

        var lifetime: TimeInterval { expiresIn ?? DicomWebOIDCProvider.defaultTokenLifetime }

        private enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case tokenType = "token_type"
            case expiresIn = "expires_in"
            case idToken = "id_token"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            accessToken = try container.decode(String.self, forKey: .accessToken)
            refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
            tokenType = try container.decode(String.self, forKey: .tokenType)
            idToken = try container.decodeIfPresent(String.self, forKey: .idToken)
            // Azure AD B2C, among others, writes the number as a string.
            if let text = try? container.decode(String.self, forKey: .expiresIn), let seconds = TimeInterval(text),
               seconds.isFinite {
                expiresIn = seconds
            } else {
                expiresIn = try container.decodeIfPresent(TimeInterval.self, forKey: .expiresIn)
            }
        }
    }

    /// The error body of a token endpoint (RFC 6749 section 5.2).
    private struct TokenErrorResponse: Decodable {
        let error: String
    }

    private struct CachedMetadata: Sendable {
        let metadata: DicomWebOIDCProviderMetadata
        let expiresAt: Date
    }

    private static let maximumResponseBytes = 1_048_576
    private static let refreshLeeway: TimeInterval = 60
    /// How long an access token is used when the provider does not say, in seconds. A 401 renews it sooner.
    private static let defaultTokenLifetime: TimeInterval = 300

    private let tokenStore: any DicomWebOIDCTokenStore
    private let session: URLSession
    private let redirectBlocker: DicomWebOIDCRedirectBlocker?
    private let discoveryLifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var metadataByIssuer: [String: CachedMetadata] = [:]
    private var jwksByURL: [URL: Data] = [:]
    private var pendingLogins: [UUID: PendingLogin] = [:]
    private var refreshTasksByKey: [String: Task<DicomWebOIDCTokenSet, any Error>] = [:]

    /// - Parameters:
    ///   - tokenStore: where tokens are kept, one set per key.
    ///   - session: the session for discovery, JWKS and token requests; nil makes an ephemeral one that keeps no
    ///     cookies or cache and refuses redirects.
    ///   - discoveryLifetime: how long a discovery document is used before it is fetched again, in seconds.
    public init(tokenStore: any DicomWebOIDCTokenStore, session: URLSession? = nil,
                discoveryLifetime: TimeInterval = 3_600, now: @escaping @Sendable () -> Date = { Date() }) {
        self.tokenStore = tokenStore
        self.discoveryLifetime = max(0, discoveryLifetime)
        self.now = now
        if let session {
            self.session = session
            redirectBlocker = nil
        } else {
            let blocker = DicomWebOIDCRedirectBlocker()
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 30
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration, delegate: blocker, delegateQueue: nil)
            redirectBlocker = blocker
        }
    }

    /// Starts a sign-in for `key`: discovers the provider and returns the authorization URL, with PKCE S256, state
    /// and nonce, for the host's browser session.
    public func beginLogin(key: String, configuration: DicomWebOIDCConfiguration) async throws
        -> DicomWebOIDCLoginRequest {
        let configuration = try configuration.validated()
        let metadata = try await discover(configuration: configuration)
        let state = try randomURLToken(byteCount: 32)
        let nonce = try randomURLToken(byteCount: 32)
        let verifier = try randomURLToken(byteCount: 64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).dicomWebBase64URLEncodedString()

        var components = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false)
        let controlledParameters: Set<String> = [
            "response_type", "client_id", "redirect_uri", "scope", "state", "nonce",
            "code_challenge", "code_challenge_method", "audience"
        ]
        var items = (components?.queryItems ?? []).filter { !controlledParameters.contains($0.name) }
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "scope", value: configuration.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        if let audience = configuration.audience {
            items.append(URLQueryItem(name: "audience", value: audience))
        }
        components?.queryItems = items
        guard let authorizationURL = components?.url, let callbackScheme = configuration.callbackScheme else {
            throw DicomWebOIDCError.invalidConfiguration
        }

        let id = UUID()
        pendingLogins[id] = PendingLogin(key: key, configuration: configuration, metadata: metadata, state: state,
                                         nonce: nonce, codeVerifier: verifier)
        return DicomWebOIDCLoginRequest(id: id, authorizationURL: authorizationURL, callbackScheme: callbackScheme)
    }

    /// Ends the sign-in `id` with the browser's callback: checks it, exchanges the code, verifies the ID token and
    /// stores the tokens under the login's key.
    public func completeLogin(id: UUID, callbackURL: URL) async throws {
        guard let pending = pendingLogins.removeValue(forKey: id) else {
            throw DicomWebOIDCError.invalidCallback
        }
        guard callbackMatches(callbackURL, redirectURI: pending.configuration.redirectURI),
              callbackURL.fragment == nil,
              let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw DicomWebOIDCError.invalidCallback
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard values[item.name] == nil else { throw DicomWebOIDCError.invalidCallback }
            values[item.name] = item.value ?? ""
        }
        if let providerError = values["error"], !providerError.isEmpty {
            throw DicomWebOIDCError.providerRejectedLogin(code: sanitizedProviderCode(providerError))
        }
        guard let state = values["state"], Data.dicomWebConstantTimeEqual(state, pending.state),
              let code = values["code"], !code.isEmpty else {
            throw DicomWebOIDCError.invalidCallback
        }

        let response = try await requestTokens(endpoint: pending.metadata.tokenEndpoint, form: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": pending.configuration.redirectURI,
            "client_id": pending.configuration.clientID,
            "code_verifier": pending.codeVerifier
        ], failure: .tokenExchangeFailed, invalidGrant: .tokenExchangeFailed)
        guard response.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame, !response.accessToken.isEmpty,
              response.lifetime > 0, let idToken = response.idToken else {
            throw DicomWebOIDCError.tokenExchangeFailed
        }
        try await verify(idToken: idToken, accessToken: response.accessToken, pending: pending)
        let tokens = DicomWebOIDCTokenSet(accessToken: response.accessToken, refreshToken: response.refreshToken,
                                          tokenType: response.tokenType,
                                          expiresAt: now().addingTimeInterval(response.lifetime),
                                          configuration: pending.configuration)
        // A sign-in the caller cancelled after its last response arrived leaves no tokens.
        try Task.checkCancellation()
        // Stored first: when the store fails, the refresh goes on for the tokens still there. Nothing else runs on the
        // actor between the two.
        try tokenStore.store(tokens, forKey: pending.key)
        refreshTasksByKey.removeValue(forKey: pending.key)?.cancel()
    }

    /// Forgets the sign-in `id`.
    public func cancelLogin(id: UUID) {
        pendingLogins[id] = nil
    }

    /// Whether `key` has tokens issued for `configuration`.
    public func hasTokens(key: String, configuration: DicomWebOIDCConfiguration) -> Bool {
        guard let configuration = try? configuration.validated(),
              let tokens = try? tokenStore.tokens(forKey: key) else {
            return false
        }
        return tokens.matches(configuration)
    }

    /// Stops any refresh of `key` and deletes its tokens.
    public func signOut(key: String) throws {
        // Deleted first: when the store fails, the refresh goes on for the tokens still there.
        try tokenStore.deleteTokens(forKey: key)
        refreshTasksByKey.removeValue(forKey: key)?.cancel()
    }

    /// The access token of `key`, refreshed first when it expires within 60 seconds. Throws `signInRequired` when
    /// there are no tokens for `configuration`, they expired without a refresh token, or the provider refused it.
    public func accessToken(key: String, configuration: DicomWebOIDCConfiguration) async throws -> String {
        let configuration = try configuration.validated()
        let stored = try storedTokens(key: key, configuration: configuration)
        if stored.isUsable(for: configuration, now: now(), refreshLeeway: Self.refreshLeeway) {
            return stored.accessToken
        }
        return try await refresh(key: key, configuration: configuration, stored: stored).accessToken
    }

    /// Called after the server refused `rejectedAccessToken` with 401. Returns true when a different token is ready:
    /// one another request already obtained, or one refreshed now even though the rejected token had not expired.
    /// Returns false when there is nothing to renew with (no refresh token).
    public func renewAccessToken(key: String, configuration: DicomWebOIDCConfiguration,
                                 rejectedAccessToken: String?) async throws -> Bool {
        let configuration = try configuration.validated()
        let stored = try storedTokens(key: key, configuration: configuration)
        if refreshTasksByKey[key] == nil, let rejectedAccessToken,
           !Data.dicomWebConstantTimeEqual(stored.accessToken, rejectedAccessToken),
           stored.isUsable(for: configuration, now: now(), refreshLeeway: Self.refreshLeeway) {
            return true
        }
        guard refreshTasksByKey[key] != nil || stored.refreshToken?.isEmpty == false else { return false }
        _ = try await refresh(key: key, configuration: configuration, stored: stored)
        return true
    }

    /// The per-request provider of `key` for a `DicomWebClient`: it sends the current access token and renews it once
    /// after a 401.
    public nonisolated func authorization(key: String, configuration: DicomWebOIDCConfiguration)
        -> DicomWebOIDCAuthorization {
        DicomWebOIDCAuthorization(provider: self, key: key, configuration: configuration)
    }

    private func storedTokens(key: String, configuration: DicomWebOIDCConfiguration) throws -> DicomWebOIDCTokenSet {
        guard let stored = try tokenStore.tokens(forKey: key), stored.matches(configuration) else {
            throw DicomWebOIDCError.signInRequired
        }
        return stored
    }

    /// Joins the refresh of `key` in flight, or starts one with the stored refresh token.
    private func refresh(key: String, configuration: DicomWebOIDCConfiguration,
                         stored: DicomWebOIDCTokenSet) async throws -> DicomWebOIDCTokenSet {
        if let refreshTask = refreshTasksByKey[key] {
            return try await tokens(from: refreshTask, key: key, configuration: configuration)
        }
        guard let refreshToken = stored.refreshToken, !refreshToken.isEmpty else {
            throw DicomWebOIDCError.signInRequired
        }
        let refreshTask = Task { [self] in
            try await refreshTokenSet(refreshToken: refreshToken, configuration: configuration, key: key)
        }
        refreshTasksByKey[key] = refreshTask
        // After a sign-out or a new sign-in the entry may be a newer refresh.
        defer { if refreshTasksByKey[key] == refreshTask { refreshTasksByKey[key] = nil } }
        return try await tokens(from: refreshTask, key: key, configuration: configuration)
    }

    /// The tokens `refreshTask` obtains. When a sign-out or a new sign-in ended it, those now stored for `key`.
    private func tokens(from refreshTask: Task<DicomWebOIDCTokenSet, any Error>, key: String,
                        configuration: DicomWebOIDCConfiguration) async throws -> DicomWebOIDCTokenSet {
        do {
            return try await refreshTask.value
        } catch where refreshTask.isCancelled {
            return try storedTokens(key: key, configuration: configuration)
        }
    }

    private func refreshTokenSet(refreshToken: String, configuration: DicomWebOIDCConfiguration,
                                 key: String) async throws -> DicomWebOIDCTokenSet {
        let metadata = try await discover(configuration: configuration, renewing: true)
        let response: TokenResponse
        do {
            response = try await requestTokens(endpoint: metadata.tokenEndpoint, form: [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": configuration.clientID,
                "scope": configuration.scopes
            ], failure: .tokenRenewalFailed, invalidGrant: .signInRequired, renewing: true)
        } catch DicomWebOIDCError.signInRequired {
            try Task.checkCancellation()
            // Tokens stored since the request left belong to a newer sign-in, which the refusal says nothing about.
            guard try tokenStore.tokens(forKey: key)?.refreshToken == refreshToken else {
                return try storedTokens(key: key, configuration: configuration)
            }
            // The user has to sign in again whether or not the store can delete them.
            try? tokenStore.deleteTokens(forKey: key)
            throw DicomWebOIDCError.signInRequired
        }
        guard response.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame, !response.accessToken.isEmpty,
              response.lifetime > 0 else {
            throw DicomWebOIDCError.tokenRenewalFailed
        }
        let refreshed = DicomWebOIDCTokenSet(accessToken: response.accessToken,
                                             refreshToken: response.refreshToken ?? refreshToken,
                                             tokenType: response.tokenType,
                                             expiresAt: now().addingTimeInterval(response.lifetime),
                                             configuration: configuration)
        // The response may have arrived before a sign-out or a new sign-in cancelled this task. Nothing else runs on
        // the actor between this check and the store.
        try Task.checkCancellation()
        // A host that signs out at the token store, or another provider on it, does not cancel this task.
        guard try tokenStore.tokens(forKey: key)?.refreshToken == refreshToken else {
            return try storedTokens(key: key, configuration: configuration)
        }
        try tokenStore.store(refreshed, forKey: key)
        return refreshed
    }

    /// Verifies the ID token, fetching the JWKS again once when the token names a key ID the cached set lacks.
    private func verify(idToken: String, accessToken: String, pending: PendingLogin) async throws {
        var reloaded = jwksByURL[pending.metadata.jwksURI] == nil
        var jwks = try await loadJWKS(from: pending.metadata.jwksURI, reload: false)
        while true {
            do {
                try DicomWebOIDCJWTVerifier.verify(idToken: idToken, accessToken: accessToken, jwksData: jwks,
                                                   configuration: pending.configuration,
                                                   issuer: pending.metadata.issuer, nonce: pending.nonce, now: now())
                return
            } catch is DicomWebOIDCJWTVerifier.UnknownKeyID {
                guard !reloaded else { throw DicomWebOIDCError.invalidIDToken }
                reloaded = true
                jwks = try await loadJWKS(from: pending.metadata.jwksURI, reload: true)
            }
        }
    }

    /// `renewing` is true for the token renewal of a signed-in key, where a status that may pass throws
    /// `providerUnavailable`.
    private func discover(configuration: DicomWebOIDCConfiguration,
                          renewing: Bool = false) async throws -> DicomWebOIDCProviderMetadata {
        if let cached = metadataByIssuer[configuration.issuerURL], cached.expiresAt > now() {
            return cached.metadata
        }
        guard let url = URL(string: configuration.issuerURL + "/.well-known/openid-configuration") else {
            throw DicomWebOIDCError.discoveryFailed
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await responseData(for: request, error: .discoveryFailed, renewing: renewing)
        guard let metadata = try? JSONDecoder().decode(DicomWebOIDCProviderMetadata.self, from: data),
              metadata.isIssued(for: configuration),
              secureEndpoint(metadata.authorizationEndpoint),
              secureEndpoint(metadata.tokenEndpoint),
              secureEndpoint(metadata.jwksURI) else {
            throw DicomWebOIDCError.discoveryFailed
        }
        // A provider that publishes no methods is sent S256 all the same; one that ignores it still checks the state
        // and the nonce.
        if let methods = metadata.codeChallengeMethodsSupported,
           !methods.contains(where: { $0.caseInsensitiveCompare("S256") == .orderedSame }) {
            throw DicomWebOIDCError.providerDoesNotSupportPKCE
        }
        if !metadata.idTokenSigningAlgValuesSupported.isEmpty,
           metadata.idTokenSigningAlgValuesSupported.allSatisfy({ !["RS256", "ES256"].contains($0) }) {
            throw DicomWebOIDCError.discoveryFailed
        }
        metadataByIssuer[configuration.issuerURL] = CachedMetadata(
            metadata: metadata, expiresAt: now().addingTimeInterval(discoveryLifetime))
        return metadata
    }

    private func loadJWKS(from url: URL, reload: Bool) async throws -> Data {
        if !reload, let cached = jwksByURL[url] { return cached }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await responseData(for: request, error: .invalidIDToken)
        // An answer that is no key set, as a gateway's page, is not kept: the next sign-in asks again.
        if DicomWebOIDCJWTVerifier.isKeySet(data) { jwksByURL[url] = data }
        return data
    }

    /// Throws `invalidGrant` when the provider refuses the code or refresh token itself, and `failure` for any other
    /// answer without tokens, except that a renewal (`renewing`) throws `providerUnavailable` for a status that may pass.
    private func requestTokens(endpoint: URL, form: [String: String], failure: DicomWebOIDCError,
                               invalidGrant: DicomWebOIDCError,
                               renewing: Bool = false) async throws -> TokenResponse {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formURLEncoded(form)
        let (data, statusCode) = try await statusAndBody(for: request, error: failure)
        // RFC 6749 asks for 400; Auth0 answers 403.
        if [400, 401, 403].contains(statusCode),
           let refusal = try? JSONDecoder().decode(TokenErrorResponse.self, from: data),
           refusal.error == "invalid_grant" {
            throw invalidGrant
        }
        if renewing { try Self.checkAvailable(statusCode) }
        guard 200..<300 ~= statusCode,
              let response = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw failure
        }
        return response
    }

    private func responseData(for request: URLRequest, error: DicomWebOIDCError,
                              renewing: Bool = false) async throws -> Data {
        let (data, statusCode) = try await statusAndBody(for: request, error: error)
        if renewing { try Self.checkAvailable(statusCode) }
        guard 200..<300 ~= statusCode else { throw error }
        return data
    }

    /// Throws `providerUnavailable` for a status that says nothing about the settings or the tokens, and may pass.
    private static func checkAvailable(_ statusCode: Int) throws {
        guard statusCode == 408 || statusCode == 429 || 500..<600 ~= statusCode else { return }
        throw DicomWebOIDCError.providerUnavailable(statusCode: statusCode)
    }

    private func statusAndBody(for request: URLRequest,
                               error: DicomWebOIDCError) async throws -> (data: Data, statusCode: Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count <= Self.maximumResponseBytes else { throw error }
        return (data, http.statusCode)
    }

    private func callbackMatches(_ callback: URL, redirectURI: String) -> Bool {
        guard let expected = URL(string: redirectURI) else { return false }
        return callback.scheme?.caseInsensitiveCompare(expected.scheme ?? "") == .orderedSame &&
            (callback.host ?? "").caseInsensitiveCompare(expected.host ?? "") == .orderedSame &&
            callback.port == expected.port &&
            callback.path == expected.path
    }

    private func secureEndpoint(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https" && components.host?.isEmpty == false &&
            components.user == nil && components.password == nil && components.fragment == nil
    }

    private func randomURLToken(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw DicomWebOIDCError.invalidConfiguration
        }
        return Data(bytes).dicomWebBase64URLEncodedString()
    }

    private func formURLEncoded(_ values: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let body = values.keys.sorted().map { "\(encode($0))=\(encode(values[$0] ?? ""))" }.joined(separator: "&")
        return Data(body.utf8)
    }

    private func sanitizedProviderCode(_ value: String) -> String {
        let allowed = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-.")).contains($0)
        }
        return String(allowed.prefix(64))
    }
}
