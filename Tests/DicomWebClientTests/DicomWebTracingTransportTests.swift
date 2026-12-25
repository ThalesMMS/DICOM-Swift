//
//  DicomWebTracingTransportTests.swift
//  DicomWebClientTests
//
//  Issue #3382: the trace of the client's HTTP exchanges carries method, path, status, header fields
//  and sizes, and by default no credential, no identifier and no body.
//

import DicomData
import Foundation
import XCTest
@testable import DicomWebClient

final class DicomWebTracingTransportTests: XCTestCase {
    private let secret = "Bearer synthetic-token-123456"
    private let apiKey = "synthetic-api-key-98765"
    private let searchBody = Data(#"[{"00100010":{"vr":"PN","Value":[{"Alphabetic":"SYNTHETIC^NAME"}]}}]"#.utf8)

    private func client(_ transport: some DicomWebHTTPTransport) throws -> DicomWebClient {
        DicomWebClient(configuration: .init(baseURL: try XCTUnwrap(URL(string: "https://archive.example/dicom-web")),
                                            headers: ["Authorization": secret, "X-Api-Key": apiKey]),
                       transport: transport)
    }

    private func searchResponse() -> DicomWebHTTPResponse {
        .init(statusCode: 200, headers: ["Content-Type": "application/dicom+json", "Set-Cookie": "session=synthetic-cookie",
                                         "Content-Location": "https://archive.example/dicom-web/studies/1.2.840.1",
                                         "X-Api-Key": apiKey, "Warning": "299 archive \"There are 3 additional results\""],
              body: searchBody)
    }

    private let search = DicomWebSearchParameters(level: .series, studyInstanceUID: "1.2.840.99.1",
        matches: [.init("PatientName", vr: .PN, values: ["SYNTHETIC^NAME"]), .init("PatientID", vr: .LO, values: ["ID-4711"])],
        includeFields: ["PatientID"], limit: 20, offset: 40)

    func test_search_tracesMethodPathStatusHeadersAndSizes_withoutCredentialsIdentifiersOrBody() async throws {
        let log = TraceLog()
        let transport = DicomWebTracingTransport(TraceStubTransport(response: searchResponse()), observer: log.observe)
        _ = try await client(transport).search(parameters: search)

        let records = log.records
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(Set(records.map(\.exchange)).count, 1)
        guard case let .request(method, path, query, requestHeaders, bodyByteCount) = records[0].event,
              case let .response(statusCode, responseHeaders) = records[1].event,
              case let .end(responseBodyByteCount, error) = records[2].event else { return XCTFail("\(records)") }
        XCTAssertEqual(method, "GET")
        XCTAssertEqual(path, "/dicom-web/studies/[redacted]/series")
        XCTAssertEqual(query, [.init(name: "PatientName", value: "[redacted]"), .init(name: "PatientID", value: "[redacted]"),
                               .init(name: "includefield", value: "PatientID"), .init(name: "limit", value: "20"),
                               .init(name: "offset", value: "40")])
        XCTAssertNil(bodyByteCount)
        XCTAssertEqual(requestHeaders["Authorization"], "[redacted]")
        XCTAssertEqual(requestHeaders["X-Api-Key"], "[redacted]")
        XCTAssertEqual(requestHeaders["Accept"]?.contains("application/dicom+json"), true)
        XCTAssertEqual(statusCode, 200)
        XCTAssertEqual(responseHeaders, ["Content-Type": "application/dicom+json", "Set-Cookie": "[redacted]",
                                         "Content-Location": "[redacted]", "X-Api-Key": "[redacted]",
                                         "Warning": "299 archive \"There are 3 additional results\""])
        XCTAssertEqual(responseBodyByteCount, searchBody.count)
        XCTAssertNil(error)

        let text = String(describing: records)
        for sensitive in ["synthetic-token", apiKey, "synthetic-cookie", "SYNTHETIC", "ID-4711", "1.2.840", "00100010"] {
            XCTAssertFalse(text.contains(sensitive), sensitive)
        }
    }

    func test_detailIncludingIdentifiersAndBodies_keepsThemAndStillHidesCredentials() async throws {
        let log = TraceLog()
        let transport = DicomWebTracingTransport(TraceStubTransport(response: searchResponse()),
                                                 detail: .init(includesIdentifiers: true, includesBodies: true),
                                                 observer: log.observe)
        _ = try await client(transport).search(parameters: search)

        let events = log.records.map(\.event)
        XCTAssertEqual(events.count, 4)
        guard case let .request(_, path, query, requestHeaders, _) = events[0],
              case let .response(_, responseHeaders) = events[1] else { return XCTFail("\(events)") }
        XCTAssertEqual(path, "/dicom-web/studies/1.2.840.99.1/series")
        XCTAssertEqual(query.first, .init(name: "PatientName", value: "SYNTHETIC^NAME"))
        XCTAssertEqual(responseHeaders["Content-Location"], "https://archive.example/dicom-web/studies/1.2.840.1")
        XCTAssertEqual(events[2], .responseBody(searchBody))
        XCTAssertEqual(events[3], .end(responseBodyByteCount: searchBody.count, error: nil))
        XCTAssertEqual(requestHeaders["Authorization"], "[redacted]")
        XCTAssertEqual(requestHeaders["X-Api-Key"], "[redacted]")
        XCTAssertEqual(responseHeaders["Set-Cookie"], "[redacted]")
        XCTAssertEqual(responseHeaders["X-Api-Key"], "[redacted]")
        let text = String(describing: events)
        for credential in ["synthetic-token", apiKey, "synthetic-cookie"] { XCTAssertFalse(text.contains(credential), credential) }
    }

    func test_refusedStatus_tracesStatusAndEndsTheExchangeOnce() async throws {
        let log = TraceLog()
        let refused = DicomWebHTTPResponse(statusCode: 404, headers: ["Content-Type": "text/plain"],
                                           body: Data("No study 1.2.840.99.1 for SYNTHETIC^NAME".utf8))
        let transport = DicomWebTracingTransport(TraceStubTransport(response: refused), observer: log.observe)
        do {
            _ = try await client(transport).search(parameters: search)
            XCTFail("expected a refusal")
        } catch let error as DicomWebError {
            XCTAssertEqual(error.statusCode, 404)
        }
        let events = log.records.map(\.event)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[1], .response(statusCode: 404, headers: ["Content-Type": "text/plain"]))
        guard case .end = events[2] else { return XCTFail("\(events)") }
        XCTAssertFalse(String(describing: events).contains("SYNTHETIC"))
    }

