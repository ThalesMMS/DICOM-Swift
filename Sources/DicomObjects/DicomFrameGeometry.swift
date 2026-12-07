//
//  DicomFrameGeometry.swift
//  DicomObjects
//
//  Resolved frame geometry suitable for volume, MPR, and cine consumers.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import simd

/// Resolved frame geometry suitable for volume, MPR, and cine consumers.
public struct DicomFrameGeometry: Equatable, Sendable {
    public let frameIndex: Int
    public let imagePositionPatient: SIMD3<Double>?
    public let imageOrientationPatient: DicomPlaneOrientation?
    public let pixelMeasures: DicomPixelMeasures?
    public let frameContent: DicomFrameContent?
    public let sourceImageReferences: [DicomSourceImageReference]

    public init(
        frameIndex: Int,
        imagePositionPatient: SIMD3<Double>? = nil,
        imageOrientationPatient: DicomPlaneOrientation? = nil,
        pixelMeasures: DicomPixelMeasures? = nil,
        frameContent: DicomFrameContent? = nil,
        sourceImageReferences: [DicomSourceImageReference] = []
    ) {
        self.frameIndex = frameIndex
        self.imagePositionPatient = imagePositionPatient
        self.imageOrientationPatient = imageOrientationPatient
        self.pixelMeasures = pixelMeasures
        self.frameContent = frameContent
        self.sourceImageReferences = sourceImageReferences
    }

    /// The geometry the resolved macros of one frame give it; nil when the frame has none of them.
    package init?(frameIndex: Int, groups: DicomFrameGeometryGroups) {
        guard groups.planePosition != nil ||
              groups.planeOrientation != nil ||
              groups.pixelMeasures != nil ||
              groups.frameContent != nil ||
              groups.derivationImage != nil else {
            return nil
        }

        self.frameIndex = frameIndex
        self.imagePositionPatient = groups.planePosition?.imagePositionPatient
        self.imageOrientationPatient = groups.planeOrientation
        self.pixelMeasures = groups.pixelMeasures
        self.frameContent = groups.frameContent
        self.sourceImageReferences = groups.derivationImage?.sourceImages ?? []
    }

    public var positionAlongNormal: Double? {
        guard let position = imagePositionPatient,
              let normal = imageOrientationPatient?.normal else {
            return nil
        }
        return simd_dot(position, normal)
    }
}
