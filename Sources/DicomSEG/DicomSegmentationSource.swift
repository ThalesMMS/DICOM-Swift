//
//  DicomSegmentationSource.swift
//  DicomSEG
//
//  What the segmentation parser reads of one object, whoever parsed its header.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import Foundation

/// What the segmentation parser reads of one object, whoever parsed its header: `DicomSegmentationReader` fills it
/// from a Part 10 file, and a file decoder can fill it from the header it already holds.
package struct DicomSegmentationSource {
    /// Where the frames come from.
    package enum PixelData {
        /// Native Pixel Data: the value lies at `range` of `bytes`; nil when the object has no usable Pixel Data.
        case native(bytes: Data, range: Range<Int>?, bigEndian: Bool)
        /// Encapsulated Pixel Data: makes the decoder of its frames, throwing a `DicomSegmentationDiagnostic` to
        /// name a refusal.
        case encapsulated(() throws -> DicomSegmentationEncapsulatedFrames)
    }

    package var rows: Int
    package var columns: Int
    /// Number of Frames as declared; less than 1 reads as 1.
    package var numberOfFrames: Int
    package var bitsAllocated: Int
    package var transferSyntaxUID: String
    /// Whether the root data set holds a Segment Sequence.
    package var hasSegmentSequence: Bool
    /// The text of a root attribute, empty when it is absent.
    package var text: (_ tag: Int) -> String
    /// The integer value of a root attribute.
    package var integer: (_ tag: Int) -> Int?
    /// The items of a root sequence, empty when it is absent.
    package var sequenceItems: (_ tag: DicomTag) -> [DicomSequenceItem]
    package var pixelData: PixelData
    /// The Palette Color Lookup Table and ICC Profile attributes as the object stores them; read only for a
    /// PALETTE COLOR object.
    package var paletteColorElements: () -> [DicomDataElement]

    package init(rows: Int, columns: Int, numberOfFrames: Int, bitsAllocated: Int, transferSyntaxUID: String,
                 hasSegmentSequence: Bool, text: @escaping (_ tag: Int) -> String,
                 integer: @escaping (_ tag: Int) -> Int?,
                 sequenceItems: @escaping (_ tag: DicomTag) -> [DicomSequenceItem], pixelData: PixelData,
                 paletteColorElements: @escaping () -> [DicomDataElement]) {
        self.rows = rows
        self.columns = columns
        self.numberOfFrames = numberOfFrames
        self.bitsAllocated = bitsAllocated
        self.transferSyntaxUID = transferSyntaxUID
        self.hasSegmentSequence = hasSegmentSequence
        self.text = text
        self.integer = integer
        self.sequenceItems = sequenceItems
        self.pixelData = pixelData
        self.paletteColorElements = paletteColorElements
    }

    /// Tags of the Palette Color Lookup Table and ICC Profile attributes a label map keeps as stored.
    package static let paletteColorTags = [0x00281101, 0x00281102, 0x00281103, 0x00281199,
                                           0x00281201, 0x00281202, 0x00281203, 0x00282000, 0x00282002]
}
