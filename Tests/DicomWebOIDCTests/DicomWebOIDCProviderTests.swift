//
//  DicomWebOIDCProviderTests.swift
//  DicomWebOIDCTests
//
//  The OIDC flow against a fake identity provider served through a URL protocol stub: discovery,
//  PKCE login, ID-token verification, shared refresh, a refresh ended by a sign-out or a new
//  sign-in, JWKS reload on a new key ID, discovery expiry, and the 401 renewal of a client.
//
//  Thales Matheus Mendonça Santos — October 2026
//

import CryptoKit
import DicomWebClient
import Foundation
import XCTest
@testable import DicomWebOIDC

/// The OIDC flow against a fake identity provider served through a URL protocol stub: discovery, PKCE login, ID-token
/// verification, shared refresh, a refresh ended by a sign-out or a new sign-in, JWKS reload on a new key ID, discovery
/// expiry, and the 401 renewal of a client.
final class DicomWebOIDCProviderTests: XCTestCase {
    override func tearDown() {
        OIDCStubURLProtocol.handler = nil
        OIDCStubURLProtocol.gate = nil
        super.tearDown()
    }

    func test_beginLogin_discoversProviderAndBuildsAuthorizationCodePKCERequest() async throws {
        OIDCStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/.well-known/openid-configuration")
            return Self.response(for: request, body: Self.discoveryDocument)
        }
        let provider = makeProvider(tokenStore: MemoryTokenStore())

        let prompt = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        let values = Self.queryValues(prompt.authorizationURL)

