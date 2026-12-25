//
//  DicomWebHTTPTraceDetail.swift
//  DicomWebClient
//
//  What a trace of the DICOMweb client's HTTP exchanges may carry, and the redaction that follows
//  from it (issue #3382). By default a trace holds no credential, no identifier and no body.
//

import Foundation

/// What a trace of the DICOMweb client's HTTP exchanges may carry. By default it holds no credential, no identifier
/// and no body: UIDs in the path and the values of matching keys in the query are replaced by `placeholder`, the
/// value of every header field outside a fixed list of protocol fields is replaced too, and bodies are reported by
/// their size alone. The value of a credential header is never traced, whatever the detail.
public struct DicomWebHTTPTraceDetail: Sendable, Equatable {
    public static let placeholder = "[redacted]"

    /// Keeps the UIDs of the path and the values of every query parameter, which name studies and may name patients.
    public var includesIdentifiers: Bool
    /// Delivers request and response bodies, which hold DICOM data, to the observer.
    public var includesBodies: Bool

    public init(includesIdentifiers: Bool = false, includesBodies: Bool = false) {
        self.includesIdentifiers = includesIdentifiers
        self.includesBodies = includesBodies
    }

    /// Query parameters whose value is never an identifier: paging, attribute names, switches, media types and
    /// rendering options. The value of any other parameter is a matching key's.
    static let plainQueryNames: Set<String> = [
        "limit", "offset", "includefield", "fuzzymatching", "emptyvaluematching", "multiplevaluematching",
        "accept", "charset", "annotation", "quality", "viewport", "window", "iccprofile"
    ]

    /// Header fields that describe the exchange itself. Any other field, such as `Location`, `Content-Location` or
    /// one a server invents, may carry an identifier or a secret, so only its name is traced.
    static let plainHeaderNames: Set<String> = [
        "accept", "accept-charset", "accept-encoding", "accept-language", "accept-ranges", "allow", "cache-control",
        "connection", "content-encoding", "content-length", "content-range", "content-type", "date", "range",
        "retry-after", "server", "transfer-encoding", "user-agent", "vary", "warning", "www-authenticate",
        "x-dicomweb-error-code"
    ]

    /// Header fields that carry credentials whether or not the request declares them as such.
    static let credentialHeaderNames: Set<String> = ["authorization", "proxy-authorization", "cookie", "set-cookie"]

    /// The path of `url`; a segment made of digits and dots, which is how a UID is written, is replaced unless
    /// identifiers are included.
    func path(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard !includesIdentifiers else { return path }
        return path.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            segment.contains(".") && segment.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) })
                ? Self.placeholder : String(segment)
        }.joined(separator: "/")
    }

    /// The query parameters of `url` in order, each with its name; values outside `plainQueryNames` are replaced
    /// unless identifiers are included.
    func query(of url: URL) -> [URLQueryItem] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard !includesIdentifiers else { return items }
        return items.map { item in
            Self.plainQueryNames.contains(item.name.lowercased()) || item.value == nil
                ? item : URLQueryItem(name: item.name, value: Self.placeholder)
        }
    }

    /// `headers` with every field name kept. The value of a credential header, by its standard name or by
    /// `credentialNames` (lowercased), is always replaced; so is the value of a field outside `plainHeaderNames`,
    /// unless identifiers are included.
    func headers(_ headers: [String: String], credentialNames: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in headers {
            let lower = name.lowercased()
            let isCredential = Self.credentialHeaderNames.contains(lower) || credentialNames.contains(lower)
            let isPlain = includesIdentifiers || Self.plainHeaderNames.contains(lower)
            result[name] = isCredential || !isPlain ? Self.placeholder : value
        }
        return result
    }
}
