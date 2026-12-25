//
//  DicomTerminologyCode.swift
//  DicomData
//
//  One coded term of a PS3.16 table: a context group member or a Table L-1 row.
//

import Foundation

/// One coded term of a PS3.16 table: a context group member or a Table L-1 row.
public struct DicomTerminologyCode: Equatable, Hashable, Sendable {
    public let scheme: String
    public let value: String
    public let meaning: String
    /// Coding Scheme Version (0008,0103), when the table gives one.
    public let schemeVersion: String?

    public init(scheme: String, value: String, meaning: String, schemeVersion: String? = nil) {
        self.scheme = scheme
        self.value = value
        self.meaning = meaning
        self.schemeVersion = schemeVersion
    }
}
