//
//  DicomWebHTTPTraceRecord.swift
//  DicomWebClient
//
//  A moment of one HTTP exchange of the DICOMweb client, as a `DicomWebTracingTransport` hands it
//  to its observer (issue #3382). What a record may carry is decided by `DicomWebHTTPTraceDetail`.
//
//  The shape of the record (request, response, body pieces and end of one exchange, delivered to a
//  callback) follows DICOMwebHTTPTrace.swift of DcmSwift, MIT License,
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr
//

import Foundation

/// A moment of one HTTP exchange of the DICOMweb client. A console rebuilds each exchange from the records that share
/// its `exchange`, which arrive in order: the request, then the response and the end, or the end alone when no
/// response came.
public struct DicomWebHTTPTraceRecord: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        /// The request as handed to the transport. `bodyByteCount` is nil when the request has no body or the size of
        /// its body file cannot be read.
        case request(method: String, path: String, query: [URLQueryItem], headers: [String: String], bodyByteCount: Int?)
        /// The request body, only with `DicomWebHTTPTraceDetail.includesBodies` and only a body held in memory; a
        /// body sent from a file or from segments is reported by its size alone.
        case requestBody(Data)
        /// The status and header fields of the response the transport returned; a redirect the transport followed
        /// is not seen.
        case response(statusCode: Int, headers: [String: String])
        /// A piece of the response body as it is read, only with `DicomWebHTTPTraceDetail.includesBodies`.
        case responseBody(Data)
        /// The exchange is over: the response body ended, failed, or was abandoned. `responseBodyByteCount` is what
        /// was read until then. `error` names the kind of failure, never its text: a `DicomWebError` by its
        /// description, any other error by domain and code; nil when the body was read to its end.
        case end(responseBodyByteCount: Int, error: String?)
    }

    /// The same for every record of one request and its response.
    public let exchange: UUID
    public let time: Date
    public let event: Event

    public init(exchange: UUID, time: Date = Date(), event: Event) {
        self.exchange = exchange
        self.time = time
        self.event = event
    }
}

/// Receives each record of each exchange, on whichever task or thread reaches that moment; it must return quickly.
public typealias DicomWebHTTPTraceObserver = @Sendable (DicomWebHTTPTraceRecord) -> Void
