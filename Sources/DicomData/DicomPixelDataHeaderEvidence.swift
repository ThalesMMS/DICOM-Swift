//
//  DicomPixelDataHeaderEvidence.swift
//  DicomData
//
//  Original encoded Pixel Data header, captured only by the validation traversal. No sample bytes
//  or instance identifiers are retained. Length includes any value-field padding.
//
//  Thales Matheus Mendonça Santos — September 2026
//

/// Original encoded Pixel Data header, captured only by the validation traversal.
/// No sample bytes or instance identifiers are retained. Length includes any value-field padding.
public struct DicomPixelDataHeaderEvidence: Equatable, Sendable {
    public let path: [DicomValidationReport.PathComponent]
    public let vr: DicomVR
    /// UInt32.max denotes undefined length, not a native byte count.
    public let valueLength: UInt32
    /// Byte offset of the value field within the validated dataset bytes.
    public let valueOffset: Int
    /// Number of payload fragments visited when skipping encapsulated root Pixel Data.
    /// Excludes the Basic Offset Table. `dataSetLocatingPixelData` counts them also when an encapsulated transfer
    /// syntax has the items under a defined length. Native data and header-only evidence have no count.
    public internal(set) var fragmentCount: Int?
}
