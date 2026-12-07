//
//  DicomSegmentationReader.swift
//  DicomSEG
//
//  Reads a Segmentation or Label Map Segmentation object from a DICOM Part 10 file, with no file decoder besides
//  the data set parser.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import Foundation

/// Reads a Segmentation (BINARY or FRACTIONAL) or Label Map Segmentation object from a DICOM Part 10 file.
///
/// Native Pixel Data is read in any uncompressed transfer syntax, a deflated data set included; encapsulated frames
/// are decoded from RLE Lossless and Deflated Image Frame Compression. An object in another encapsulated transfer
/// syntax keeps its segments and metadata and carries an `unsupportedTransferSyntax` diagnostic instead of frames.
public enum DicomSegmentationReader {
    public enum ReadError: Error, Equatable, Sendable {
        /// The File Meta Information names a transfer syntax the data set cannot be parsed with.
        case unknownTransferSyntax(String)
    }

    /// Structural budget of the data set parse. A BINARY segmentation holds one Per-Frame Functional Groups item,
    /// with its nested items, for every frame of every segment.
    public static let defaultLimits = DicomDataSetParseLimits(maximumSequenceDepth: 64,
                                                              maximumElementCount: 16_000_000,
                                                              maximumItemCount: 8_000_000)

    /// The segmentation in the Part 10 file at `url`; nil when the file is not a segmentation object, or when its
    /// native Pixel Data is missing or too short for its frames.
    /// - Throws: when the file cannot be read or is not a parseable Part 10 file.
    public static func segmentation(contentsOf url: URL,
                                    limits: DicomDataSetParseLimits = defaultLimits) throws -> DicomSegmentation? {
        try segmentation(fromPart10: Data(contentsOf: url, options: .mappedIfSafe), limits: limits)
    }

    /// The segmentation in the bytes of a Part 10 file; nil when they do not hold a segmentation object, or when its
    /// native Pixel Data is missing or too short for its frames.
    /// - Throws: when `data` is not a parseable Part 10 file.
    public static func segmentation(fromPart10 data: Data,
                                    limits: DicomDataSetParseLimits = defaultLimits) throws -> DicomSegmentation? {
        let object = try ParsedObject(part10: data, limits: limits)
        return DicomSegmentationParser.makeSegmentation(from: object.source)
    }

    /// As `segmentation(contentsOf:limits:)`, reporting the frames decoded and checked to `progress`, which can
    /// stop the read.
    /// - Throws: when the file cannot be read or is not a parseable Part 10 file; `CancellationError` when
    ///   `progress` asks to stop.
    public static func segmentation(contentsOf url: URL, limits: DicomDataSetParseLimits = defaultLimits,
                                    progress: DicomSegmentationReadProgress) throws -> DicomSegmentation? {
        try segmentation(fromPart10: Data(contentsOf: url, options: .mappedIfSafe), limits: limits, progress: progress)
    }

    /// As `segmentation(fromPart10:limits:)`, reporting the frames decoded and checked to `progress`, which can
    /// stop the read.
    /// - Throws: when `data` is not a parseable Part 10 file; `CancellationError` when `progress` asks to stop.
    public static func segmentation(fromPart10 data: Data, limits: DicomDataSetParseLimits = defaultLimits,
                                    progress: DicomSegmentationReadProgress) throws -> DicomSegmentation? {
        let object = try ParsedObject(part10: data, limits: limits)
        return try DicomSegmentationParser.makeSegmentation(from: object.source, progress: progress)
    }

    /// What the segmentation in the Part 10 file at `url` says before its Pixel Data: its segments, type, size,
    /// Frame of Reference, referenced series and instances, and each frame's segment and plane. The file is mapped
    /// and its Pixel Data is neither read nor decoded. Nil when the file is not a segmentation object.
    /// - Throws: when the file cannot be read or is not a parseable Part 10 file.
    public static func description(contentsOf url: URL,
                                   limits: DicomDataSetParseLimits = defaultLimits) throws -> DicomSegmentationDescription? {
        try description(fromPart10: Data(contentsOf: url, options: .mappedIfSafe), limits: limits)
    }

    /// What the segmentation in the bytes of a Part 10 file says before its Pixel Data, which is neither read nor
    /// decoded: the bytes may end before it. A data set deflated as a whole is inflated first, its Pixel Data
    /// included. Nil when the bytes do not hold a segmentation object.
    /// - Throws: when `data` is not a parseable Part 10 file.
    public static func description(fromPart10 data: Data,
                                   limits: DicomDataSetParseLimits = defaultLimits) throws -> DicomSegmentationDescription? {
        let object = try ParsedObject(part10: data, limits: limits, throughTag: DicomTag.pixelData.rawValue - 1)
        return DicomSegmentationParser.makeDescription(from: object.source)
    }

