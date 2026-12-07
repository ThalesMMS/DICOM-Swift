//
//  DicomLabelVolume.swift
//  DicomSEG
//
//  One volume of labels on a regular grid, and the Label Map Segmentation that stores it.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomObjects
import Foundation

/// The grid of a label volume in patient coordinates, in millimetres.
public struct DicomLabelVolumeGeometry: Equatable, Sendable {
    /// Image Position (Patient) of the first plane: the centre of its first voxel.
    public var origin: SIMD3<Double>
    /// Direction cosines of the rows and columns of every plane.
    public var orientation: DicomPlaneOrientation
    /// Pixel Spacing (0028,0030): the distance between rows, then between columns.
    public var pixelSpacing: SIMD2<Double>
    /// The distance from one plane to the next along `orientation.normal`: negative when the planes follow each
    /// other against the normal. A volume read from an object has it positive, or 0 for a single plane whose object
    /// declares no spacing.
    public var spacingBetweenPlanes: Double
    /// Slice Thickness (0018,0050), when it differs from the spacing or the volume has a single plane.
    public var sliceThickness: Double?

    public init(origin: SIMD3<Double>, orientation: DicomPlaneOrientation, pixelSpacing: SIMD2<Double>,
                spacingBetweenPlanes: Double, sliceThickness: Double? = nil) {
        self.origin = origin
        self.orientation = orientation
        self.pixelSpacing = pixelSpacing
        self.spacingBetweenPlanes = spacingBetweenPlanes
        self.sliceThickness = sliceThickness
    }

    /// Image Position (Patient) of plane `index`.
    public func position(ofPlane index: Int) -> SIMD3<Double> {
        let normal = orientation.normal
        let length = (normal * normal).sum().squareRoot()
        guard length > 0 else { return origin }
        return origin + normal * (spacingBetweenPlanes * Double(index) / length)
    }
}

/// What the assembly of a label volume from a segmentation object had to decide.
public enum DicomLabelVolumeDiagnostic: Equatable, Sendable {
    /// Frames were left out: they name no declared segment, or do not hold one plane of the object's size.
    case framesSkipped(count: Int)
    /// A frame has no plane position, orientation or pixel spacing. Without positions the planes follow the order
    /// of the frames; the volume has no geometry.
    case frameGeometryMissing
    /// A frame is not parallel to the first one. The planes are still ordered along the first frame's normal.
    case planesNotParallel
    /// The first voxels of the planes do not lie on one line along the normal: the stack is sheared.
    case planesNotAligned
    /// The distances between successive planes are not multiples of one spacing. The planes are kept in order and
    /// none is filled in; the geometry holds their mean distance.
    case planesNotEvenlySpaced(minimum: Double, maximum: Double)
    /// Planes the object does not store, between the ones it does, were filled with background.
    case missingPlanesFilled(count: Int)
    /// Voxels that more than one segment claims; each kept the highest segment number.
    case overlappingSegments(voxelCount: Int)
    /// A FRACTIONAL object was made binary: a voxel belongs to a segment from this stored value up.
    case fractionalBinarized(threshold: Int)
}

/// Why a label volume cannot be written as a Label Map Segmentation.
public enum DicomLabelVolumeError: Error, Equatable, Sendable {
    /// `labels` does not hold `columns * rows * planes` voxels, or the volume has no voxel.
    case labelCountMismatch(expected: Int, actual: Int)
    /// A Label Map stores the position of every plane.
    case geometryMissing
    /// The planes of a volume with more than one need a spacing that is finite and not zero.
    case invalidPlaneSpacing
    /// `sourceImages` is neither empty nor one entry per plane.
    case sourceImageCountMismatch(planes: Int, actual: Int)
    /// The volume holds a label, background included, that no segment declares.
    case labelWithoutSegment(UInt16)
}

