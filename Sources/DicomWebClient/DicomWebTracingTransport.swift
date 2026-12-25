//
//  DicomWebTracingTransport.swift
//  DicomWebClient
//
//  A transport that hands every HTTP exchange of another transport to an observer, to diagnose a
//  server that answers outside the standard (issue #3382). `DicomWebHTTPTraceDetail` decides what a
//  record may carry: by default no credential, no identifier and no body.
//

import Foundation

/// A transport that hands every HTTP exchange of `base` to an observer as `DicomWebHTTPTraceRecord`s: method, path,
/// query, header fields, status and body sizes. `DicomWebHTTPTraceDetail` decides what a record may carry: by default
/// no credential, no identifier and no body. Without an observer every request goes straight to `base`.
///
/// ```swift
/// let transport = DicomWebTracingTransport(URLSessionDicomWebHTTPTransport.shared) { record in print(record) }
/// let client = DicomWebClient(configuration: configuration, transport: transport)
/// ```
public struct DicomWebTracingTransport<Base: DicomWebHTTPTransport>: DicomWebHTTPTransport {
    public let base: Base
    public let detail: DicomWebHTTPTraceDetail
    private let observer: DicomWebHTTPTraceObserver?

    public init(_ base: Base, detail: DicomWebHTTPTraceDetail = .init(), observer: DicomWebHTTPTraceObserver?) {
        self.base = base
        self.detail = detail
        self.observer = observer
    }

    public func send(_ request: DicomWebHTTPRequest) async throws -> DicomWebHTTPResponse {
        guard let observer else { return try await base.send(request) }
        let emit = begin(request, observer: observer)
        do {
            let response = try await base.send(request)
            emit(.response(statusCode: response.statusCode,
                           headers: detail.headers(response.headers, credentialNames: request.credentialHeaderNames)))
            if detail.includesBodies, !response.body.isEmpty { emit(.responseBody(response.body)) }
            emit(.end(responseBodyByteCount: response.body.count, error: nil))
            return response
        } catch {
            emit(.end(responseBodyByteCount: 0, error: DicomWebTracedResponseBody.name(of: error)))
            throw error
        }
    }

    public func stream(_ request: DicomWebHTTPRequest) async throws -> DicomWebHTTPStreamedResponse {
        guard let observer else { return try await base.stream(request) }
        let emit = begin(request, observer: observer)
        var response: DicomWebHTTPStreamedResponse
        do {
            response = try await base.stream(request)
        } catch {
            emit(.end(responseBodyByteCount: 0, error: DicomWebTracedResponseBody.name(of: error)))
            throw error
        }
        emit(.response(statusCode: response.statusCode,
                       headers: detail.headers(response.headers, credentialNames: request.credentialHeaderNames)))
        let body = DicomWebTracedResponseBody(response.body, includesBody: detail.includesBodies, emit: emit)
        let cancel = response.cancel
        response.body = AsyncThrowingStream(unfolding: { try await body.next() })
        response.cancel = {
            body.end(error: "cancelled")
            cancel()
        }
        return response
    }

    /// Traces the request and returns the function that traces the rest of its exchange.
    private func begin(_ request: DicomWebHTTPRequest,
                       observer: @escaping DicomWebHTTPTraceObserver) -> @Sendable (DicomWebHTTPTraceRecord.Event) -> Void {
        let exchange = UUID()
        let emit: @Sendable (DicomWebHTTPTraceRecord.Event) -> Void = { observer(.init(exchange: exchange, event: $0)) }
        var bodyByteCount = request.body?.count ?? request.streamedBody?.length
        if bodyByteCount == nil, let file = request.bodyFileURL {
            bodyByteCount = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        }
        emit(.request(method: request.method.rawValue, path: detail.path(of: request.url),
                      query: detail.query(of: request.url),
                      headers: detail.headers(request.headers, credentialNames: request.credentialHeaderNames),
                      bodyByteCount: bodyByteCount))
        if detail.includesBodies, let body = request.body, !body.isEmpty { emit(.requestBody(body)) }
        return emit
    }
}

/// A traced transport still sends a streamed body when its base does.
extension DicomWebTracingTransport: DicomWebStreamedBodyTransport where Base: DicomWebStreamedBodyTransport {}