        XCTAssertEqual(prompt.authorizationURL.host, "login.example.com")
        XCTAssertEqual(prompt.callbackScheme, "dicomweb-test")
        XCTAssertEqual(values["response_type"], "code")
        XCTAssertEqual(values["client_id"], "public-client")
        XCTAssertEqual(values["redirect_uri"], Self.configuration.redirectURI)
        XCTAssertEqual(values["scope"], Self.configuration.scopes)
        XCTAssertEqual(values["code_challenge_method"], "S256")
        XCTAssertEqual(values["code_challenge"]?.isEmpty, false)
        XCTAssertEqual(values["state"]?.isEmpty, false)
        XCTAssertEqual(values["nonce"]?.isEmpty, false)
        XCTAssertNil(values["client_secret"])
    }

    func test_completeLogin_rejectsDuplicateCallbackParametersBeforeTokenExchange() async throws {
        OIDCStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/.well-known/openid-configuration", "no token request")
            return Self.response(for: request, body: Self.discoveryDocument)
        }
        let provider = makeProvider(tokenStore: MemoryTokenStore())
        let prompt = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        let state = try XCTUnwrap(Self.queryValues(prompt.authorizationURL)["state"])
        let callback = try XCTUnwrap(URL(string: "dicomweb-test://oauth2/callback?state=\(state)&code=one&code=two"))

        do {
            try await provider.completeLogin(id: prompt.id, callbackURL: callback)
            XCTFail("Expected duplicate callback parameters to be rejected")
        } catch let error as DicomWebOIDCError {
            XCTAssertEqual(error, .invalidCallback)
        }
    }

    func test_accessToken_refreshesExpiredTokenOnceForConcurrentCallersAndPersistsRotation() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        let recorder = OIDCRequestRecorder()
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            if request.url?.path == "/.well-known/openid-configuration" {
                return Self.response(for: request, body: Self.discoveryDocument)
            }
            XCTAssertEqual(request.url?.path, "/oauth/token")
            let body = String(decoding: try Self.requestBody(request), as: UTF8.self)
            XCTAssertTrue(body.contains("grant_type=refresh_token"))
            XCTAssertTrue(body.contains("refresh_token=refresh-one"))
            return Self.response(for: request, body: Self.tokenResponse(access: "fresh-access", refresh: "refresh-two"))
        }
        let provider = makeProvider(tokenStore: tokenStore, now: { now })

        async let first = provider.accessToken(key: "node", configuration: Self.configuration)
        async let second = provider.accessToken(key: "node", configuration: Self.configuration)
        let tokens = try await (first, second)

        XCTAssertEqual(tokens.0, "fresh-access")
        XCTAssertEqual(tokens.1, "fresh-access")
        XCTAssertEqual(recorder.count(for: "/oauth/token"), 1)
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.refreshToken, "refresh-two")
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.expiresAt, now.addingTimeInterval(3600))
    }

    func test_signOut_duringARefresh_leavesNoTokensAndTheNextSignInWorks() async throws {
        let now = Date()
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now)
        let gate = TokenGate(holding: 1)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let queries = (0..<2).map { _ in
            Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        }
        try await gate.waitForRequests(1)

        try await provider.signOut(key: "node")
        gate.open()

        for query in queries {
            do {
                _ = try await query.value
                XCTFail("a refresh went on after the sign-out")
            } catch let error as DicomWebOIDCError {
                XCTAssertEqual(error, .signInRequired)
            }
        }
        XCTAssertNil(try tokenStore.tokens(forKey: "node"))
        try await signIn(provider, nonce: nonce)
        let token = try await provider.accessToken(key: "node", configuration: Self.configuration)
        XCTAssertEqual(token, "login-access")
        XCTAssertEqual(gate.requestCount, 2, "one shared refresh and the login")
    }

    /// The refresh response is in, but the provider runs the sign-out before the rest of the refresh (issue #3772).
    func test_signOut_afterTheRefreshResponseArrived_leavesNoTokens() async throws {
        let now = Date()
        try serveIdentityProvider(nonce: LockedString(), now: now)
        for round in 0..<5 {
            let tokenStore = MemoryTokenStore()
            try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                                 forKey: "node")
            let gate = TokenGate(holding: 1)
            OIDCStubURLProtocol.gate = gate
            let provider = makeProvider(tokenStore: tokenStore, now: { now })
            let query = Task.detached(priority: .utility) {
                try await provider.accessToken(key: "node", configuration: Self.configuration)
            }
            try await gate.waitForRequests(1)

            let release = await occupy(provider, tokenStore: tokenStore)
            gate.open()
            try await Task.sleep(for: .milliseconds(50))
            let signOut = Task.detached(priority: .high) { try await provider.signOut(key: "node") }
            try await Task.sleep(for: .milliseconds(20))
            release.signal()
            try await signOut.value
            _ = try? await query.value

            XCTAssertNil(try tokenStore.tokens(forKey: "node"), "round \(round)")
            let signedIn = await provider.hasTokens(key: "node", configuration: Self.configuration)
            XCTAssertFalse(signedIn, "round \(round)")
        }
    }

    func test_completeLogin_duringARefresh_keepsTheTokensOfTheNewLogin() async throws {
        let now = Date()
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now)
        let gate = TokenGate(holding: 1)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let query = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        try await gate.waitForRequests(1)

        try await signIn(provider, nonce: nonce)
        gate.open()

        let token = try await query.value
        XCTAssertEqual(token, "login-access", "the waiting query goes on with the new login")
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "login-access")
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.refreshToken, "login-refresh")
    }

    /// The old refresh ends after a newer one of the same key started (issue #3772).
    func test_anEndedRefresh_leavesANewerOneOfTheSameKeyShared() async throws {
        let now = Date()
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        try serveIdentityProvider(nonce: LockedString(), now: now)
        let gate = TokenGate(holding: 2)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let old = Task.detached(priority: .utility) {
            try await provider.accessToken(key: "node", configuration: Self.configuration)
        }
        try await gate.waitForRequests(1)

        // Tokens of another sign-in take the place of the deleted ones, and the next query refreshes them before the
        // old refresh, whose request the sign-out cancelled, has ended.
        tokenStore.replacement = Self.tokens(access: "expired-again", refresh: "refresh-two", expiresAt: now - 1)
        let newer = Task.detached(priority: .high) {
            try await provider.signOut(key: "node")
            return try await provider.accessToken(key: "node", configuration: Self.configuration)
        }
        try await gate.waitForRequests(2)
        _ = try? await old.value

        let joined = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        try await Task.sleep(for: .milliseconds(100))
        gate.open()
        let tokens = try await (newer.value, joined.value)
        XCTAssertEqual(tokens.0, "fresh-access")
        XCTAssertEqual(tokens.1, "fresh-access")
        XCTAssertEqual(gate.requestCount, 2, "one token request per refresh")
    }

    func test_completeLogin_cancelledAfterItsLastResponse_leavesNoTokens() async throws {
        let now = Date()
        let tokenStore = MemoryTokenStore()
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now)
        let cancelling = LockedString()
        // The provider reads the clock once the ID token's keys are in, with no request left to make.
        let provider = makeProvider(tokenStore: tokenStore, now: {
            if !cancelling.value.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
            return now
        })
        let prompt = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        let callback = try Self.callback(for: prompt, nonce: nonce)
        cancelling.value = "yes"
        let login = Task { try await provider.completeLogin(id: prompt.id, callbackURL: callback) }

        do {
            try await login.value
            XCTFail("a cancelled sign-in completed")
        } catch is CancellationError {}
        XCTAssertNil(try tokenStore.tokens(forKey: "node"))
    }

    func test_jwtVerifier_acceptsSignedES256IDTokenWithNonceAndAccessTokenHash() throws {
        let key = P256.Signing.PrivateKey()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let idToken = try Self.idToken(key: key, keyID: "test-key", nonce: "expected-nonce",
                                       accessToken: "access-token", now: now)

        XCTAssertNoThrow(try DicomWebOIDCJWTVerifier.verify(
            idToken: idToken, accessToken: "access-token", jwksData: try Self.jwks([("test-key", key)]),
            configuration: Self.configuration, issuer: Self.configuration.issuerURL, nonce: "expected-nonce", now: now))
        XCTAssertThrowsError(try DicomWebOIDCJWTVerifier.verify(
            idToken: idToken, accessToken: "access-token", jwksData: try Self.jwks([("test-key", key)]),
            configuration: Self.configuration, issuer: Self.configuration.issuerURL, nonce: "other-nonce", now: now))
    }

    /// Some providers publish their issuer with a trailing slash, and the settings never keep one.
    func test_login_acceptsTheIssuerAsPublishedWithOrWithoutATrailingSlash() async throws {
        for published in ["https://login.example.com", "https://login.example.com/"] {
            for typed in ["https://login.example.com", "https://login.example.com/"] {
                let now = Date()
                let tokenStore = MemoryTokenStore()
                let nonce = LockedString()
                try serveIdentityProvider(nonce: nonce, now: now, publishedIssuer: published)
                let provider = makeProvider(tokenStore: tokenStore, now: { now })
                let configuration = Self.makeConfiguration(issuer: typed)

                try await signIn(provider, nonce: nonce, configuration: configuration)

                // The stored settings keep their form, so tokens stored before are still those of the node.
                XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.configuration, Self.configuration)
                let signedIn = await provider.hasTokens(key: "node", configuration: configuration)
                XCTAssertTrue(signedIn, "\(published), \(typed)")
            }
        }
    }

    /// RFC 8414 makes the PKCE methods optional: Microsoft Entra ID, among others, leaves them out.
    func test_login_withoutPublishedPKCEMethodsNorTokenLifetime_usesS256AndTheDefaultLifetime() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now, pkceMethods: nil, expiresIn: nil)
        let provider = makeProvider(tokenStore: tokenStore, now: { now })

        let prompt = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        let values = Self.queryValues(prompt.authorizationURL)
        XCTAssertEqual(values["code_challenge_method"], "S256")
        XCTAssertEqual(values["code_challenge"]?.isEmpty, false)
        try await provider.completeLogin(id: prompt.id, callbackURL: Self.callback(for: prompt, nonce: nonce))

        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.expiresAt, now.addingTimeInterval(300))
        let token = try await provider.accessToken(key: "node", configuration: Self.configuration)
        XCTAssertEqual(token, "login-access")
    }

    func test_beginLogin_withPublishedPKCEMethodsWithoutS256_orAnInvalidDocument_isRefused() async throws {
        for methods in [#"["plain"]"#, "[]"] {
            try serveIdentityProvider(nonce: LockedString(), now: Date(), pkceMethods: methods)
            do {
                _ = try await makeProvider(tokenStore: MemoryTokenStore())
                    .beginLogin(key: "node", configuration: Self.configuration)
                XCTFail("a provider with the methods \(methods) was accepted")
            } catch let error as DicomWebOIDCError {
                XCTAssertEqual(error, .providerDoesNotSupportPKCE, methods)
            }
        }
        for body in [Data("<html></html>".utf8), Data(#"{"issuer":"https://login.example.com"}"#.utf8)] {
            OIDCStubURLProtocol.handler = { Self.response(for: $0, body: body) }
            do {
                _ = try await makeProvider(tokenStore: MemoryTokenStore())
                    .beginLogin(key: "node", configuration: Self.configuration)
                XCTFail("an invalid discovery document was accepted")
            } catch let error as DicomWebOIDCError {
                XCTAssertEqual(error, .discoveryFailed)
            }
        }
    }

    func test_login_refusesAnotherIssuer_andAnIDTokenThatDoesNotCarryThePublishedOne() async throws {
        let now = Date()
        let nonce = LockedString()
        for published in ["https://other.example.com/", "https://login.example.com/tenant", "https://login.example.com//"] {
            try serveIdentityProvider(nonce: nonce, now: now, publishedIssuer: published)
            do {
                _ = try await makeProvider(tokenStore: MemoryTokenStore())
                    .beginLogin(key: "node", configuration: Self.configuration)
                XCTFail("the document of \(published) was accepted")
            } catch let error as DicomWebOIDCError {
                XCTAssertEqual(error, .discoveryFailed, published)
            }
        }
        for (published, claimed) in [("https://login.example.com/", "https://login.example.com"),
                                     ("https://login.example.com", "https://login.example.com/")] {
            try serveIdentityProvider(nonce: nonce, now: now, publishedIssuer: published, claimedIssuer: claimed)
            let tokenStore = MemoryTokenStore()
            do {
                try await signIn(makeProvider(tokenStore: tokenStore, now: { now }), nonce: nonce)
                XCTFail("an ID token of \(claimed) was accepted for \(published)")
            } catch let error as DicomWebOIDCError {
                XCTAssertEqual(error, .invalidIDToken)
            }
            XCTAssertNil(try tokenStore.tokens(forKey: "node"))
        }
    }

    func test_completeLogin_reloadsTheJWKSOnceWhenTheIDTokenNamesANewKeyID() async throws {
        let now = Date()
        let oldKey = P256.Signing.PrivateKey()
        let newKey = P256.Signing.PrivateKey()
        let tokenStore = MemoryTokenStore()
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let recorder = OIDCRequestRecorder()
        let nonce = LockedString()
        let signingKey = LockedString("old")
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            switch request.url?.path {
            case "/.well-known/openid-configuration":
                return Self.response(for: request, body: Self.discoveryDocument)
            case "/oauth/jwks":
                // The provider rotates its keys after the first sign-in: the second fetch lists the new key too.
                let keys = recorder.count(for: "/oauth/jwks") == 1 ? [("old", oldKey)] : [("old", oldKey), ("new", newKey)]
                return Self.response(for: request, body: try Self.jwks(keys))
            default:
                let kid = signingKey.value
                let idToken = try Self.idToken(key: kid == "old" ? oldKey : newKey, keyID: kid, nonce: nonce.value,
                                               accessToken: "access-\(kid)", now: now)
                return Self.response(for: request, body: Self.tokenResponse(access: "access-\(kid)",
                                                                            refresh: "refresh", idToken: idToken))
            }
        }

        try await signIn(provider, nonce: nonce)
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "access-old")
        signingKey.value = "new"
        try await signIn(provider, nonce: nonce)

        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "access-new")
        XCTAssertEqual(recorder.count(for: "/oauth/jwks"), 2, "the cached set is used until a key ID is unknown")
    }

    func test_completeLogin_rejectsAKeyIDStillUnknownAfterOneReload() async throws {
        let now = Date()
        let listed = P256.Signing.PrivateKey()
        let unlisted = P256.Signing.PrivateKey()
        let tokenStore = MemoryTokenStore()
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let recorder = OIDCRequestRecorder()
        let nonce = LockedString()
        let signingKey = LockedString("listed")
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            switch request.url?.path {
            case "/.well-known/openid-configuration":
                return Self.response(for: request, body: Self.discoveryDocument)
            case "/oauth/jwks":
                return Self.response(for: request, body: try Self.jwks([("listed", listed)]))
            default:
                let kid = signingKey.value
                let idToken = try Self.idToken(key: kid == "listed" ? listed : unlisted, keyID: kid,
                                               nonce: nonce.value, accessToken: "access-\(kid)", now: now)
                return Self.response(for: request, body: Self.tokenResponse(access: "access-\(kid)", refresh: nil,
                                                                            idToken: idToken))
            }
        }
        try await signIn(provider, nonce: nonce)
        signingKey.value = "unlisted"

        do {
            try await signIn(provider, nonce: nonce)
            XCTFail("an ID token signed by an unlisted key must be refused")
        } catch let error as DicomWebOIDCError {
            XCTAssertEqual(error, .invalidIDToken)
        }
        XCTAssertEqual(recorder.count(for: "/oauth/jwks"), 2, "one reload, then the token is refused")
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "access-listed")
    }

    func test_discovery_isFetchedAgainOnlyAfterItsLifetime() async throws {
        let clock = LockedDate(Date(timeIntervalSince1970: 2_000_000_000))
        let recorder = OIDCRequestRecorder()
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            return Self.response(for: request, body: Self.discoveryDocument)
        }
        let provider = makeProvider(tokenStore: MemoryTokenStore(), discoveryLifetime: 600, now: { clock.value })

        _ = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        clock.value += 599
        _ = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        XCTAssertEqual(recorder.count(for: "/.well-known/openid-configuration"), 1)
        clock.value += 2
        _ = try await provider.beginLogin(key: "node", configuration: Self.configuration)
        XCTAssertEqual(recorder.count(for: "/.well-known/openid-configuration"), 2)
    }

    func test_client401_refreshesAValidTokenAndRepeatsTheRequestOnce() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "revoked-access", refresh: "refresh-one", expiresAt: now + 3600),
                             forKey: "node")
        let recorder = OIDCRequestRecorder()
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            if request.url?.path == "/.well-known/openid-configuration" {
                return Self.response(for: request, body: Self.discoveryDocument)
            }
            return Self.response(for: request, body: Self.tokenResponse(access: "fresh-access", refresh: "refresh-two"))
        }
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let archive = BearerArchive(accepted: "Bearer fresh-access")
        let client = DicomWebClient(configuration: .init(baseURL: URL(string: "https://pacs.example/dicom-web")!),
                                    transport: archive,
                                    authorizationProvider: provider.authorization(key: "node",
                                                                                  configuration: Self.configuration))

        let page = try await client.search(parameters: .init(level: .study, includeFields: [], limit: 1))

        XCTAssertEqual(page.statusCode, 200)
        XCTAssertEqual(archive.authorizations, ["Bearer revoked-access", "Bearer fresh-access"])
        XCTAssertEqual(recorder.count(for: "/oauth/token"), 1)
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "fresh-access")
    }

    func test_client401_afterRefreshEndsWithAnAuthenticationFailure() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "revoked-access", refresh: "refresh-one", expiresAt: now + 3600),
                             forKey: "node")
        let recorder = OIDCRequestRecorder()
        OIDCStubURLProtocol.handler = { request in
            recorder.record(path: request.url?.path ?? "")
            if request.url?.path == "/.well-known/openid-configuration" {
                return Self.response(for: request, body: Self.discoveryDocument)
            }
            return Self.response(for: request, body: Self.tokenResponse(access: "fresh-access", refresh: "refresh-two"))
        }
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let archive = BearerArchive(accepted: nil)
        let client = DicomWebClient(configuration: .init(baseURL: URL(string: "https://pacs.example/dicom-web")!),
                                    transport: archive,
                                    authorizationProvider: provider.authorization(key: "node",
                                                                                  configuration: Self.configuration))

        do {
            _ = try await client.search(parameters: .init(level: .study, includeFields: [], limit: 1))
            XCTFail("a second 401 must fail")
        } catch {
            XCTAssertEqual(DicomWebConnectionFailure(classifying: error).kind, .authentication)
        }
        XCTAssertEqual(archive.authorizations, ["Bearer revoked-access", "Bearer fresh-access"])
        XCTAssertEqual(recorder.count(for: "/oauth/token"), 1)
    }

    func test_refreshRefusedWithInvalidGrant_deletesTheTokensAndAsksForSignIn() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for status in [400, 401, 403] {
            let tokenStore = MemoryTokenStore()
            try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                                 forKey: "node")
            serveTokenAnswer(status: status, body: #"{"error":"invalid_grant","error_description":"expired"}"#)
            let provider = makeProvider(tokenStore: tokenStore, now: { now })

            await assertAccessToken(of: provider, throws: .signInRequired)

            XCTAssertNil(try tokenStore.tokens(forKey: "node"), "status \(status)")
            let signedIn = await provider.hasTokens(key: "node", configuration: Self.configuration)
            XCTAssertFalse(signedIn, "status \(status)")
        }
    }

    func test_refreshFailedForAnotherReason_keepsTheTokens() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        let stored = Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1)
        try tokenStore.store(stored, forKey: "node")
        for (status, body) in [(400, #"{"error":"invalid_client"}"#),
                               (400, "<html></html>"), (404, ""), (200, "{}")] {
            serveTokenAnswer(status: status, body: body)
            await assertAccessToken(of: makeProvider(tokenStore: tokenStore, now: { now }), throws: .tokenRenewalFailed)
            XCTAssertEqual(try tokenStore.tokens(forKey: "node"), stored, "\(status) \(body)")
        }

        OIDCStubURLProtocol.handler = { request in
            guard request.url?.path == "/oauth/token" else {
                return Self.response(for: request, body: Self.discoveryDocument)
            }
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await makeProvider(tokenStore: tokenStore, now: { now })
                .accessToken(key: "node", configuration: Self.configuration)
            XCTFail("a refresh without a network succeeded")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(try tokenStore.tokens(forKey: "node"), stored)
    }

    /// A busy or failing provider says nothing about the settings or the refresh token.
    func test_refreshAnsweredWithAStatusThatMayPass_throwsProviderUnavailableAndTheNextOneRenews() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let stored = Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1)
        let renewed = #"{"access_token":"fresh-access","token_type":"Bearer","expires_in":600}"#
        for status in [408, 429, 500, 503] {
            for failingPath in ["/oauth/token", "/.well-known/openid-configuration"] {
                let tokenStore = MemoryTokenStore()
                try tokenStore.store(stored, forKey: "node")
                let provider = makeProvider(tokenStore: tokenStore, now: { now })
                OIDCStubURLProtocol.handler = { request in
                    guard request.url?.path == failingPath else {
                        return Self.response(for: request, body: Self.discoveryDocument)
                    }
                    return Self.response(for: request, status: status, body: Data(#"{"error":"invalid_grant"}"#.utf8))
                }

                await assertAccessToken(of: provider, throws: .providerUnavailable(statusCode: status))
                XCTAssertEqual(try tokenStore.tokens(forKey: "node"), stored, "\(status) \(failingPath)")

                serveTokenAnswer(status: 200, body: renewed)
                let token = try await provider.accessToken(key: "node", configuration: Self.configuration)
                XCTAssertEqual(token, "fresh-access", "\(status) \(failingPath)")
            }
        }
    }

    /// Another process or provider signed the key in while the refused refresh was on its way.
    func test_refreshRefusedAfterTheStoredTokensChanged_keepsTheNewerOnes() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        let newer = Self.tokens(access: "newer-access", refresh: "refresh-two", expiresAt: now + 3600)
        serveTokenAnswer(status: 400, body: #"{"error":"invalid_grant"}"#)
        let gate = TokenGate(holding: 1)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let query = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        try await gate.waitForRequests(1)

        try tokenStore.store(newer, forKey: "node")
        gate.open()

        let token = try await query.value
        XCTAssertEqual(token, "newer-access")
        XCTAssertEqual(try tokenStore.tokens(forKey: "node"), newer)
    }

    /// The host signs out, or another provider signs in, at the token store, and the refresh is then answered.
    func test_refreshAnsweredAfterTheStoredTokensChanged_doesNotStoreItsOwn() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let newer = Self.tokens(access: "newer-access", refresh: "refresh-two", expiresAt: now + 3600)
        for replacement in [nil, newer] {
            let tokenStore = MemoryTokenStore()
            try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                                 forKey: "node")
            serveTokenAnswer(status: 200, body: #"{"access_token":"fresh-access","token_type":"Bearer","expires_in":600}"#)
            let gate = TokenGate(holding: 1)
            OIDCStubURLProtocol.gate = gate
            let provider = makeProvider(tokenStore: tokenStore, now: { now })
            let query = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
            try await gate.waitForRequests(1)

            try tokenStore.deleteTokens(forKey: "node")
            if let replacement { try tokenStore.store(replacement, forKey: "node") }
            gate.open()

            switch await query.result {
            case .success(let token): XCTAssertEqual(token, replacement?.accessToken)
            case .failure(let error):
                XCTAssertNil(replacement)
                XCTAssertEqual(error as? DicomWebOIDCError, .signInRequired)
            }
            XCTAssertEqual(try tokenStore.tokens(forKey: "node"), replacement)
        }
    }

    func test_refreshRefusedWhenTheTokensCannotBeDeleted_asksForSignIn() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        tokenStore.failsWrites = true
        serveTokenAnswer(status: 400, body: #"{"error":"invalid_grant"}"#)

        await assertAccessToken(of: makeProvider(tokenStore: tokenStore, now: { now }), throws: .signInRequired)
    }

    /// The Keychain refuses the tokens of a sign-in while a refresh is on its way.
    func test_completeLogin_whoseTokensCannotBeStored_leavesTheRefreshGoing() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now)
        let gate = TokenGate(holding: 1)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let query = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        try await gate.waitForRequests(1)

        tokenStore.failsWrites = true
        do {
            try await signIn(provider, nonce: nonce)
            XCTFail("a sign-in whose tokens were not stored succeeded")
        } catch { XCTAssertTrue(error is MemoryTokenStore.WriteRefused, "\(error)") }
        tokenStore.failsWrites = false
        gate.open()

        let token = try await query.value
        XCTAssertEqual(token, "fresh-access")
    }

    func test_tokenLifetimeWrittenAsAString_isRead() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for (lifetime, seconds) in [(#""3600""#, 3600.0), ("3600", 3600), ("null", 300)] {
            let tokenStore = MemoryTokenStore()
            try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                                 forKey: "node")
            serveTokenAnswer(status: 200, body: #"{"access_token":"fresh-access","token_type":"Bearer","expires_in":\#(lifetime)}"#)
            _ = try await makeProvider(tokenStore: tokenStore, now: { now })
                .accessToken(key: "node", configuration: Self.configuration)
            XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.expiresAt, now.addingTimeInterval(seconds), lifetime)
        }
        for lifetime in ["soon", "inf", "-5"] {
            serveTokenAnswer(status: 200, body: #"{"access_token":"a","token_type":"Bearer","expires_in":"\#(lifetime)"}"#)
            let tokenStore = MemoryTokenStore()
            try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                                 forKey: "node")
            await assertAccessToken(of: makeProvider(tokenStore: tokenStore, now: { now }), throws: .tokenRenewalFailed)
        }
    }

    /// The Keychain refuses to delete the tokens while a refresh is on its way.
    func test_signOut_whoseTokensCannotBeDeleted_leavesTheRefreshGoing() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let tokenStore = MemoryTokenStore()
        try tokenStore.store(Self.tokens(access: "expired-access", refresh: "refresh-one", expiresAt: now - 1),
                             forKey: "node")
        serveTokenAnswer(status: 200, body: #"{"access_token":"fresh-access","token_type":"Bearer","expires_in":600}"#)
        let gate = TokenGate(holding: 1)
        OIDCStubURLProtocol.gate = gate
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        let query = Task { try await provider.accessToken(key: "node", configuration: Self.configuration) }
        try await gate.waitForRequests(1)

        tokenStore.failsWrites = true
        do {
            try await provider.signOut(key: "node")
            XCTFail("a sign-out whose tokens were not deleted succeeded")
        } catch { XCTAssertTrue(error is MemoryTokenStore.WriteRefused, "\(error)") }
        tokenStore.failsWrites = false
        gate.open()

        let token = try await query.value
        XCTAssertEqual(token, "fresh-access")
    }

    func test_completeLogin_afterAnAnswerThatIsNoKeySet_fetchesTheKeysAgain() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let nonce = LockedString()
        try serveIdentityProvider(nonce: nonce, now: now)
        let working = try XCTUnwrap(OIDCStubURLProtocol.handler)
        OIDCStubURLProtocol.handler = { request in
            guard request.url?.path == "/oauth/jwks" else { return try working(request) }
            return Self.response(for: request, body: Data("<html>maintenance</html>".utf8))
        }
        let tokenStore = MemoryTokenStore()
        let provider = makeProvider(tokenStore: tokenStore, now: { now })
        do {
            try await signIn(provider, nonce: nonce)
            XCTFail("a sign-in without keys succeeded")
        } catch { XCTAssertEqual(error as? DicomWebOIDCError, .invalidIDToken) }

        OIDCStubURLProtocol.handler = working
        try await signIn(provider, nonce: nonce)
        XCTAssertEqual(try tokenStore.tokens(forKey: "node")?.accessToken, "login-access")
    }

    func test_completeLogin_whoseCodeIsRefused_stillReportsTheTokenExchange() async throws {
        let tokenStore = MemoryTokenStore()
        serveTokenAnswer(status: 400, body: #"{"error":"invalid_grant"}"#)
        do {
            try await signIn(makeProvider(tokenStore: tokenStore), nonce: LockedString())
            XCTFail("a refused code signed the key in")
        } catch let error as DicomWebOIDCError {
            XCTAssertEqual(error, .tokenExchangeFailed)
        }
        XCTAssertNil(try tokenStore.tokens(forKey: "node"))
    }

    // MARK: - Fake identity provider

    /// Answers discovery, and every token request with `status` and `body`.
    private func serveTokenAnswer(status: Int, body: String) {
        OIDCStubURLProtocol.handler = { request in
            guard request.url?.path == "/oauth/token" else {
                return Self.response(for: request, body: Self.discoveryDocument)
            }
            return Self.response(for: request, status: status, body: Data(body.utf8))
        }
    }

    private func assertAccessToken(of provider: DicomWebOIDCProvider, throws expected: DicomWebOIDCError,
                                   file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await provider.accessToken(key: "node", configuration: Self.configuration)
            XCTFail("a refused refresh gave a token", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DicomWebOIDCError, expected, file: file, line: line)
        }
    }

    private func signIn(_ provider: DicomWebOIDCProvider, nonce: LockedString,
                        configuration: DicomWebOIDCConfiguration = DicomWebOIDCProviderTests.configuration) async throws {
        let prompt = try await provider.beginLogin(key: "node", configuration: configuration)
        try await provider.completeLogin(id: prompt.id, callbackURL: Self.callback(for: prompt, nonce: nonce))
    }

    /// The browser's answer to `prompt`; its nonce goes to `nonce`, for the ID token.
    private static func callback(for prompt: DicomWebOIDCLoginRequest, nonce: LockedString) throws -> URL {
        let values = queryValues(prompt.authorizationURL)
        nonce.value = try XCTUnwrap(values["nonce"])
        let state = try XCTUnwrap(values["state"])
        return try XCTUnwrap(URL(string: "dicomweb-test://oauth2/callback?state=\(state)&code=synthetic-code"))
    }

    /// Answers a login with "login-access" and "login-refresh", and a refresh with "fresh-access" and "fresh-refresh".
    /// The ID token claims `claimedIssuer`, or the published issuer when nil.
    private func serveIdentityProvider(nonce: LockedString, now: Date,
                                       publishedIssuer: String = DicomWebOIDCProviderTests.configuration.issuerURL,
                                       claimedIssuer: String? = nil, pkceMethods: String? = #"["S256"]"#,
                                       expiresIn: Int? = 3600) throws {
        let key = P256.Signing.PrivateKey()
        let jwks = try Self.jwks([("key", key)])
        let discoveryDocument = Self.makeDiscoveryDocument(issuer: publishedIssuer, pkceMethods: pkceMethods)
        OIDCStubURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/openid-configuration":
                return Self.response(for: request, body: discoveryDocument)
            case "/oauth/jwks":
                return Self.response(for: request, body: jwks)
            default:
                if String(decoding: try Self.requestBody(request), as: UTF8.self).contains("grant_type=refresh_token") {
                    return Self.response(for: request, body: Self.tokenResponse(access: "fresh-access",
                                                                                refresh: "fresh-refresh"))
                }
                let idToken = try Self.idToken(key: key, keyID: "key", nonce: nonce.value, accessToken: "login-access",
                                               now: now, issuer: claimedIssuer ?? publishedIssuer)
                return Self.response(for: request, body: Self.tokenResponse(access: "login-access",
                                                                            refresh: "login-refresh", idToken: idToken,
                                                                            expiresIn: expiresIn))
            }
        }
    }

    /// Keeps `provider` busy with one token read, as a slow Keychain does, until the returned semaphore is signalled.
    private func occupy(_ provider: DicomWebOIDCProvider, tokenStore: MemoryTokenStore) async -> DispatchSemaphore {
        let reading = expectation(description: "the provider reads the tokens")
        let release = DispatchSemaphore(value: 0)
        tokenStore.duringNextRead = {
            reading.fulfill()
            release.wait()
        }
        Task.detached { await provider.hasTokens(key: "node", configuration: Self.configuration) }
        await fulfillment(of: [reading], timeout: 10)
        return release
    }

    private func makeProvider(tokenStore: any DicomWebOIDCTokenStore, discoveryLifetime: TimeInterval = 3_600,
                              now: @escaping @Sendable () -> Date = { Date() }) -> DicomWebOIDCProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OIDCStubURLProtocol.self]
        return DicomWebOIDCProvider(tokenStore: tokenStore, session: URLSession(configuration: configuration),
                                    discoveryLifetime: discoveryLifetime, now: now)
    }

    private static let configuration = makeConfiguration(issuer: "https://login.example.com")

    private static func makeConfiguration(issuer: String) -> DicomWebOIDCConfiguration {
        DicomWebOIDCConfiguration(issuerURL: issuer, clientID: "public-client", scopes: "openid profile offline_access",
                                  redirectURI: "dicomweb-test://oauth2/callback")
    }

    private static let discoveryDocument = makeDiscoveryDocument(issuer: configuration.issuerURL)

    /// `pkceMethods` is the JSON of `code_challenge_methods_supported`, or nil to leave it out.
    private static func makeDiscoveryDocument(issuer: String, pkceMethods: String? = #"["S256"]"#) -> Data {
        let pkce = pkceMethods.map { #""code_challenge_methods_supported":\#($0),"# } ?? ""
        return Data(#"{"issuer":"\#(issuer)","authorization_endpoint":"https://login.example.com/oauth/authorize","token_endpoint":"https://login.example.com/oauth/token","jwks_uri":"https://login.example.com/oauth/jwks",\#(pkce)"id_token_signing_alg_values_supported":["ES256"]}"#.utf8)
    }

    private static func tokens(access: String, refresh: String?, expiresAt: Date) -> DicomWebOIDCTokenSet {
        DicomWebOIDCTokenSet(accessToken: access, refreshToken: refresh, tokenType: "Bearer", expiresAt: expiresAt,
                             configuration: configuration)
    }

    private static func tokenResponse(access: String, refresh: String?, idToken: String? = nil,
                                      expiresIn: Int? = 3600) -> Data {
        var body: [String: Any] = ["access_token": access, "token_type": "Bearer"]
        if let expiresIn { body["expires_in"] = expiresIn }
        if let refresh { body["refresh_token"] = refresh }
        if let idToken { body["id_token"] = idToken }
        return try! JSONSerialization.data(withJSONObject: body)
    }

    private static func idToken(key: P256.Signing.PrivateKey, keyID: String, nonce: String, accessToken: String,
                                now: Date, issuer: String = DicomWebOIDCProviderTests.configuration.issuerURL) throws -> String {
        let accessDigest = Array(SHA256.hash(data: Data(accessToken.utf8)))
        let claims: [String: Any] = [
            "iss": issuer, "aud": "public-client", "sub": "user-1",
            "exp": now.timeIntervalSince1970 + 300, "iat": now.timeIntervalSince1970, "nonce": nonce,
            "at_hash": Data(accessDigest.prefix(accessDigest.count / 2)).base64URL
        ]
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"]).base64URL
        let signingInput = "\(header).\(try JSONSerialization.data(withJSONObject: claims).base64URL)"
        let signature = try key.signature(for: Data(signingInput.utf8)).rawRepresentation.base64URL
        return "\(signingInput).\(signature)"
    }

    private static func jwks(_ keys: [(String, P256.Signing.PrivateKey)]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["keys": keys.map { keyID, key -> [String: String] in
            let point = key.publicKey.x963Representation
            return ["kty": "EC", "kid": keyID, "use": "sig", "alg": "ES256", "crv": "P-256",
                    "x": Data(point[1..<33]).base64URL, "y": Data(point[33..<65]).base64URL]
        }])
    }

    private static func queryValues(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private static func response(for request: URLRequest, status: Int = 200, body: Data) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                         headerFields: ["Content-Type": "application/json"])!, body)
    }

    private static func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            body.append(buffer, count: count)
        }
        return body
    }
}

