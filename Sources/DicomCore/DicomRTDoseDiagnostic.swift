//
//  DicomRTDoseDiagnostic.swift
//  DicomCore
//
//  PHI-free dose parser findings; DVH indexes are zero-based sequence indexes.
//
//  Thales Matheus Mendonça Santos — September 2026
//

/// PHI-free dose parser findings; DVH indexes are zero-based sequence indexes.
public struct DicomRTDoseDiagnostic: Equatable, Sendable {
    public enum Code: String, Sendable {
        case offsetsCountMismatch
        case nonMonotonicOffsets
        case signedNonErrorDose
        case dvhDataCountMismatch
        case dvhReferencedROIInvalid
        case absoluteZNonTransverseOrientation
        /// The grid went through lossy compression, so its values are not the ones that were calculated.
        case lossyPixelData
    }

    public let code: Code
    public let message: String
    public let dvhIndex: Int?

    public init(code: Code, dvhIndex: Int? = nil) {
        self.code = code
        self.message = code.rawValue
        self.dvhIndex = dvhIndex
    }
}
