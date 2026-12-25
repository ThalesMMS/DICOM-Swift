//
//  DicomAuditRecorderTests.swift
//  DicomCoreTests
//
//  Checks durable audit JSON output and propagation of spool-capacity and filesystem failures.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

private actor RecoveringAuditSink: DicomAuditSink {
    var fails = true
    var events: [DicomAuditEvent] = []
    func recover() { fails = false }
    func record(_ event: DicomAuditEvent) throws {
        if fails { throw DicomAuditError.sinkUnavailable }; events.append(event)
    }
    func flush() throws { if fails { throw DicomAuditError.sinkUnavailable } }
}
private struct FailingAuditFileSystem: DicomAuditFileSystem {
    func read(_ url: URL) throws -> Data { throw DicomAuditError.fileSystemFailure }
    func append(_ data: Data, to url: URL, maxBytes: Int64) throws { throw DicomAuditError.fileSystemFailure }
    func replace(_ url: URL, with data: Data) throws { throw DicomAuditError.fileSystemFailure }
}
/// A destination that never answers until it is released.
private actor RemoteAuditSink: DicomAuditSink {
    nonisolated var isRemote: Bool { true }
    private(set) var isBlocked: Bool
    private(set) var attempts = 0
    private(set) var events: [DicomAuditEvent] = []
    init(isBlocked: Bool) { self.isBlocked = isBlocked }
    func release() { isBlocked = false }
    func record(_ event: DicomAuditEvent) async throws {
        attempts += 1
        if isBlocked { try await Task.sleep(for: .milliseconds(50)); throw DicomAuditError.timeout }
        events.append(event)
    }
    func flush() {}
}
/// Memory instead of the disk, counting the rewrites.
private final class CountingAuditFileSystem: DicomAuditFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var contents = Data()
    private var replacements = 0
    private var readable = true
    var data: Data { lock.withLock { contents } }
    var replaceCount: Int { lock.withLock { replacements } }
    init(_ contents: Data = Data()) { self.contents = contents }
    func setReadable(_ value: Bool) { lock.withLock { readable = value } }
    func read(_ url: URL) throws -> Data {
        guard lock.withLock({ readable }) else { throw DicomAuditError.fileSystemFailure }
        return data
    }
    func append(_ data: Data, to url: URL, maxBytes: Int64) throws { lock.withLock { contents += data } }
    func replace(_ url: URL, with data: Data) throws { lock.withLock { contents = data; replacements += 1 } }
}
final class DicomAuditRecorderTests: XCTestCase, @unchecked Sendable {
    func event() -> DicomAuditEvent { DicomAuditMessages.dicomInstancesAccessed(principal: nil,
        context: .init(protocol: .local, at: Date(timeIntervalSince1970: 0)), resources: [.init(kind: .study, id: "1.2.3")]) }
    func test_failClosedThrows_andBestEffortCounts() async throws {
        let sink = RecoveringAuditSink()
        let closed = DicomAuditRecorder(sinks: [sink], policy: .failClosed)
        do { try await closed.record(event()); XCTFail("must abort") }
        catch { XCTAssertEqual(error as? DicomAuditError, .sinkUnavailable) }
        let best = DicomAuditRecorder(sinks: [sink], policy: .bestEffort)
        try await best.record(event())
        let stats = await best.stats(); XCTAssertEqual(stats.dropped, 1); XCTAssertEqual(stats.sinkFailures, 1)
        let empty = DicomAuditRecorder(sinks: [], policy: .failClosed)
        do { try await empty.record(event()); XCTFail("no sink") } catch { XCTAssertEqual(error as? DicomAuditError, .sinkUnavailable) }
    }
    func test_spoolPersistsAndDrainsAfterRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sink = RecoveringAuditSink()
        let recorder = DicomAuditRecorder(sinks: [sink], policy: .spool(directory: directory, maxBytes: 100000))
        try await recorder.record(event()); try await recorder.record(event())
        let url = directory.appendingPathComponent("audit.jsonl")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.split(separator: 10).count, 2)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        await sink.recover()
        // A fresh recorder can recover the durable journal after restart.
        let restarted = DicomAuditRecorder(sinks: [sink], policy: .spool(directory: directory, maxBytes: 100000))
        try await restarted.drainSpool()
        XCTAssertTrue(try Data(contentsOf: url).isEmpty)
        let events = await sink.events; XCTAssertEqual(events, [event(), event()])
        let stats = await restarted.stats(); XCTAssertEqual(stats.drained, 2)
    }
    func test_spoolFullAndFilesystemFailure_propagate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (fs, maximum, expected) in [(DicomAuditLocalFileSystem() as any DicomAuditFileSystem, Int64(1), DicomAuditError.spoolFull),
                                       (FailingAuditFileSystem() as any DicomAuditFileSystem, Int64(100000), .fileSystemFailure)] {
            let recorder = DicomAuditRecorder(sinks: [RecoveringAuditSink()], policy: .spool(directory: directory, maxBytes: maximum), fileSystem: fs)
            do { try await recorder.record(event()); XCTFail("durability failure") }
            catch { XCTAssertEqual(error as? DicomAuditError, expected) }
        }
    }
    private func study(_ number: Int) -> DicomAuditEvent {
        DicomAuditMessages.dicomInstancesAccessed(principal: nil,
            context: .init(protocol: .local, at: Date(timeIntervalSince1970: 0)),
            resources: [.init(kind: .study, id: "1.2.\(number)")])
    }
    private func waitUntil(_ condition: () async -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", line: line)
    }

    func test_spoolWithABlockedRemoteSink_recordsWithoutWaitingAndOnceLocally() async throws {
        let local = DicomInMemoryAuditSink()
        let remote = RemoteAuditSink(isBlocked: true)
        let fs = CountingAuditFileSystem()
        let recorder = DicomAuditRecorder(sinks: [local, remote],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000), fileSystem: fs)

        for number in 1...3 { try await recorder.record(study(number)) }

        let untouched = await remote.attempts
        XCTAssertEqual(untouched, 0, "record leaves the remote sink to the drain")
        XCTAssertEqual(fs.data.split(separator: 10).count, 3, "the queue is durable when record returns")
        for _ in 0..<3 {
            do { try await recorder.drainSpool(); XCTFail("blocked") }
            catch { XCTAssertEqual(error as? DicomAuditError, .sinkUnavailable) }
        }
        await remote.release()
        // The queue and what it says of the local sinks outlive the recorder.
        let reopened = DicomAuditRecorder(sinks: [local, remote],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000), fileSystem: fs)
        try await reopened.drainSpool()
        let delivered = await remote.events, recorded = await local.events
        XCTAssertEqual(delivered, (1...3).map(study))
        XCTAssertEqual(recorded, (1...3).map(study), "each event once, whatever the attempts")
        XCTAssertTrue(fs.data.isEmpty)
    }

    func test_backgroundDrain_deliversAfterRecovery_andWhatIsRecordedMeanwhile() async throws {
        let local = DicomInMemoryAuditSink()
        let remote = RemoteAuditSink(isBlocked: true)
        let fs = CountingAuditFileSystem()
        let recorder = DicomAuditRecorder(sinks: [local, remote],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000), fileSystem: fs,
            drainRetryDelay: .milliseconds(10))
        await recorder.startDraining()
        try await recorder.record(study(1))
        try await waitUntil { await remote.attempts > 0 }
        try await recorder.record(study(2))
        await remote.release()
        try await recorder.record(study(3))

        try await waitUntil { await remote.events.count == 3 && fs.data.isEmpty }
        let delivered = await remote.events, recorded = await local.events
        XCTAssertEqual(delivered, (1...3).map(study))
        XCTAssertEqual(recorded, (1...3).map(study))
        await recorder.stopDraining()
        try await recorder.record(study(4))
        XCTAssertEqual(fs.data.split(separator: 10).count, 1, "a stopped recorder only keeps the event")
    }

    /// Lines as earlier versions wrote them: only the event.
    func test_drainOfAnEarlierSpool_sendsEveryLineAndRewritesTheFileByBatch() async throws {
        let count = 5 * DicomAuditRecorder.drainBatchSize + 7
        var earlier = Data()
        for number in 0..<count { earlier += try DicomAuditMessageJSON.encode(study(number)) + Data([10]) }
        let fs = CountingAuditFileSystem(earlier)
        let local = DicomInMemoryAuditSink()
        let remote = RemoteAuditSink(isBlocked: false)
        let recorder = DicomAuditRecorder(sinks: [local, remote],
            policy: .spool(directory: .temporaryDirectory, maxBytes: .max), fileSystem: fs)

        try await recorder.drainSpool()

        let delivered = await remote.events, recorded = await local.events
        XCTAssertEqual(delivered, (0..<count).map(study))
        XCTAssertEqual(recorded, (0..<count).map(study))
        XCTAssertTrue(fs.data.isEmpty)
        XCTAssertLessThanOrEqual(fs.replaceCount, 12, "two rewrites for each batch, not one for each event")
    }

    func test_unreadableSpool_isReportedByTheBackgroundDrain() async throws {
        let recorder = DicomAuditRecorder(sinks: [DicomInMemoryAuditSink()],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000),
            fileSystem: CountingAuditFileSystem(Data("not an event\n".utf8)))
        await recorder.startDraining()
        try await waitUntil { do { try await recorder.checkSpool(); return false } catch { return true } }
    }

    /// A locked device cannot read the file, for example; nothing else is wrong once it can.
    func test_spoolReadableAgain_isNoLongerReportedWhileTheRemoteSinkIsBlocked() async throws {
        let remote = RemoteAuditSink(isBlocked: true)
        let fs = CountingAuditFileSystem()
        fs.setReadable(false)
        let recorder = DicomAuditRecorder(sinks: [DicomInMemoryAuditSink(), remote],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000), fileSystem: fs,
            drainRetryDelay: .milliseconds(10))
        await recorder.startDraining()
        try await recorder.record(study(1))
        try await waitUntil { do { try await recorder.checkSpool(); return false } catch { return true } }

        fs.setReadable(true)

        try await recorder.checkSpool()
        let undelivered = await remote.events
        XCTAssertEqual(undelivered, [])
        await remote.release()
        try await waitUntil { await remote.events == [self.study(1)] && fs.data.isEmpty }
        await recorder.stopDraining()
    }

    func test_deliverImmediately_reportsABlockedSinkWhateverThePolicy() async throws {
        let recorder = DicomAuditRecorder(sinks: [RemoteAuditSink(isBlocked: true)],
            policy: .spool(directory: .temporaryDirectory, maxBytes: 100000), fileSystem: CountingAuditFileSystem())
        do { try await recorder.deliverImmediately(event()); XCTFail("blocked") }
        catch { XCTAssertEqual(error as? DicomAuditError, .sinkUnavailable) }
    }

    func test_fileSinkWritesCanonicalDurableJSONLine() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("events.jsonl")
        let sink = DicomFileAuditSink(url: url)
        try await sink.record(event()); await sink.flush()
        XCTAssertEqual(try Data(contentsOf: url), try DicomAuditMessageJSON.encode(event()) + Data([10]))
    }
}
