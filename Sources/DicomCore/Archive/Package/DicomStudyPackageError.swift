//
//  DicomStudyPackageError.swift
//  DicomCore
//
//  Shared portable path rules, including collisions on case-insensitive filesystems.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public enum DicomStudyPackageError: Error, Equatable, Sendable {
    case destinationExists
    case invalidRelativePath(String), duplicateRelativePath(String), reservedName(String), unreadableMember(String)
    case limitExceeded(DicomArchiveLimits.Kind)
    case manifestMissing, manifestNotFirst, manifestInvalid(String), unsupportedFormatVersion(Int)
    case entryMissing(String), unexpectedEntry(String), symlinkEntry(String), sizeMismatch(String)
    case checksumMismatch(String), corruptArchive(String), cancelled, directoryBuildFailed(String)
}

/// Shared portable path rules, including collisions on case-insensitive filesystems.
internal enum StudyPackagePath {
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    static func validate(_ path: String, limits: DicomArchiveLimits) throws {
        guard path.utf8.count <= limits.maxPathLength else { throw DicomStudyPackageError.limitExceeded(.pathLength) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw DicomStudyPackageError.invalidRelativePath(path)
        }
    }

    /// The paths accepted so far, as the files they are and the folders they need. A path that is already either one,
    /// or that has a file as a folder of its own, is a collision. Each path costs its depth, not the paths before it.
    struct Index {
        private var files: Set<String>
        private var folders: Set<String> = []

        /// `reserved` are keys of files at the root.
        init(reserved: Set<String> = []) { files = reserved }

        mutating func insert(_ path: String, limits: DicomArchiveLimits) throws {
            try StudyPackagePath.validate(path, limits: limits)
            let normalized = StudyPackagePath.key(path)
            guard !files.contains(normalized), !folders.contains(normalized) else {
                throw DicomStudyPackageError.duplicateRelativePath(path)
            }
            var added: [String] = []
            var rest = normalized[...]
            while let slash = rest.lastIndex(of: "/") {
                rest = rest[..<slash]
                let folder = String(rest)
                // A known folder was checked with all those above it.
                if folders.contains(folder) { break }
                guard !files.contains(folder) else { throw DicomStudyPackageError.duplicateRelativePath(path) }
                added.append(folder)
            }
            folders.formUnion(added)
            files.insert(normalized)
        }
    }
}
