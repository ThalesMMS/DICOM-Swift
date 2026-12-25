//
//  DicomBackupVerifier.swift
//  DicomCore
//
//  Verifies backup representations against their recorded lengths and content hashes.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public actor DicomBackupVerifier {
    public struct VerifyReport: Sendable {
        public enum Status: String, Sendable { case verified, failed }
        public let verifiedObjects: Int
        public let mismatched: [String]
        public let missing: [String]
        public let unexpected: [String]
        public let inventoryID: String
        public let destinationProviderID: String
        let inventorySHA256: String
        let bytes: Int64
        public var status: Status {
            mismatched.isEmpty && missing.isEmpty && unexpected.isEmpty ? .verified : .failed
        }
    }
    public init() {}
    /// The provider root is the inventory's destination prefix. Each object is read there once. Throws
    /// `.unreachable` when the provider is lost on the way, and `.io` when an object cannot be read or `scratch` has no
    /// space for it, which say nothing about the objects. Only bytes that were read and differ are a mismatch.
    public func verify(inventory: DicomBackupInventory, at destination: any DicomStorageProvider,
                       scratch: URL, isCancelled: @Sendable () -> Bool = { false }) async throws -> VerifyReport {
        try inventory.validate()
        let fs = DicomLocalIngestFileSystem()
        let work = scratch.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(work)
        defer { try? fs.remove(work) }
        var verified = 0
        var mismatched: [String] = []
        var missing: [String] = []
        let inventorySHA256 = try inventory.inventorySHA256
        let files = inventory.objects.map {
            (objectKey: $0.objectKey, byteCount: $0.byteCount, sha256: $0.sha256)
        } + [(objectKey: DicomBackupInventory.fileName, byteCount: Int64(try inventory.encode().count),
              sha256: inventorySHA256)]
        for object in files {
            try StoragePath.checkCancellation(isCancelled)
            let temp = work.appendingPathComponent(UUID().uuidString)
            defer { try? fs.remove(temp) }
            do {
                _ = try await destination.get(object.objectKey, to: temp, expectedSHA256: object.sha256,
                                              isCancelled: isCancelled)
                let info = try StoragePath.info(temp, locator: object.objectKey, fileSystem: fs)
                guard info.byteCount == object.byteCount, info.sha256 == object.sha256 else {
                    throw DicomStorageProviderError.integrity(object.objectKey)
                }
                if object.objectKey != DicomBackupInventory.fileName { verified += 1 }
            } catch DicomStorageProviderError.notFound { missing.append(object.objectKey) }
            catch DicomStorageProviderError.integrity { mismatched.append(object.objectKey) }
            catch DicomStudyPackageError.cancelled { throw DicomStorageProviderError.cancelled }
            // A package finds the damage of a member while it reads it.
            catch is DicomStudyPackageError { mismatched.append(object.objectKey) }
            catch { throw StoragePath.mapped(error) }
        }
        let expected = Set(inventory.objects.map(\.objectKey) + [DicomBackupInventory.fileName])
        var unexpected: [String] = []
        for locator in try await destination.listLocators(prefix: "") where !expected.contains(locator)
            && !locator.split(separator: "/").contains(where: { StoragePath.isSystemMetadata(String($0)) }) {
            try StoragePath.checkCancellation(isCancelled)
            if try await destination.exists(locator) { unexpected.append(locator) }
        }
        try StoragePath.checkCancellation(isCancelled)
        return .init(verifiedObjects: verified, mismatched: mismatched, missing: missing,
            unexpected: unexpected.sorted(), inventoryID: inventory.inventoryID,
            destinationProviderID: destination.id, inventorySHA256: inventorySHA256,
            bytes: inventory.bytes)
    }
}
