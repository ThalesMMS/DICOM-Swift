//
//  DicomSegmentation.swift
//  DicomSEG
//
//  Parsed DICOM Segmentation object with segment metadata, frames, and labelmaps.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import DicomData
import DicomObjects
import Foundation

/// DICOM Segmentation Type (0062,0001).
public enum DicomSegmentationType: String, Equatable, Sendable {
    case binary = "BINARY"
    case fractional = "FRACTIONAL"
    case labelmap = "LABELMAP"
    /// The source type was absent or unrecognized; no pixel interpretation is guessed.
    case unknown = "UNKNOWN"
}

/// DICOM Segmentation Fractional Type (0062,0010).
public enum DicomSegmentationFractionalType: String, Equatable, Sendable {
    case probability = "PROBABILITY"
    case occupancy = "OCCUPANCY"
}

/// Metadata for one item in Segment Sequence (0062,0002).
public struct DicomSegment: Equatable, Hashable, Sendable {
    public let number: Int
    public let label: String
    public let description: String?
    public let algorithmType: String?
    public let algorithmName: String?
    public let propertyCategory: DicomCodedConcept?
    public let propertyType: DicomCodedConcept?
    public let trackingID: String?
    public let trackingUID: String?
    public let recommendedDisplayCIELabValue: [UInt16]
    public let algorithmIdentification: DicomSegmentAlgorithmIdentification?
    public let anatomicRegion: DicomCodedConcept?
    public let anatomicRegionModifiers: [DicomCodedConcept]
    public let propertyTypeModifiers: [DicomCodedConcept]
    public let recommendedDisplayGrayscaleValue: UInt16?


    public init(
        number: Int,
        label: String,
        description: String? = nil,
        algorithmType: String? = nil,
        algorithmName: String? = nil,
        propertyCategory: DicomCodedConcept? = nil,
        propertyType: DicomCodedConcept? = nil,
        trackingID: String? = nil,
        trackingUID: String? = nil,
        recommendedDisplayCIELabValue: [UInt16] = [],
        algorithmIdentification: DicomSegmentAlgorithmIdentification? = nil,
        anatomicRegion: DicomCodedConcept? = nil,
        anatomicRegionModifiers: [DicomCodedConcept] = [],
        propertyTypeModifiers: [DicomCodedConcept] = [],
        recommendedDisplayGrayscaleValue: UInt16? = nil
    ) {
        self.number = number
        self.label = label
        self.description = description?.dicomSegNonEmptyValue
        self.algorithmType = algorithmType?.dicomSegNonEmptyValue
        self.algorithmName = algorithmName?.dicomSegNonEmptyValue
        self.propertyCategory = propertyCategory
        self.propertyType = propertyType
        self.trackingID = trackingID?.dicomSegNonEmptyValue
        self.trackingUID = trackingUID?.dicomSegNonEmptyValue
        self.recommendedDisplayCIELabValue = recommendedDisplayCIELabValue
        self.algorithmIdentification = algorithmIdentification
        self.anatomicRegion = anatomicRegion
        self.anatomicRegionModifiers = anatomicRegionModifiers
        self.propertyTypeModifiers = propertyTypeModifiers
        self.recommendedDisplayGrayscaleValue = recommendedDisplayGrayscaleValue

    }
}

/// Row-major pixel data for one SEG frame.
public enum DicomSegmentationPixelData: Equatable, Sendable {
    case binary([UInt8])
    case labelmap(DicomLabelmapPlane)
    case uninterpreted(Data)
    case fractional(values: [UInt8], maximumFractionalValue: Int)

    public var storedValues: [UInt8] {
        switch self {
        case .labelmap, .uninterpreted:
            return []
        case .binary(let values):
            return values
        case .fractional(let values, _):
            return values
        }
    }

    public var maximumFractionalValue: Int? {
        if case .fractional(_, let maximum) = self {
            return maximum
        }
        return nil
    }

    /// Stored labels at their stored width, without copying.
    public var labelmapPlane: DicomLabelmapPlane? {
        if case .labelmap(let plane) = self { return plane }
        return nil
    }

    /// Stored label values, without truncation or fractional conversion. Allocates a
    /// 16-bit copy; use `labelmapPlane` to read the labels at their stored width.
    public var labelmapValues: [UInt16]? {
        labelmapPlane?.widened
    }

    /// Converts stored mask values to a label using an explicit inclusive threshold.
    public func binarized(threshold: UInt8, comparison: DicomSegmentationThresholdComparison = .greaterThanOrEqual,
                          label: UInt16 = 1) -> [UInt16] {
        storedValues.map { $0 >= threshold ? label : 0 }
    }

