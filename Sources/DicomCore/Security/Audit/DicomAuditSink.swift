//
//  DicomAuditSink.swift
//  DicomCore
//
//  Synchronous durable operations allow the recorder actor to update its journal without reentrant
//  writes. A spool directory has one recorder owner. Implementations must not follow symbolic
//  links.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public protocol DicomAuditSink: Sendable {
    /// Whether `record` waits for a network. With the `spool` policy such a sink never delays the caller.
    var isRemote: Bool { get }
    func record(_ event: DicomAuditEvent) async throws
    func flush() async throws
}
public extension DicomAuditSink {
    var isRemote: Bool { false }
}
public enum DicomAuditFailurePolicy: Sendable {
    case failClosed, bestEffort
    case spool(directory: URL, maxBytes: Int64)
}
public enum DicomAuditError: Error, Equatable, Sendable {
    case sinkUnavailable, spoolFull, fileSystemFailure, invalidConfiguration, invalidFrame, timeout
}

/// Synchronous durable operations allow the recorder actor to update its journal without reentrant writes.
/// A spool directory has one recorder owner. Implementations must not follow symbolic links.
public protocol DicomAuditFileSystem: Sendable {
    func read(_ url: URL) throws -> Data
    func append(_ data: Data, to url: URL, maxBytes: Int64) throws
    func replace(_ url: URL, with data: Data) throws
}

public struct DicomAuditLocalFileSystem: DicomAuditFileSystem {
    public init() {}
    public func read(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT { return Data() }
        guard fd >= 0 else { throw DicomAuditError.fileSystemFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try handle.readToEnd() ?? Data()
    }
    public func append(_ data: Data, to url: URL, maxBytes: Int64) throws {
        try directory(url.deletingLastPathComponent())
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw DicomAuditError.fileSystemFailure }
        defer { close(fd) }
        var status = stat()
        guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else { throw DicomAuditError.fileSystemFailure }
        guard maxBytes >= 0, status.st_size <= maxBytes, Int64(data.count) <= maxBytes - status.st_size else {
            throw DicomAuditError.spoolFull
        }
        try writeAll(data, fd: fd)
        guard fsync(fd) == 0 else { throw DicomAuditError.fileSystemFailure }
        try syncDirectory(url.deletingLastPathComponent())
    }
    public func replace(_ url: URL, with data: Data) throws {
        try directory(url.deletingLastPathComponent())
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".audit-\(UUID().uuidString)")
        defer { _ = unlink(temporary.path) }
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw DicomAuditError.fileSystemFailure }
        defer { close(fd) }
        try writeAll(data, fd: fd)
        guard fsync(fd) == 0, rename(temporary.path, url.path) == 0 else { throw DicomAuditError.fileSystemFailure }
        try syncDirectory(url.deletingLastPathComponent())
    }
    private func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true, values.isDirectory == true else { throw DicomAuditError.fileSystemFailure }
    }
    private func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw DicomAuditError.fileSystemFailure }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw DicomAuditError.fileSystemFailure }
    }
    private func writeAll(_ data: Data, fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw DicomAuditError.fileSystemFailure }
                offset += count
            }
        }
    }
}

