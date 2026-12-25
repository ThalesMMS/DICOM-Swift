//
//  DicomContextGroup.swift
//  DicomData
//
//  One PS3.16 Annex B context group as its table states it.
//

import Foundation

/// One PS3.16 Annex B context group as its table states it. `codes` are the group's own rows; the groups it
/// includes are named in `includes` and resolved by `DicomTerminology.codes(inContextGroup:)`.
public struct DicomContextGroup: Equatable, Sendable {
    public let cid: Int
    public let keyword: String
    public let name: String
    public let isExtensible: Bool
    public let uid: String
    public let codes: [DicomTerminologyCode]
    public let includes: [Int]

    public init(cid: Int, keyword: String, name: String, isExtensible: Bool, uid: String = "",
                codes: [DicomTerminologyCode], includes: [Int] = []) {
        self.cid = cid
        self.keyword = keyword
        self.name = name
        self.isExtensible = isExtensible
        self.uid = uid
        self.codes = codes
        self.includes = includes
    }
}