    @available(*, deprecated, message: "Use binarized(threshold:comparison:label:) explicitly for fractional masks")
    public func labelmapVoxels(label: UInt16) -> [UInt16] {
        binarized(threshold: 1, label: label)
    }
}

/// One decoded SEG frame with its referenced segment and resolved geometry.
public struct DicomSegmentationFrame: Equatable, Sendable {
    public let index: Int
    public let segmentNumber: Int
    public let segmentAttribution: DicomSegmentationSegmentAttribution
    public let geometry: DicomFrameGeometry?
    public let sourceImageReferences: [DicomSourceImageReference]
    public let pixelData: DicomSegmentationPixelData

    public init(
        index: Int,
        segmentNumber: Int,
        geometry: DicomFrameGeometry? = nil,
        sourceImageReferences: [DicomSourceImageReference] = [],
        pixelData: DicomSegmentationPixelData,
        segmentAttribution: DicomSegmentationSegmentAttribution = .declared
    ) {
        self.index = index
        self.segmentNumber = segmentNumber
        self.segmentAttribution = segmentAttribution
        self.geometry = geometry
        self.sourceImageReferences = sourceImageReferences
        self.pixelData = pixelData
    }
}

/// Segment-scoped labelmap assembled from all frames that reference one segment.
public struct DicomSegmentLabelmap: Equatable, Sendable {
    public let segment: DicomSegment
    public let rows: Int
    public let columns: Int
    public let frameIndexes: [Int]
    public let geometry: [DicomFrameGeometry?]
    public let sourceImageReferences: [[DicomSourceImageReference]]
    private let binaryVoxels: [UInt16]
    @available(*, deprecated, message: "Use fractionalVoxels or explicit binarized(threshold:comparison:)")
    public var voxels: [UInt16] {
        fractionalVoxels == nil ? binaryVoxels : binarized(threshold: 1)
    }

    /// Inclusive threshold in stored fractional units; output values use this segment's number.
    public func binarized(threshold: UInt8,
                          comparison: DicomSegmentationThresholdComparison = .greaterThanOrEqual) -> [UInt16] {
        guard let fractionalVoxels else { return binaryVoxels }
        return fractionalVoxels.map { $0 >= threshold ? UInt16(clamping: segment.number) : 0 }
    }
    public let fractionalVoxels: [UInt8]?

    public init(
        segment: DicomSegment,
        rows: Int,
        columns: Int,
        frameIndexes: [Int],
        geometry: [DicomFrameGeometry?],
        sourceImageReferences: [[DicomSourceImageReference]],
        voxels: [UInt16],
        fractionalVoxels: [UInt8]? = nil
    ) {
        self.segment = segment
        self.rows = rows
        self.columns = columns
        self.frameIndexes = frameIndexes
        self.geometry = geometry
        self.sourceImageReferences = sourceImageReferences
        self.binaryVoxels = voxels
        self.fractionalVoxels = fractionalVoxels
    }
}

/// Parsed DICOM Segmentation object with segment metadata, frames, and labelmaps.
public struct DicomSegmentation: Equatable, Sendable {
    public let sopInstanceUID: String?
    /// Frame of Reference UID (0020,0052) of the segmented coordinate system, when the object declares one.
    public let frameOfReferenceUID: String?
    public let segmentationType: DicomSegmentationType
    public let fractionalType: DicomSegmentationFractionalType?
    public let maximumFractionalValue: Int
    public let rows: Int
    public let columns: Int
    public let referencedSeriesInstanceUIDs: [String]
    public let segments: [DicomSegment]
    public let frames: [DicomSegmentationFrame]
    /// LABELMAP planes in source frame order, widened to 16 bits. Sparse positions are never expanded.
    public var labelmapVoxelsByFrame: [[UInt16]] { frames.compactMap { $0.pixelData.labelmapValues } }
    public let segmentsOverlap: DicomSegmentsOverlap?
    public let contentLabel: String?
    public let contentDescription: String?
    public let contentCreatorName: String?
    public let referencedInstancesBySeries: [String: [DicomSourceImageReference]]
    public let sharedFunctionalGroups: Set<DicomSegmentationFunctionalGroup>
    public let diagnostics: [DicomSegmentationDiagnostic]
    public let photometricInterpretation: String
    public let pixelPaddingValue: UInt16?
    public let paletteColorElements: [DicomDataElement]


