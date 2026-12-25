//
//  DicomCodedConcept.swift
//  DicomObjects
//
//  Represents a DICOM coded concept with its coding scheme, value, and display meaning.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import DicomData

public struct DicomCodedConcept: Equatable, Hashable, Sendable {
    public let codeValue: String
    public let codingSchemeDesignator: String
    public let codeMeaning: String?
    public let codingSchemeVersion: String?

    public init(codeValue: String, codingSchemeDesignator: String, codeMeaning: String? = nil, codingSchemeVersion: String? = nil) {
        self.codeValue = codeValue.dicomNonEmptyValue ?? codeValue
        self.codingSchemeDesignator = codingSchemeDesignator.dicomNonEmptyValue ?? codingSchemeDesignator
        self.codingSchemeVersion = codingSchemeVersion
        self.codeMeaning = codeMeaning?.dicomNonEmptyValue
    }

    /// The designator given to a URN Code Value that states no Coding Scheme Designator, which it may leave out. It is
    /// never written.
    public static let urnCodingSchemeDesignator = "URN"

    /// The code is in one of Code Value, Long Code Value and URN Code Value (PS3.3 8.8).
    package init?(dataSet: DicomDataSet) {
        let urn = dataSet.string(for: 0x00080120)?.dicomNonEmptyValue
        let designated = dataSet.string(for: .codeValue)?.dicomNonEmptyValue
            ?? dataSet.string(for: 0x00080119)?.dicomNonEmptyValue
        let codingScheme = dataSet.string(for: .codingSchemeDesignator)?.dicomNonEmptyValue
            ?? (designated == nil ? Self.urnCodingSchemeDesignator : nil)
        guard let codeValue = designated ?? urn, let codingScheme else { return nil }
        self.init(
            codeValue: codeValue,
            codingSchemeDesignator: codingScheme,
            codeMeaning: dataSet.string(for: .codeMeaning),
            codingSchemeVersion: codingScheme == Self.urnCodingSchemeDesignator ? nil : dataSet.string(for: 0x00080103)
        )
    }

    /// The code and its scheme as attributes of a code sequence item: a URN or URL in URN Code Value, another code of
    /// more than 16 characters in Long Code Value, and the rest in Code Value.
    package var codeElements: [DicomDataElement] {
        let isLong = codeValue.unicodeScalars.count > 16
        let isURN = codingSchemeDesignator == Self.urnCodingSchemeDesignator
            || codeValue.lowercased().hasPrefix("urn:") || codeValue.contains("://")
            // A short code can have a colon of its own.
            || isLong && codeValue.range(of: "\\A[A-Za-z][A-Za-z0-9+.-]*:[^\\s]+\\z", options: .regularExpression) != nil
        let value = DicomDataElement(
            tag: isURN ? 0x00080120 : isLong ? 0x00080119 : 0x00080100, vr: isURN ? .UR : isLong ? .UC : .SH,
            value: .strings([codeValue])
        )
        guard codingSchemeDesignator != Self.urnCodingSchemeDesignator else { return [value] }
        return [value, DicomDataElement(tag: 0x00080102, vr: .SH, value: .strings([codingSchemeDesignator]))]
    }
}

private extension String {
    var dicomNonEmptyValue: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return trimmed.isEmpty ? nil : trimmed
    }
}
