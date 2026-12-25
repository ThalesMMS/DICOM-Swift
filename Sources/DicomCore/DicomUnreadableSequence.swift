//
//  DicomUnreadableSequence.swift
//  DicomCore
//
//  A sequence of a decoded file whose value could not be parsed whole.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// A top-level sequence that `DCMDecoder.dataSet` gives without items because its value could not be parsed
/// whole, with the parser's reason (issue #3438).
public struct DicomUnreadableSequence: Sendable, Equatable {
    public let tag: Int
    public let reason: String

    public init(tag: Int, reason: String) {
        self.tag = tag
        self.reason = reason
    }
}