    public init(
        sopInstanceUID: String? = nil,
        frameOfReferenceUID: String? = nil,
        segmentationType: DicomSegmentationType,
        fractionalType: DicomSegmentationFractionalType? = nil,
        maximumFractionalValue: Int = 255,
        rows: Int,
        columns: Int,
        referencedSeriesInstanceUIDs: [String] = [],
        segments: [DicomSegment],
        frames: [DicomSegmentationFrame],
        segmentsOverlap: DicomSegmentsOverlap? = nil,
        contentLabel: String? = nil,
        contentDescription: String? = nil,
        contentCreatorName: String? = nil,
        referencedInstancesBySeries: [String: [DicomSourceImageReference]] = [:],
        sharedFunctionalGroups: Set<DicomSegmentationFunctionalGroup> = [],
        diagnostics: [DicomSegmentationDiagnostic] = [],
        photometricInterpretation: String = "MONOCHROME2",
        pixelPaddingValue: UInt16? = nil,
        paletteColorElements: [DicomDataElement] = []
    ) {
        self.sopInstanceUID = sopInstanceUID?.dicomSegNonEmptyValue
        self.frameOfReferenceUID = frameOfReferenceUID?.dicomSegNonEmptyValue
        self.segmentationType = segmentationType
        self.fractionalType = fractionalType
        self.maximumFractionalValue = maximumFractionalValue
        self.rows = rows
        self.columns = columns
        self.referencedSeriesInstanceUIDs = referencedSeriesInstanceUIDs.compactMap(\.dicomSegNonEmptyValue)
        self.segments = segments
        self.frames = frames
        self.segmentsOverlap = segmentsOverlap
        self.contentLabel = contentLabel
        self.contentDescription = contentDescription
        self.contentCreatorName = contentCreatorName
        self.referencedInstancesBySeries = referencedInstancesBySeries
        self.sharedFunctionalGroups = sharedFunctionalGroups
        self.diagnostics = diagnostics
        self.photometricInterpretation = photometricInterpretation
        self.pixelPaddingValue = pixelPaddingValue
        self.paletteColorElements = paletteColorElements
    }

    /// Every segment's voxels assembled over its frames. Built on each access: a label map
    /// expands to one full volume per segment, so prefer `labelmap(forSegment:)`.
    public var labelmapsBySegment: [Int: DicomSegmentLabelmap] {
        segments.reduce(into: [:]) { labelmaps, segment in
            labelmaps[segment.number] = labelmap(forSegment: segment.number)
        }
    }

    public var labelmaps: [DicomSegmentLabelmap] {
        segments.compactMap { labelmap(forSegment: $0.number) }
    }

    /// One segment's voxels assembled over the frames that reference it, or nil when the
    /// segment is not declared or has no frames.
    public func labelmap(forSegment number: Int) -> DicomSegmentLabelmap? {
        guard let segment = segments.first(where: { $0.number == number }) else { return nil }
        let segmentFrames = frames.filter {
            $0.pixelData.labelmapPlane != nil || ($0.segmentAttribution != .unattributed && $0.segmentNumber == number)
        }
        guard !segmentFrames.isEmpty else { return nil }
        let label = UInt16(clamping: number)
        let voxels = segmentFrames.flatMap { frame -> [UInt16] in
            if let plane = frame.pixelData.labelmapPlane { return plane.isolating(label) }
            return frame.pixelData.maximumFractionalValue == nil
                ? frame.pixelData.binarized(threshold: 1, label: label) : []
        }
        let fractionalVoxels = segmentFrames.contains { $0.pixelData.maximumFractionalValue != nil }
            ? segmentFrames.flatMap(\.pixelData.storedValues)
            : nil
        return DicomSegmentLabelmap(
            segment: segment,
            rows: rows,
            columns: columns,
            frameIndexes: segmentFrames.map(\.index),
            geometry: segmentFrames.map(\.geometry),
            sourceImageReferences: segmentFrames.map(\.sourceImageReferences),
            voxels: voxels,
            fractionalVoxels: fractionalVoxels
        )
    }

    /// The largest label stored in any LABELMAP frame, or 0 without LABELMAP frames.
    public var maximumLabelValue: UInt16 {
        frames.reduce(0) { max($0, $1.pixelData.labelmapPlane?.maximum ?? 0) }
    }

    /// The declared segment a LABELMAP object treats as background (PS3.3 C.8.20.2.4): the one
    /// whose number is the Pixel Padding Value, else one typed (125040, DCM, "Background").
    public var backgroundSegmentNumber: Int? {
        guard segmentationType == .labelmap else { return nil }
        if let padding = pixelPaddingValue, segments.contains(where: { $0.number == Int(padding) }) {
            return Int(padding)
        }
        return segments.first {
            $0.propertyType?.codeValue == "125040" && $0.propertyType?.codingSchemeDesignator == "DCM"
        }?.number
    }
}

extension String {
    var dicomSegTrimmedValue: String {
        trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
    }

    var dicomSegNonEmptyValue: String? {
        let trimmed = dicomSegTrimmedValue
        return trimmed.isEmpty ? nil : trimmed
    }
}