public actor DicomAuditRecorder {
    public struct Stats: Equatable, Sendable {
        public var recorded = 0
        public var sinkFailures = 0
        public var dropped = 0
        public var spooled = 0
        public var drained = 0
    }
    /// The lines of the spool that one rewrite of the file settles.
    static let drainBatchSize = 100
    private static let maximumDrainRetryDelay: Duration = .seconds(300)
    /// A read and the replacement that follows it are one step for every recorder of the process: a recorder that was
    /// replaced may still append.
    private static let spoolLock = NSLock()

    private let sinks: [any DicomAuditSink]
    private let localSinks: [any DicomAuditSink]
    private let remoteSinks: [any DicomAuditSink]
    private let policy: DicomAuditFailurePolicy
    private let fileSystem: any DicomAuditFileSystem
    private let drainRetryDelay: Duration
    private var counters = Stats()
    private var draining = false
    private enum BackgroundDraining { case off, on, stopped }
    private var backgroundDraining = BackgroundDraining.off
    private var drainTask: Task<Void, Never>?
    private var spoolGrew = false
    private var spoolFailure: (any Error)?

    /// - Parameter drainRetryDelay: the wait of the background drain after a sink fails; it doubles up to five minutes.
    public init(sinks: [any DicomAuditSink], policy: DicomAuditFailurePolicy,
                fileSystem: any DicomAuditFileSystem = DicomAuditLocalFileSystem(),
                drainRetryDelay: Duration = .seconds(5)) {
        self.sinks = sinks; self.policy = policy; self.fileSystem = fileSystem
        self.drainRetryDelay = drainRetryDelay
        localSinks = sinks.filter { !$0.isRemote }
        remoteSinks = sinks.filter(\.isRemote)
    }

    /// With `.spool`, returns once the local sinks and the durable queue have the event, and never waits for a remote
    /// sink: `drainSpool()` or the background drain delivers to it.
    public func record(_ input: DicomAuditEvent) async throws {
        let event = DicomAuditPHIMinimizer.minimize(input)
        if case .spool(let directory, let maxBytes) = policy {
            return try await spool(event, directory: directory, maxBytes: maxBytes)
        }
        do { try await deliver(event, to: sinks); counters.recorded += 1 }
        catch {
            counters.sinkFailures += 1
            if case .failClosed = policy { throw DicomAuditError.sinkUnavailable }
            counters.dropped += 1
        }
    }

    /// Delivers to every sink now, whatever the policy, and throws when one fails: the check of a destination.
    public func deliverImmediately(_ input: DicomAuditEvent) async throws {
        do { try await deliver(DicomAuditPHIMinimizer.minimize(input), to: sinks); counters.recorded += 1 }
        catch { counters.sinkFailures += 1; throw DicomAuditError.sinkUnavailable }
    }

    private func spool(_ event: DicomAuditEvent, directory: URL, maxBytes: Int64) async throws {
        var recordedLocally = true
        do { try await deliver(event, to: localSinks) }
        catch { recordedLocally = false; counters.sinkFailures += 1 }
        guard !recordedLocally || !remoteSinks.isEmpty else { counters.recorded += 1; return }
        let line = try SpooledAuditEvent(event: event, isRecordedLocally: recordedLocally).line()
        let url = directory.appendingPathComponent("audit.jsonl")
        try Self.spoolLock.withLock { try fileSystem.append(line, to: url, maxBytes: maxBytes) }
        counters.spooled += 1
        spoolGrew = true
        scheduleBackgroundDrain()
    }

    /// Drains the spool in one background task from now on: what an earlier run left first, and then every event as
    /// it is spooled, with a growing wait while a sink fails.
    public func startDraining() {
        guard case .spool = policy, backgroundDraining == .off else { return }
        backgroundDraining = .on
        scheduleBackgroundDrain()
    }

    /// Ends the background drain for good. A spool has one owner, so a recorder that takes it over waits for this.
    public func stopDraining() async {
        backgroundDraining = .stopped
        drainTask?.cancel()
        await drainTask?.value
    }

    /// Throws while the spool itself, such as an unreadable file, stops the background drain, which tries again. A
    /// sink that is unavailable is no such failure.
    public func checkSpool() throws {
        guard spoolFailure != nil, case .spool(let directory, _) = policy else { return }
        scheduleBackgroundDrain()
        // Read again here: the drain knows that the failure passed, but it ends only after the remote sinks answer.
        let url = directory.appendingPathComponent("audit.jsonl")
        let spool = Self.lines(of: try Self.spoolLock.withLock { try fileSystem.read(url) })
        if spool.isTorn { throw DicomAuditError.fileSystemFailure }
        for line in spool.complete { _ = try SpooledAuditEvent(line: line) }
        spoolFailure = nil
    }

    private func scheduleBackgroundDrain() {
        guard backgroundDraining == .on, drainTask == nil else { return }
        drainTask = Task(priority: .utility) { await drainInBackground() }
    }

    private func drainInBackground() async {
        var delay = drainRetryDelay
        while !Task.isCancelled {
            do {
                spoolGrew = false
                try await drainSpool()
                spoolFailure = nil
                delay = drainRetryDelay
                if !spoolGrew { break }
            } catch DicomAuditError.sinkUnavailable {
                spoolFailure = nil
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, Self.maximumDrainRetryDelay)
            } catch {
                spoolFailure = error
                break
            }
        }
        drainTask = nil
    }

    /// At-least-once delivery: a crash after delivery but before the file is rewritten may replay a batch. A line says
    /// when the local sinks have its event, so a remote sink that stays down does not repeat it there.
    public func drainSpool() async throws {
        guard case .spool(let directory, _) = policy, !draining else { return }
        draining = true; defer { draining = false }
        let url = directory.appendingPathComponent("audit.jsonl")
        // Bound this drain to its initial snapshot; newly spooled lines are retained for the next drain.
        let (lines, isTorn) = Self.lines(of: try fileSystem.read(url))
        for start in stride(from: 0, to: lines.count, by: Self.drainBatchSize) {
            try await drain(Array(lines[start..<min(start + Self.drainBatchSize, lines.count)]), of: url)
        }
        if isTorn { throw DicomAuditError.fileSystemFailure }
    }

    /// The whole lines of the spool, each with its line feed, and whether the file ends in the middle of one.
    private static func lines(of data: Data) -> (complete: [Data], isTorn: Bool) {
        var lines = data.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) + Data([10]) }
        let isTorn = lines.popLast().map { $0.count > 1 } ?? false
        return (lines, isTorn)
    }

    /// Delivers the lines at the start of the file, in order, and removes the delivered ones with one rewrite.
    private func drain(_ batch: [Data], of url: URL) async throws {
        guard !sinks.isEmpty else { throw DicomAuditError.sinkUnavailable }
        var failure: (any Error)?
        var events: [SpooledAuditEvent] = []
        for line in batch {
            do { events.append(try SpooledAuditEvent(line: line)) } catch { failure = error; break }
        }

        var held = batch
        var newlyRecorded = 0
        for index in events.indices where !events[index].isRecordedLocally {
            do { try await deliver(events[index].event, to: localSinks) } catch {
                counters.sinkFailures += 1
                failure = DicomAuditError.sinkUnavailable
                events.removeSubrange(index...)
                break
            }
            events[index].isRecordedLocally = true
            newlyRecorded += 1
        }
        // The slow part comes next: what the local sinks got is durable before it.
        if newlyRecorded > 0, !remoteSinks.isEmpty {
            held = try events.map { try $0.line() } + batch.dropFirst(events.count)
            try replaceStart(of: url, batch, with: held)
        }

        var delivered = 0
        for spooled in events {
            do { try await deliver(spooled.event, to: remoteSinks) } catch {
                counters.sinkFailures += 1
                failure = DicomAuditError.sinkUnavailable
                break
            }
            delivered += 1
        }
        if delivered > 0 {
            try replaceStart(of: url, held, with: Array(held.dropFirst(delivered)))
            counters.drained += delivered
        }
        if let failure { throw failure }
    }

    private func replaceStart(of url: URL, _ lines: [Data], with replacement: [Data]) throws {
        let prefix = Data(lines.joined())
        try Self.spoolLock.withLock {
            let current = try fileSystem.read(url)
            guard current.starts(with: prefix) else { throw DicomAuditError.fileSystemFailure }
            try fileSystem.replace(url, with: Data(replacement.joined()) + Data(current.dropFirst(prefix.count)))
        }
    }

    public func flush() async throws {
        do {
            guard !sinks.isEmpty else { throw DicomAuditError.sinkUnavailable }
            for sink in sinks { try await sink.flush() }
        } catch {
            counters.sinkFailures += 1
            if case .bestEffort = policy { return }
            throw DicomAuditError.sinkUnavailable
        }
    }
    public func stats() -> Stats { counters }
    private func deliver(_ event: DicomAuditEvent, to targets: [any DicomAuditSink]) async throws {
        guard !sinks.isEmpty else { throw DicomAuditError.sinkUnavailable }
        var failed = false
        for sink in targets {
            do { try await sink.record(event) } catch { failed = true }
        }
        if failed { throw DicomAuditError.sinkUnavailable }
    }
}

