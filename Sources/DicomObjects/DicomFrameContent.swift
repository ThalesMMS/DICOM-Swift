//
//  DicomFrameContent.swift
//  DicomObjects
//
//  Frame Content Functional Group values used for spatial and temporal ordering.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Frame Content Functional Group values used for spatial and temporal ordering.
public struct DicomFrameContent: Equatable, Sendable {
    public let dimensionIndexValues: [Int]
    public let stackID: String?
    public let inStackPositionNumber: Int?
    public let temporalPositionIndex: Int?
    public let frameAcquisitionNumber: Int?

    public init(
        dimensionIndexValues: [Int],
        stackID: String?,
        inStackPositionNumber: Int?,
        temporalPositionIndex: Int?,
        frameAcquisitionNumber: Int?
    ) {
        self.dimensionIndexValues = dimensionIndexValues
        self.stackID = stackID
        self.inStackPositionNumber = inStackPositionNumber
        self.temporalPositionIndex = temporalPositionIndex
        self.frameAcquisitionNumber = frameAcquisitionNumber
    }
}
