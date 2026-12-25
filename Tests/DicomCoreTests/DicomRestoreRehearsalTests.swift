//
//  DicomRestoreRehearsalTests.swift
//  DicomCoreTests
//
//  Checks restored SOP identity, reopening of every object, and optional rehearsal cleanup.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomRestoreRehearsalTests: XCTestCase {
    @MainActor
    func test_nonEmptyDirectory_refusedWithoutRemovingContents() async throws {
        let fixture = try BackupFixture()
        defer { fixture.cleanup() }
        do {
            _ = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory, from: fixture.destination,
                into: fixture.source.root, removeAfter: true)
            XCTFail("Expected refusal")
        } catch { XCTAssertEqual(error as? DicomStorageProviderError, .destinationExists) }
        XCTAssertTrue(try fixture.fs.exists(fixture.source.root.appendingPathComponent("object0.dcm")))
    }

    @MainActor
    func test_differentSOPInstance_failsWithIdentityReason() async throws {
        let fixture = try BackupFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.copy()
        try BackupFixture.part10(sop: "2.25.99999").write(to: fixture.destination.root.appendingPathComponent("object0.dcm"))
        let report = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory,
            from: fixture.destination, into: fixture.root.appendingPathComponent("rehearsal"))
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.failed.map(\.objectKey), ["object0.dcm"])
        XCTAssertTrue(report.failed[0].reason.contains("identity"))
    }

    @MainActor
    func test_validRestore_reopensEveryObjectAndOptionalCleanup() async throws {
        let fixture = try BackupFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.copy()
        let into = fixture.root.appendingPathComponent("rehearsal")
        let report = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory,
            from: fixture.destination, into: into)
        XCTAssertEqual(report.status, .ok)
        XCTAssertEqual(report.reopened, 2)
        let ref = fixture.inventory.objects[0].references
        let file = into.appendingPathComponent("\(ref.studyInstanceUID)/\(ref.seriesInstanceUID)/\(ref.sopInstanceUID).dcm")
        XCTAssertEqual(try fixture.fs.checksum(file), fixture.inventory.objects[0].sha256)
        let transient = fixture.root.appendingPathComponent("transient")
        _ = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory,
            from: fixture.destination, into: transient, removeAfter: true)
        XCTAssertFalse(try fixture.fs.exists(transient))
    }

    /// Neither the provider going away nor a file it cannot read is a fault of the backup; an object it does not have is.
    @MainActor
    func test_objectThatCannotBeRead_endsTheRehearsal_andAMissingOneFailsIt() async throws {
        let fixture = try BackupFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.copy()
        let object = fixture.destination.root.appendingPathComponent("object0.dcm")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: object.path)
        do {
            _ = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory, from: fixture.destination,
                into: fixture.root.appendingPathComponent("unreadable"))
            XCTFail("Rehearsed an object that cannot be read")
        } catch DicomStorageProviderError.io {}

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: object.path)
        try FileManager.default.removeItem(at: object)
        let report = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory, from: fixture.destination,
            into: fixture.root.appendingPathComponent("missing"))
        XCTAssertEqual(report.failed.map(\.objectKey), ["object0.dcm"])

        try FileManager.default.removeItem(at: fixture.destination.root)
        do {
            _ = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory, from: fixture.destination,
                into: fixture.root.appendingPathComponent("away"))
            XCTFail("Rehearsed from a provider that is away")
        } catch DicomStorageProviderError.unreachable {}
    }

    /// On a network volume every read of the content is a transfer.
    @MainActor
    func test_rehearsal_readsEachObjectOnceAtTheDestination() async throws {
        let fixture = try BackupFixture()
        defer { fixture.cleanup() }
        _ = try await fixture.copy()
        let root = fixture.destination.root
        let providers: [(ReadCountingFileSystem) -> any DicomStorageProvider] = [
            { DicomLocalDiskProvider(id: "disk", root: root, fileSystem: $0) },
            { DicomNetworkVolumeProvider(id: "network", root: root, fileSystem: $0) },
            { DicomObjectStoreProvider(id: "objects", store: DicomDirectoryObjectStore(root: root, fileSystem: $0)) }
        ]
        for makeProvider in providers {
            let fileSystem = ReadCountingFileSystem()
            let provider = makeProvider(fileSystem)
            let report = try await DicomRestoreRehearsal().rehearse(inventory: fixture.inventory, from: provider,
                into: fixture.root.appendingPathComponent("rehearsal-" + provider.id))
            XCTAssertEqual(report.reopened, 2, provider.id)
            // The restored files are read too, under other names.
            XCTAssertEqual(fileSystem.readNames.filter { $0.hasPrefix("object") && $0.hasSuffix(".dcm") }.sorted(),
                           ["object0.dcm", "object1.dcm"], provider.id)
        }
    }

    @MainActor
    func test_sameUIDRepresentations_restoreAlongsideOriginal() async throws {
        let fixture = try BackupFixture(count: 1)
        defer { fixture.cleanup() }
        let original = try XCTUnwrap(fixture.inventory.objects.first)
        let file = fixture.source.root.appendingPathComponent(original.sourceLocator)
        let reference = try DicomObjectReference.read(from: file, role: .representation)
        let inventory = DicomBackupInventory(producer: "tests", objects: [original] + ["rep-a", "rep-b"].map {
            .init(objectKey: $0, sourceLocator: original.sourceLocator, byteCount: original.byteCount,
                sha256: original.sha256, references: reference)
        })
        let copied = try await DicomBackupCopier().copy(inventory: inventory, from: fixture.source,
                                                       to: fixture.destination)
        XCTAssertEqual(copied.copied.count, 3)
        XCTAssertTrue(copied.failed.isEmpty)
        let into = fixture.root.appendingPathComponent("rehearsal")
        let report = try await DicomRestoreRehearsal().rehearse(inventory: inventory,
            from: fixture.destination, into: into)
        XCTAssertEqual(report.status, .ok)
        XCTAssertEqual(report.reopened, 3)
        XCTAssertTrue(report.failed.isEmpty)
        let enumeration = try XCTUnwrap(FileManager.default.enumerator(at: into, includingPropertiesForKeys: nil))
        let restored = enumeration.compactMap { $0 as? URL }.filter { $0.pathExtension == "dcm" }
        XCTAssertEqual(restored.count, 3)
        for restoredFile in restored {
            XCTAssertEqual(try Data(contentsOf: restoredFile), try Data(contentsOf: file))
            XCTAssertEqual(try DicomObjectReference.read(from: restoredFile).sopInstanceUID,
                           original.references.sopInstanceUID)
        }
    }

    /// Inventories already written keep the catalog's ID of a divided or gathered series.
    @MainActor
    func test_catalogSeriesIDsInAnInventory_areRehearsedAgainstTheFiles() async throws {
        let study = "2.25.23571", series = "2.25.23572", absorbedStudy = "2.25.23579"
        for id in ["\(series)#echo1", "\(series)#te2.46", "\(series)#phase3", "\(series)#2.25.23570",
                   "\(study)#localizers", "\(study)#projections",
                   "\(absorbedStudy)#localizers", "\(absorbedStudy)#projections#PA"] {
            let report = try await rehearse { .init(studyInstanceUID: $0.studyInstanceUID, seriesInstanceUID: id,
                sopInstanceUID: $0.sopInstanceUID, sopClassUID: $0.sopClassUID, role: $0.role) }
            XCTAssertEqual(report.status, .ok, "\(id): \(report.failed)")
        }
    }

    @MainActor
    func test_anotherIdentityInAnInventory_stillFails() async throws {
        let divided = "2.25.23572#echo1"
        let references: [(DicomObjectReference) -> DicomObjectReference] = [
            { .init(studyInstanceUID: $0.studyInstanceUID, seriesInstanceUID: "2.25.1", sopInstanceUID: $0.sopInstanceUID,
                    sopClassUID: $0.sopClassUID) },
            { .init(studyInstanceUID: $0.studyInstanceUID, seriesInstanceUID: "2.25.1#echo1",
                    sopInstanceUID: $0.sopInstanceUID, sopClassUID: $0.sopClassUID) },
            { .init(studyInstanceUID: "2.25.1", seriesInstanceUID: divided, sopInstanceUID: $0.sopInstanceUID,
                    sopClassUID: $0.sopClassUID) },
            { .init(studyInstanceUID: "2.25.1", seriesInstanceUID: "2.25.1#localizers",
                    sopInstanceUID: $0.sopInstanceUID, sopClassUID: $0.sopClassUID) },
            { .init(studyInstanceUID: $0.studyInstanceUID, seriesInstanceUID: divided, sopInstanceUID: "2.25.1",
                    sopClassUID: $0.sopClassUID) },
            { .init(studyInstanceUID: $0.studyInstanceUID, seriesInstanceUID: divided, sopInstanceUID: $0.sopInstanceUID,
                    sopClassUID: "1.2.840.10008.5.1.4.1.1.2") }
        ]
        for (index, reference) in references.enumerated() {
            let report = try await rehearse(naming: reference)
            XCTAssertEqual(report.failed.count, 1, "\(index)")
            XCTAssertTrue(report.failed.first?.reason.contains("identity") == true, "\(index)")
        }
    }

    /// Rehearses the copy of one intact object that the inventory names with `reference`.
    @MainActor
    private func rehearse(
        naming reference: (DicomObjectReference) -> DicomObjectReference
    ) async throws -> DicomRestoreRehearsal.RehearsalReport {
        let fixture = try BackupFixture(count: 1)
        defer { fixture.cleanup() }
        let inventory = DicomBackupInventory(producer: "tests", objects: fixture.inventory.objects.map {
            .init(objectKey: $0.objectKey, sourceLocator: $0.sourceLocator, byteCount: $0.byteCount, sha256: $0.sha256,
                  references: reference($0.references))
        })
        _ = try await DicomBackupCopier().copy(inventory: inventory, from: fixture.source, to: fixture.destination)
        return try await DicomRestoreRehearsal().rehearse(inventory: inventory, from: fixture.destination,
            into: fixture.root.appendingPathComponent("rehearsal"))
    }
}
