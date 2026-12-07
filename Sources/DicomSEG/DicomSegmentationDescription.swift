//
//  DicomSegmentationDescription.swift
//  DicomSEG
//
//  What a Segmentation or Label Map Segmentation object says before its Pixel Data.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomObjects
import Foundation

/// What a Segmentation or Label Map Segmentation object says before its Pixel Data: its segments, its grid and what
/// it was derived from. `DicomSegmentationReader.description` reads it without reaching the frames.
public struct DicomSegmentationDescription: Equatable, Sendable {
    /// One frame as its functional groups describe it.
    public struct Frame: Equatable, Sendable {
        public let index: Int
        /// The segment the frame belongs to; 0 in a LABELMAP object, whose frames hold every segment.
        public let segmentNumber: Int
        public let segmentAttribution: DicomSegmentationSegmentAttribution
        public let geometry: DicomFrameGeometry?
        public let sourceImageReferences: [DicomSourceImageReference]
    }

    public let sopInstanceUID: String?
    /// The transfer syntax of the file, which decides whether its frames can be decoded.
    public let transferSyntaxUID: String
    public let frameOfReferenceUID: String?
    public let segmentationType: DicomSegmentationType
    public let fractionalType: DicomSegmentationFractionalType?
    public let maximumFractionalValue: Int
    public let rows: Int
    public let columns: Int
    /// Number of Frames (0028,0008) as declared, at least 1.
    public let numberOfFrames: Int
    public let bitsAllocated: Int
    public let referencedSeriesInstanceUIDs: [String]
    public let referencedInstancesBySeries: [String: [DicomSourceImageReference]]
    public let segments: [DicomSegment]
    /// One entry per item of the Per-Frame Functional Groups Sequence, up to `numberOfFrames`; a single-frame
    /// object without that sequence has one entry from its shared groups.
    public let frames: [Frame]
    public let segmentsOverlap: DicomSegmentsOverlap?
    public let contentLabel: String?
    public let contentDescription: String?
    public let contentCreatorName: String?
    /// What the header alone shows: the checks that read stored values are left to `segmentation`.
    public let diagnostics: [DicomSegmentationDiagnostic]

    /// The description of a segmentation parsed without its frames.
    package init(_ segmentation: DicomSegmentation, transferSyntaxUID: String, numberOfFrames: Int,
                 bitsAllocated: Int) {
        sopInstanceUID = segmentation.sopInstanceUID
        self.transferSyntaxUID = transferSyntaxUID
        frameOfReferenceUID = segmentation.frameOfReferenceUID
        segmentationType = segmentation.segmentationType
        fractionalType = segmentation.fractionalType
        maximumFractionalValue = segmentation.maximumFractionalValue
        rows = segmentation.rows
        columns = segmentation.columns
        self.numberOfFrames = numberOfFrames
        self.bitsAllocated = bitsAllocated
        referencedSeriesInstanceUIDs = segmentation.referencedSeriesInstanceUIDs
        referencedInstancesBySeries = segmentation.referencedInstancesBySeries
        segments = segmentation.segments
        frames = segmentation.frames.map {
            Frame(index: $0.index, segmentNumber: $0.segmentNumber, segmentAttribution: $0.segmentAttribution,
                  geometry: $0.geometry, sourceImageReferences: $0.sourceImageReferences)
        }
        segmentsOverlap = segmentation.segmentsOverlap
        contentLabel = segmentation.contentLabel
        contentDescription = segmentation.contentDescription
        contentCreatorName = segmentation.contentCreatorName
        diagnostics = segmentation.diagnostics
    }
}