private final class OIDCStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    /// Counts the token requests, and may hold their answers back, when set.
    nonisolated(unsafe) static var gate: TokenGate?
    private var isStopped = false

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let gate = Self.gate, request.url?.path == "/oauth/token" else { return answer() }
        nonisolated(unsafe) let thread = Thread.current
        gate.answerTokenRequest { self.perform(#selector(self.answer), on: thread, with: nil, waitUntilDone: false) }
    }

    @objc private func answer() {
        guard !isStopped else { return }
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() { isStopped = true }
}

/// Counts the token requests and holds the answers to the first of them back until it is opened.
private final class TokenGate: @unchecked Sendable {
    private let lock = NSLock()
    private let heldCount: Int
    private var isOpen = false
    private var requests = 0
    private var held: [@Sendable () -> Void] = []

    init(holding heldCount: Int) { self.heldCount = heldCount }

    var requestCount: Int { lock.withLock { requests } }

    /// Runs `answer` now, or when the gate opens if this is one of the token requests it holds.
    func answerTokenRequest(_ answer: @escaping @Sendable () -> Void) {
        let isHeld = lock.withLock {
            requests += 1
            guard !isOpen, requests <= heldCount else { return false }
            held.append(answer)
            return true
        }
        if !isHeld { answer() }
    }

    func open() {
        let answers = lock.withLock {
            isOpen = true
            defer { held = [] }
            return held
        }
        answers.forEach { $0() }
    }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while requestCount < count {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class MemoryTokenStore: DicomWebOIDCTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokensByKey: [String: DicomWebOIDCTokenSet] = [:]
    private var nextRead: (@Sendable () -> Void)?
    private var tokensAfterDelete: DicomWebOIDCTokenSet?
    private var refusesWrites = false

    struct WriteRefused: Error {}

    /// Whether storing and deleting fail, as on a locked Keychain.
    var failsWrites: Bool {
        get { lock.withLock { refusesWrites } }
        set { lock.withLock { refusesWrites = newValue } }
    }

    /// Runs during the next read, which returns after it.
    var duringNextRead: (@Sendable () -> Void)? {
        get { lock.withLock { nextRead } }
        set { lock.withLock { nextRead = newValue } }
    }

    /// Stored as soon as a key's tokens are deleted.
    var replacement: DicomWebOIDCTokenSet? {
        get { lock.withLock { tokensAfterDelete } }
        set { lock.withLock { tokensAfterDelete = newValue } }
    }

    func tokens(forKey key: String) throws -> DicomWebOIDCTokenSet? {
        let block = lock.withLock {
            defer { nextRead = nil }
            return nextRead
        }
        block?()
        return lock.withLock { tokensByKey[key] }
    }

    func store(_ tokens: DicomWebOIDCTokenSet, forKey key: String) throws { try write { stored, _ in stored[key] = tokens } }
    func deleteTokens(forKey key: String) throws { try write { $0[key] = $1 } }

    private func write(_ change: (inout [String: DicomWebOIDCTokenSet], DicomWebOIDCTokenSet?) -> Void) throws {
        try lock.withLock {
            if refusesWrites { throw WriteRefused() }
            change(&tokensByKey, tokensAfterDelete)
        }
    }
}

/// A DICOMweb archive that answers an empty QIDO result to `accepted` and 401 to any other Authorization.
private final class BearerArchive: DicomWebHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let accepted: String?
    private var received: [String] = []

    init(accepted: String?) { self.accepted = accepted }

    var authorizations: [String] { lock.withLock { received } }

    func send(_ request: DicomWebHTTPRequest) async throws -> DicomWebHTTPResponse {
        let authorization = request.headers["Authorization"] ?? ""
        lock.withLock { received.append(authorization) }
        guard authorization == accepted else { return .init(statusCode: 401) }
        return .init(statusCode: 200, headers: ["Content-Type": "application/dicom+json"], body: Data("[]".utf8))
    }
}

private final class OIDCRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func record(path: String) { lock.withLock { counts[path, default: 0] += 1 } }
    func count(for path: String) -> Int { lock.withLock { counts[path, default: 0] } }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String
    init(_ value: String = "") { stored = value }
    var value: String {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Date
    init(_ value: Date) { stored = value }
    var value: Date {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
