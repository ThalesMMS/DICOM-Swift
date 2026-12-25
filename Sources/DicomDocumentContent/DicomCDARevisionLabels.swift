//
//  DicomCDARevisionLabels.swift
//  DicomDocumentContent
//
//  The words that mark text a revised CDA narrative deleted or inserted.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

public struct DicomCDARevisionLabels: Equatable, Sendable {
    public let deleted: String
    public let inserted: String

    public init(deleted: String = "Deleted", inserted: String = "Inserted") {
        self.deleted = deleted
        self.inserted = inserted
    }
}
