//
//  DicomTCPAssociationTransport.swift
//  DicomCore
//
//  `NWConnection` delivers callbacks on `queue`; the transport-owned mutable fields are
//  serialized by `stateLock`. Per-operation callback results use
//  `DicomSynchronousResult`.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation
#if canImport(Network)
import Network
#if canImport(Security)
import Security
#endif
#endif

/// A transport whose wait for the peer's next PDU can go on past its deadline.
protocol DicomIdleDeadlineSuspending: AnyObject {
    /// While suspended, waiting for a PDU to begin never times out; resuming gives the peer a whole timeout again.
    /// A PDU that began to arrive keeps its deadline.
    func setIdleDeadlineSuspended(_ suspended: Bool)
}

#if canImport(Network)
/// `NWConnection` delivers callbacks on `queue`; the transport-owned mutable
/// fields are serialized by `stateLock`. Per-operation
/// callback results use `DicomSynchronousResult`.
public final class DicomTCPAssociationTransport: DicomCancellableAssociationTransport, DicomIdleDeadlineSuspending,
                                                 @unchecked Sendable {
    private static let hardMaximumIncomingPDUSize: UInt32 = 64 * 1_024 * 1_024
    /// The negotiated maximum length only bounds P-DATA-TF (PS3.8 §9.3.1);
    /// association and release PDUs get this fixed ceiling instead (issue #2791).
    static let maximumControlPDUSize = 1_024 * 1_024
    private static let pDataPDUType: UInt8 = 0x04

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "DicomTCPAssociationTransport")
    /// Only so a failure can say which peer it was talking to.
    private let host: String
    private let timeout: TimeInterval
    private var responseTimeout: TimeInterval
    private let associationTimeout: TimeInterval
    private let dimseResponseTimeout: TimeInterval
    private let releaseTimeout: TimeInterval
    private let maximumIncomingPDUSize: Int
    private let tlsContext: DicomAppliedTLSContext?
    private let tlsSetupError: Error?
    private let stateLock = NSLock()
    private var isOpenStorage = false
    private var idleDeadlineSuspended = false
    private var idleDeadlineResumed: DispatchTime?
    private var isClosedStorage = false

    public var isOpen: Bool {
        stateLock.lock()
        let value = isOpenStorage
        stateLock.unlock()
        return value
    }

    /// What the TLS handshake of this connection settled; nil without TLS and until the connection is open
    /// (issue #3414).
    public var tlsSession: DicomTLSSession? {
        #if canImport(Security)
        return DicomTLSSession(connection: connection)
        #else
        return nil
        #endif
    }

    public init(host: String,
                port: UInt16,
                timeout: TimeInterval = 10,
                tls: DicomTLSConfiguration = .disabled,
                maximumIncomingPDUSize: UInt32 = 16_384,
                associationTimeout: TimeInterval? = nil,
                dimseResponseTimeout: TimeInterval? = nil,
                releaseTimeout: TimeInterval? = nil) {
        let nwPort = NWEndpoint.Port(rawValue: port) ?? 104
        let prepared: DicomPreparedNetworkParameters
        do {
            prepared = try DicomTLSOptionsFactory.preparedParameters(for: tls, role: .client)
            tlsSetupError = nil
        } catch {
            prepared = DicomPreparedNetworkParameters(parameters: .tcp, tlsContext: nil)
            tlsSetupError = error
        }
        self.connection = NWConnection(host: NWEndpoint.Host(host),
                                       port: nwPort,
                                       using: prepared.parameters)
        self.host = host
        self.timeout = timeout
        self.responseTimeout = associationTimeout ?? timeout
        self.associationTimeout = associationTimeout ?? timeout
        self.dimseResponseTimeout = dimseResponseTimeout ?? timeout
        self.releaseTimeout = releaseTimeout ?? timeout
        self.maximumIncomingPDUSize = Self.resolvedIncomingPDUSize(maximumIncomingPDUSize)
        self.tlsContext = prepared.tlsContext
    }

    /// - Parameter artimTimeout: how long the first read waits for the A-ASSOCIATE-RQ (PS3.8 Section 9.1.5);
    ///   nil uses `timeout`. Once the A-ASSOCIATE-AC is written, reads wait for `timeout`.
    public init(acceptedConnection: NWConnection,
                timeout: TimeInterval = 10,
                maximumIncomingPDUSize: UInt32 = 16_384,
                artimTimeout: TimeInterval? = nil) {
        self.connection = acceptedConnection
        self.host = acceptedConnection.endpoint.debugDescription
        self.timeout = timeout
        self.responseTimeout = artimTimeout ?? timeout
        self.associationTimeout = timeout
        self.dimseResponseTimeout = timeout
        self.releaseTimeout = timeout
        self.maximumIncomingPDUSize = Self.resolvedIncomingPDUSize(maximumIncomingPDUSize)
        self.tlsContext = nil
        self.tlsSetupError = nil
    }

    public func open() throws {
        if let tlsSetupError {
            throw tlsSetupError
        }
        let semaphore = DispatchSemaphore(value: 0)
        let result = DicomSynchronousResult<Void>()
        let host = self.host
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.setIsOpen(true)
                if result.resolve(.success(())) {
                    semaphore.signal()
                }
            case .failed(let error):
                self?.setIsOpen(false)
                if result.resolve(.failure(Self.openFailure(from: error, host: host))) {
                    semaphore.signal()
                }
            case .waiting(let error):
                guard Self.isTerminalOpenWaitingError(error) else { break }
                self?.connection.cancel()
                self?.setIsOpen(false)
                if result.resolve(.failure(Self.openFailure(from: error, host: host))) {
                    semaphore.signal()
                }
            case .cancelled:
                self?.setIsOpen(false)
                // `close()` while connecting ends the wait (issue #4312).
                if result.resolve(.failure(Self.closedWhileOpening)) {
                    semaphore.signal()
                }
            default:
                break
            }
        }
        // A connection cancelled before its start reports nothing, so `close()` comes either before this or after it.
        let started = stateLock.withLock {
            guard !isClosedStorage else { return false }
            connection.start(queue: queue)
            return true
        }
        guard started else { throw Self.closedWhileOpening }
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            connection.cancel()
            setIsOpen(false)
            throw Self.openingTimeout
        }
        try result.get()
    }

    private static let openingTimeout = DicomNetworkError.networkTimeout("opening TCP connection")

    /// Whether `error` says that no usable connection to the peer opened, so another request would meet it again. A
    /// connection that opened and then failed, or a peer that refused what it was asked, is not one.
    public static func isOpenFailure(_ error: any Error) -> Bool {
        if let error = error as? NWError {
            switch error {
            case .dns, .tls:
                return true
            case .posix(let code):
                return [.ECONNREFUSED, .ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN, .ENETUNREACH, .ENETDOWN].contains(code)
            default:
                return false
            }
        }
        guard let error = error as? DicomNetworkError else { return false }
        switch error {
        case .tlsConfigurationInvalid, .tlsTrustEvaluationFailed, .tlsHandshakeAnsweredInClear, .tlsRecordInPlaceOfPDU:
            return true
        default:
            return error == openingTimeout
        }
    }

    private static let closedWhileOpening = DicomNetworkError.operationCancelled("opening TCP connection")

    static func isTerminalOpenWaitingError(_ error: NWError) -> Bool {
        switch error {
        case .tls:
            return true
        case .posix(let code):
            return code == .ECONNREFUSED
        default:
            return false
        }
    }

    /// Gives a TLS failure a name the layers above can act on.
    ///
    /// A bare `NWError` is opaque to every `switch` that follows: the callers'
    /// mappers key off `DicomNetworkError`, and anything else becomes a generic
    /// connection failure. `.tlsTrustEvaluationFailed` is a case they already
    /// translate into the app's own TLS error, which is how a refused
    /// certificate can be reported as a certificate problem rather than as a
    /// network one.
    ///
    /// Everything else keeps its own error: a POSIX refusal already reads as a
    /// refusal, and inventing a wrapper for it would only hide it.
    private static func openFailure(from error: NWError, host: String) -> Error {
        guard case .tls(let status) = error else { return error }
        // errSSLPeerProtocolVersion: the first bytes of the answer carried no TLS version, as a PDU sent in the
        // clear does (issue #3381).
        if status == errSSLPeerProtocolVersion {
            return DicomNetworkError.tlsHandshakeAnsweredInClear(host)
        }
        return DicomNetworkError.tlsTrustEvaluationFailed(
            "TLS handshake with \(host) failed (status \(status))."
        )
    }

    public func startAcceptedConnection() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.setIsOpen(true)
            case .failed, .cancelled:
                self?.setIsOpen(false)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func writePDU(_ data: Data) throws {
        stateLock.lock()
        switch data.first {
        case DicomPDUType.associationRequest.rawValue: responseTimeout = associationTimeout
        // An acceptor leaves the ARTIM timer behind: from here on it waits for the peer's next request.
        case DicomPDUType.associationAccept.rawValue: responseTimeout = dimseResponseTimeout
        case DicomPDUType.pData.rawValue: responseTimeout = dimseResponseTimeout
        case DicomPDUType.releaseRequest.rawValue: responseTimeout = releaseTimeout
        default: break
        }
        stateLock.unlock()
        let semaphore = DispatchSemaphore(value: 0)
        let result = DicomSynchronousResult<Void>()
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.setIsOpen(false)
                result.resolve(.failure(error))
            } else {
                result.resolve(.success(()))
            }
            semaphore.signal()
        })
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            throw DicomNetworkError.networkTimeout("writing PDU")
        }
        try result.get()
    }

    private var currentResponseTimeout: TimeInterval {
        stateLock.lock()
        defer { stateLock.unlock() }
        return responseTimeout
    }

    func setIdleDeadlineSuspended(_ suspended: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard idleDeadlineSuspended != suspended else { return }
        idleDeadlineSuspended = suspended
        if !suspended { idleDeadlineResumed = .now() }
    }

    /// The instant a wait for a PDU begun at `start` gives up, or nil while the deadline is suspended.
    private func idleDeadline(start: DispatchTime, timeout: TimeInterval) -> DispatchTime? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !idleDeadlineSuspended else { return nil }
        return max(start, idleDeadlineResumed ?? start) + timeout
    }

    public func readPDU() throws -> Data {
        // The first bytes are read apart from the rest of the header: only the wait for them may be idle.
        var header = try receive(minimumIncompleteLength: 1, maximumLength: 6, awaitingPDU: true)
        guard !header.isEmpty else {
            throw DicomNetworkError.networkUnavailable("Peer closed the TCP connection.")
        }
        if header.count < 6 { header.append(try readExact(count: 6 - header.count)) }
        let length = try Self.validatedPDUBodyLength(
            from: header,
            maximumIncomingPDUSize: maximumIncomingPDUSize
        )
        var data = header
        data.append(try readExact(count: length))
        return data
    }

    static func validatedPDUBodyLength(
        from header: Data,
        maximumIncomingPDUSize: Int
    ) throws -> Int {
        guard header.count == 6 else {
            throw DicomNetworkError.invalidPDULength(expected: 6, actual: header.count)
        }
        if DicomPDUCodec.isTLSRecordHeader(header) {
            throw DicomNetworkError.tlsRecordInPlaceOfPDU
        }
        let length = Int(header.dicomInteger(at: 2, as: UInt32.self, littleEndian: false))
        let limit = header[header.startIndex] == pDataPDUType ? maximumIncomingPDUSize : maximumControlPDUSize
        guard length <= limit else {
            throw DicomNetworkError.invalidPDULength(expected: limit, actual: length)
        }
        return length
    }

    private static func resolvedIncomingPDUSize(_ configuredSize: UInt32) -> Int {
        if configuredSize == 0 {
            return Int(hardMaximumIncomingPDUSize)
        }
        return Int(min(configuredSize, hardMaximumIncomingPDUSize))
    }

    public func close() {
        stateLock.withLock {
            isClosedStorage = true
            isOpenStorage = false
        }
        connection.cancel()
    }

    deinit {
        connection.cancel()
    }

    private func setIsOpen(_ value: Bool) {
        stateLock.lock()
        isOpenStorage = value
        stateLock.unlock()
    }

    private func readExact(count: Int) throws -> Data {
        try Self.readExact(count: count) { minimumIncompleteLength, maximumLength in
            try receive(
                minimumIncompleteLength: minimumIncompleteLength,
                maximumLength: maximumLength
            )
        }
    }

    static func readExact(
        count: Int,
        receive: (_ minimumIncompleteLength: Int, _ maximumLength: Int) throws -> Data
    ) throws -> Data {
        var data = Data()
        data.reserveCapacity(count)
        while data.count < count {
            let remaining = count - data.count
            let chunk = try receive(remaining, remaining)
            guard !chunk.isEmpty else {
                throw DicomNetworkError.networkUnavailable("Peer closed the TCP connection.")
            }
            if data.isEmpty, chunk.count == count {
                return chunk
            }
            data.append(chunk)
        }
        return data
    }

    private func receive(minimumIncompleteLength: Int, maximumLength: Int, awaitingPDU: Bool = false) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        let result = DicomSynchronousResult<Data>()
        connection.receive(minimumIncompleteLength: minimumIncompleteLength,
                           maximumLength: maximumLength) { [weak self] content, _, isComplete, error in
            if isComplete || error != nil {
                // The peer half-closed or the connection faulted. Record it even when this callback
                // still carries payload — a PACS routinely sends the final response and its FIN
                // together, and without this the association looks alive and gets recycled dead.
                self?.setIsOpen(false)
            }
            if let error {
                result.resolve(.failure(error))
            } else if let content, !content.isEmpty {
                result.resolve(.success(content))
            } else {
                result.resolve(.success(Data()))
            }
            semaphore.signal()
        }
        let timeout = currentResponseTimeout
        let start = DispatchTime.now()
        // One receive is outstanding however long the wait: a second one would split the byte stream between them.
        func deadline() -> DispatchTime? {
            awaitingPDU ? idleDeadline(start: start, timeout: timeout) : start + timeout
        }
        while semaphore.wait(timeout: deadline() ?? DispatchTime.now() + timeout) == .timedOut {
            if let expired = deadline(), expired <= DispatchTime.now() {
                throw DicomNetworkError.networkTimeout("reading PDU")
            }
        }
        return try result.get() ?? Data()
    }
}
#endif