    func test_transportFailure_endsTheExchangeNamingTheErrorWithoutItsText() async throws {
        let log = TraceLog()
        let failure = URLError(.cannotConnectToHost, userInfo: [
            NSURLErrorFailingURLStringErrorKey: "https://archive.example/dicom-web/studies?PatientName=SYNTHETIC"
        ])
        let transport = DicomWebTracingTransport(TraceStubTransport(failure: failure), observer: log.observe)
        do {
            _ = try await transport.stream(.init(method: .get, url: try XCTUnwrap(URL(string: "https://archive.example/studies"))))
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(log.records.map(\.event).last,
                       .end(responseBodyByteCount: 0, error: "NSURLErrorDomain \(URLError.cannotConnectToHost.rawValue)"))
        XCTAssertEqual(log.records.count, 2)
    }

    func test_streamedBody_countsPiecesAndKeepsThemInOrder_andAbandonedBodyStillEnds() async throws {
        let log = TraceLog()
        let transport = DicomWebTracingTransport(TraceStubTransport(chunks: [Data([1, 2, 3]), Data([4, 5])]),
                                                 observer: log.observe)
        let url = try XCTUnwrap(URL(string: "https://archive.example/studies/1.2/series/1.3/instances/1.4/frames/1,2"))
        var received = Data()
        for try await chunk in try await transport.stream(.init(method: .get, url: url)).body { received.append(chunk) }
        XCTAssertEqual(received, Data([1, 2, 3, 4, 5]))
        XCTAssertEqual(log.records.map(\.event).last, .end(responseBodyByteCount: 5, error: nil))
        guard case let .request(_, path, _, _, _) = log.records[0].event else { return XCTFail() }
        XCTAssertEqual(path, "/studies/[redacted]/series/[redacted]/instances/[redacted]/frames/1,2")

        let abandoned = TraceLog()
        let second = DicomWebTracingTransport(TraceStubTransport(chunks: [Data([1, 2, 3]), Data([4, 5])]),
                                              observer: abandoned.observe)
        do {
            let response = try await second.stream(.init(method: .get, url: url))
            var iterator = response.body.makeAsyncIterator()
            _ = try await iterator.next()
            response.cancel()
            response.cancel()
        }
        XCTAssertEqual(abandoned.records.map(\.event).last, .end(responseBodyByteCount: 3, error: "cancelled"))
        XCTAssertEqual(abandoned.records.count, 3)

        let dropped = TraceLog()
        do { _ = try await DicomWebTracingTransport(TraceStubTransport(chunks: [Data([1])]), observer: dropped.observe)
            .stream(.init(method: .get, url: url)) }
        XCTAssertEqual(dropped.records.map(\.event).last, .end(responseBodyByteCount: 0, error: "abandoned"))
    }

    func test_requestBody_isReportedBySizeAndDeliveredOnlyWhenBodiesAreIncluded() async throws {
        let body = Data("synthetic body".utf8)
        let url = try XCTUnwrap(URL(string: "https://archive.example/studies"))
        for includesBodies in [false, true] {
            let log = TraceLog()
            let transport = DicomWebTracingTransport(TraceStubTransport(response: .init(statusCode: 200)),
                                                     detail: .init(includesBodies: includesBodies), observer: log.observe)
            _ = try await transport.send(.init(method: .post, url: url, headers: ["Content-Type": "application/dicom"], body: body))
            let events = log.records.map(\.event)
            XCTAssertEqual(events.first, .request(method: "POST", path: "/studies", query: [],
                                                  headers: ["Content-Type": "application/dicom"], bodyByteCount: body.count))
            XCTAssertEqual(events.contains(.requestBody(body)), includesBodies)
            XCTAssertEqual(events.last, .end(responseBodyByteCount: 0, error: nil))
        }
    }

    func test_withoutObserver_requestsGoStraightToTheBase() async throws {
        let base = TraceStubTransport(response: searchResponse())
        let transport = DicomWebTracingTransport(base, observer: nil)
        let page = try await client(transport).search(parameters: search)
        XCTAssertEqual(page.dataSets.count, 1)
        XCTAssertEqual(base.requestCount, 1)
    }

    func test_streamedBodyTransport_isKeptOnlyWhenTheBaseIsOne() {
        let streaming: any DicomWebHTTPTransport = DicomWebTracingTransport(URLSessionDicomWebHTTPTransport.shared, observer: nil)
        let buffering: any DicomWebHTTPTransport = DicomWebTracingTransport(TraceStubTransport(response: .init(statusCode: 200)),
                                                                            observer: nil)
        XCTAssertTrue(streaming is any DicomWebStreamedBodyTransport)
        XCTAssertFalse(buffering is any DicomWebStreamedBodyTransport)
    }
}

private final class TraceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DicomWebHTTPTraceRecord] = []
    var records: [DicomWebHTTPTraceRecord] { lock.withLock { stored } }
    var observe: DicomWebHTTPTraceObserver { { record in self.lock.withLock { self.stored.append(record) } } }
}

/// Answers every request with one scripted response, a body in pieces, or a failure.
private final class TraceStubTransport: DicomWebHTTPTransport, @unchecked Sendable {
    private let response: DicomWebHTTPResponse
    private let chunks: [Data]?
    private let failure: Error?
    private let lock = NSLock()
    private var count = 0
    var requestCount: Int { lock.withLock { count } }

    init(response: DicomWebHTTPResponse = .init(statusCode: 200), chunks: [Data]? = nil, failure: Error? = nil) {
        self.response = response
        self.chunks = chunks
        self.failure = failure
    }

    func send(_ request: DicomWebHTTPRequest) async throws -> DicomWebHTTPResponse {
        lock.withLock { count += 1 }
        if let failure { throw failure }
        return response
    }

    func stream(_ request: DicomWebHTTPRequest) async throws -> DicomWebHTTPStreamedResponse {
        let buffered = try await send(request)
        let pieces = chunks ?? [buffered.body]
        return .init(statusCode: buffered.statusCode, headers: buffered.headers, body: AsyncThrowingStream { continuation in
            for piece in pieces { continuation.yield(piece) }
            continuation.finish()
        })
    }
}