/// A line of the spool: the event, with one more key once the local sinks have it. A line without that key, as earlier
/// versions wrote every one, goes to every sink.
private struct SpooledAuditEvent: Encodable {
    private struct Marker: Codable { var recordedLocally: Bool? }

    let event: DicomAuditEvent
    var isRecordedLocally: Bool

    init(event: DicomAuditEvent, isRecordedLocally: Bool) {
        self.event = event
        self.isRecordedLocally = isRecordedLocally
    }

    init(line: Data) throws {
        event = try DicomAuditMessageJSON.decode(line)
        isRecordedLocally = try JSONDecoder().decode(Marker.self, from: line).recordedLocally ?? false
    }

    func encode(to encoder: any Encoder) throws {
        try event.encode(to: encoder)
        if isRecordedLocally { try Marker(recordedLocally: true).encode(to: encoder) }
    }

    func line() throws -> Data { try DicomWebhookCanonicalJSON.encode(self) + Data([10]) }
}

public actor DicomInMemoryAuditSink: DicomAuditSink {
    public private(set) var events: [DicomAuditEvent] = []
    public init() {}
    public func record(_ event: DicomAuditEvent) { events.append(DicomAuditPHIMinimizer.minimize(event)) }
    public func flush() {}
}
public actor DicomFileAuditSink: DicomAuditSink {
    private let url: URL
    private let fileSystem: any DicomAuditFileSystem
    public init(url: URL, fileSystem: any DicomAuditFileSystem = DicomAuditLocalFileSystem()) {
        self.url = url; self.fileSystem = fileSystem
    }
    public func record(_ event: DicomAuditEvent) throws {
        var data = try DicomAuditMessageJSON.encode(event); data.append(10)
        try fileSystem.append(data, to: url, maxBytes: .max)
    }
    public func flush() {} // Every record is fsynced before returning.
}