/// One volume of labels: a voxel holds the number of the segment it belongs to.
public struct DicomLabelVolume: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var planes: Int
    /// The labels, plane after plane and row after row within a plane. A volume read from an object holds them in
    /// 8 bits when no label exceeds 255 and in 16 bits otherwise.
    public var labels: DicomLabelmapPlane
    /// Where the grid lies; nil when the object it was read from does not say.
    public var geometry: DicomLabelVolumeGeometry?
    /// The source images of each plane: empty, or one entry per plane.
    public var sourceImages: [[DicomSourceImageReference]]
    /// What reading the volume from an object had to decide; empty for a volume built by the caller.
    public var diagnostics: [DicomLabelVolumeDiagnostic]

    public init(columns: Int, rows: Int, planes: Int, labels: DicomLabelmapPlane,
                geometry: DicomLabelVolumeGeometry? = nil, sourceImages: [[DicomSourceImageReference]] = [],
                diagnostics: [DicomLabelVolumeDiagnostic] = []) {
        self.columns = columns
        self.rows = rows
        self.planes = planes
        self.labels = labels
        self.geometry = geometry
        self.sourceImages = sourceImages
        self.diagnostics = diagnostics
    }

    /// The labels of plane `index`, at the width the volume holds them.
    public func plane(at index: Int) -> DicomLabelmapPlane {
        let range = (index * rows * columns)..<((index + 1) * rows * columns)
        switch labels {
        case .uint8(let values): return .uint8(Array(values[range]))
        case .uint16(let values): return .uint16(Array(values[range]))
        }
    }

    /// The Label Map Segmentation that stores this volume: one LABELMAP frame per plane, none left out, each with
    /// its position and, when `sourceImages` has them, its source images. Pass it to
    /// `DicomSegmentationBuilder.encodedDataSet`.
    ///
    /// - Parameters:
    ///   - segments: one per label the volume holds, the background label included.
    ///   - referencedSeriesInstanceUID: the series of the source images.
    ///   - pixelPaddingValue: the label of the voxels that belong to no structure, written as Pixel Padding Value.
    public func labelMapSegmentation(
        segments: [DicomSegment],
        frameOfReferenceUID: String?,
        referencedSeriesInstanceUID: String? = nil,
        pixelPaddingValue: UInt16? = nil,
        contentLabel: String? = nil,
        contentDescription: String? = nil,
        contentCreatorName: String? = nil
    ) throws -> DicomSegmentation {
        let planeCount = rows > 0 && columns > 0 && planes > 0 ? planes : 0
        let expected = rows.multipliedReportingOverflow(by: columns).partialValue
            .multipliedReportingOverflow(by: planeCount).partialValue
        guard planeCount > 0, labels.count == expected else {
            throw DicomLabelVolumeError.labelCountMismatch(expected: expected, actual: labels.count)
        }
        guard let geometry else { throw DicomLabelVolumeError.geometryMissing }
        let spacing = geometry.spacingBetweenPlanes
        guard spacing.isFinite, planes == 1 || spacing != 0 else { throw DicomLabelVolumeError.invalidPlaneSpacing }
        guard sourceImages.isEmpty || sourceImages.count == planes else {
            throw DicomLabelVolumeError.sourceImageCountMismatch(planes: planes, actual: sourceImages.count)
        }
        var counts = [Int](repeating: 0, count: labels.bitsAllocated == 8 ? 256 : 65_536)
        labels.accumulateHistogram(into: &counts)
        let declared = Set(segments.map(\.number))
        if let undeclared = counts.indices.first(where: { counts[$0] > 0 && !declared.contains($0) }) {
            throw DicomLabelVolumeError.labelWithoutSegment(UInt16(undeclared))
        }

        let measures = DicomPixelMeasures(
            pixelSpacing: geometry.pixelSpacing,
            sliceThickness: geometry.sliceThickness ?? (spacing != 0 ? abs(spacing) : nil),
            spacingBetweenSlices: spacing != 0 ? abs(spacing) : nil)
        let frames = (0..<planes).map { index in
            DicomSegmentationFrame(
                index: index,
                segmentNumber: 0,
                geometry: DicomFrameGeometry(frameIndex: index, imagePositionPatient: geometry.position(ofPlane: index),
                                             imageOrientationPatient: geometry.orientation, pixelMeasures: measures),
                sourceImageReferences: sourceImages.isEmpty ? [] : sourceImages[index],
                pixelData: .labelmap(plane(at: index)),
                segmentAttribution: .unattributed)
        }
        return DicomSegmentation(
            frameOfReferenceUID: frameOfReferenceUID,
            segmentationType: .labelmap,
            rows: rows,
            columns: columns,
            referencedSeriesInstanceUIDs: referencedSeriesInstanceUID.map { [$0] } ?? [],
            segments: segments,
            frames: frames,
            contentLabel: contentLabel,
            contentDescription: contentDescription,
            contentCreatorName: contentCreatorName,
            sharedFunctionalGroups: [.pixelMeasures, .planeOrientation],
            pixelPaddingValue: pixelPaddingValue)
    }
}
