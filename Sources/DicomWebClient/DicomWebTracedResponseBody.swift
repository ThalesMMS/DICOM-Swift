//
//  DicomWebTracedResponseBody.swift
//  DicomWebClient
//
//  The response body of a traced exchange (issue #3382): it hands on each piece as the caller asks
//  for it, counts the bytes, and reports the end of the exchange exactly once, whether the body is
//  read to its end, fails, is cancelled, or is dropped unread.
//

import Foundation

/// The response body of a traced exchange. It hands on each piece as the caller asks for it, so the transport's
/// backpressure is kept, counts the bytes, and reports the end of the exchange exactly once: when the body is read to
/// its end, fails, is cancelled, or is dropped unread.
final class DicomWebTracedResponseBody: @unchecked Sendable {
    private let emit: @Sendable (DicomWebHTTPTraceRecord.Event) -> Void
    private let includesBody: Bool
    /// Read by the one task that consumes the body, as an `AsyncThrowingStream` requires.
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator
    private let lock = NSLock()
    private var byteCount = 0
    private var ended = false

    init(_ body: AsyncThrowingStream<Data, Error>, includesBody: Bool,
         emit: @escaping @Sendable (DicomWebHTTPTraceRecord.Event) -> Void) {
        self.iterator = body.makeAsyncIterator()
        self.includesBody = includesBody
        self.emit = emit
    }

    deinit { end(error: "abandoned") }

    func next() async throws -> Data? {
        do {
            guard let chunk = try await iterator.next() else {
                end(error: nil)
                return nil
            }
            lock.withLock { byteCount += chunk.count }
            if includesBody, !chunk.isEmpty { emit(.responseBody(chunk)) }
            return chunk
        } catch {
            end(error: DicomWebTracedResponseBody.name(of: error))
            throw error
        }
    }

    func end(error: String?) {
        let count: Int? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            return byteCount
        }
        if let count { emit(.end(responseBodyByteCount: count, error: error)) }
    }

    /// The kind of `error` without its text, which may hold a URL: a `DicomWebError` by its fixed description, any
    /// other error by domain and code.
    static func name(of error: Error) -> String {
        if let error = error as? DicomWebError { return error.description }
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