    /// Series Instance UIDs of the Referenced Series Sequence (0008,1115) of the Part 10 file at `url`, read without
    /// reaching the frames.
    public static func referencedSeriesInstanceUIDs(contentsOf url: URL) throws -> [String] {
        try referencedSeriesInstanceUIDs(fromPart10: Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Series Instance UIDs of the Referenced Series Sequence (0008,1115) in the bytes of a Part 10 file, read
    /// without reaching the frames.
    public static func referencedSeriesInstanceUIDs(fromPart10 data: Data) throws -> [String] {
        let referencedSeries = DicomTag.referencedSeriesSequence
        let object = try ParsedObject(part10: data, limits: defaultLimits, throughTag: referencedSeries.rawValue)
        return DicomSegmentationParser.referencedSeriesInstanceUIDs(
            in: object.dataSet.sequenceItems(for: referencedSeries))
    }

    /// The data set of one Part 10 file and the bytes its Pixel Data lies in.
    private struct ParsedObject {
        let transferSyntax: DicomTransferSyntax
        let dataSet: DicomDataSet
        /// The file, or the inflated data set when the transfer syntax deflates it.
        let bytes: Data
        let pixelDataHeader: DicomPixelDataHeaderEvidence?

        init(part10 data: Data, limits: DicomDataSetParseLimits, throughTag: Int? = nil) throws {
            let file = data.startIndex == 0 ? data : Data(data)
            let meta = try DicomPart10FileMetaParser.parse(file)
            let uid = meta.transferSyntaxUID ?? DicomTransferSyntax.implicitVRLittleEndian.rawValue
            guard let syntax = DicomTransferSyntax(uid: uid) else { throw ReadError.unknownTransferSyntax(uid) }
            transferSyntax = syntax
            let start: Int
            let encoding: DicomTransferSyntax
            if syntax.usesDataSetDeflate {
                bytes = try DicomDeflatedDataSetCodec.inflate(Data(file.dropFirst(meta.dataSetOffset)))
                start = 0
                encoding = .explicitVRLittleEndian
            } else {
                bytes = file
                start = meta.dataSetOffset
                encoding = syntax
            }
            (dataSet, pixelDataHeader) = try DicomDataSetParser.dataSetLocatingPixelData(
                from: bytes, startingAt: start, transferSyntax: encoding, limits: limits, throughTag: throughTag)
        }

        var source: DicomSegmentationSource {
            let rows = dataSet.int(for: .rows) ?? 0
            let columns = dataSet.int(for: .columns) ?? 0
            let numberOfFrames = dataSet.int(for: .numberOfFrames) ?? 1
            let bitsAllocated = dataSet.int(for: .bitsAllocated) ?? 0
            let uid = transferSyntax.rawValue
            let pixelData: DicomSegmentationSource.PixelData
            if let header = pixelDataHeader, header.valueLength == UInt32.max {
                pixelData = .encapsulated { [dataSet, bytes] in
                    try DicomSegmentationEncapsulatedFrames(transferSyntaxUID: uid, rows: rows, columns: columns,
                                                            bitsAllocated: bitsAllocated) {
                        let descriptor = try DicomEncapsulatedPixelDataParser().parse(
                            data: bytes,
                            pixelDataOffset: header.valueOffset,
                            numberOfFrames: max(1, numberOfFrames),
                            extendedOffsetTableData: dataSet[.extendedOffsetTable]?.bytesValue,
                            extendedOffsetTableLengthsData: dataSet[.extendedOffsetTableLengths]?.bytesValue
                        )
                        return try DicomEncapsulatedPixelFrameReader(descriptor: descriptor, fileData: bytes)
                    }
                }
            } else {
                let range = pixelDataHeader.flatMap { header -> Range<Int>? in
                    let length = Int(header.valueLength)
                    guard header.valueOffset >= 0, length <= bytes.count - header.valueOffset else { return nil }
                    return header.valueOffset..<(header.valueOffset + length)
                }
                pixelData = .native(bytes: bytes, range: range, bigEndian: transferSyntax.isBigEndian)
            }
            return DicomSegmentationSource(
                rows: rows,
                columns: columns,
                numberOfFrames: numberOfFrames,
                bitsAllocated: bitsAllocated,
                transferSyntaxUID: uid,
                hasSegmentSequence: dataSet.contains(.segmentSequence),
                text: { [dataSet] in dataSet.string(for: $0) ?? "" },
                integer: { [dataSet] in dataSet.int(for: $0) },
                sequenceItems: { [dataSet] in dataSet.sequenceItems(for: $0) },
                pixelData: pixelData,
                paletteColorElements: { [dataSet] in
                    DicomSegmentationSource.paletteColorTags.compactMap { tag in
                        dataSet[tag].map { DicomDataElement(tag: tag, vr: $0.vr, value: $0.value) }
                    }
                }
            )
        }
    }
}
