//
//  DicomSegmentationPixelEncoding.swift
//  DicomSEG
//
//  How a Segmentation's Pixel Data is written.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomCodecs
import DicomData
import Foundation

/// How a Segmentation's Pixel Data is written.
public enum DicomSegmentationPixelEncoding: String, CaseIterable, Sendable {
    /// Native frames one after another, in Explicit VR Little Endian.
    case native
    /// Native frames in a dataset deflated as a whole (Deflated Explicit VR Little Endian): a reader inflates the
    /// whole dataset before it reaches a frame.
    case deflatedDataSet
    /// One RLE Lossless fragment per frame (PS3.5 Annex G). Annex G has no one-bit samples, so a BINARY
    /// segmentation stays native.
    case rleLossless
    /// One raw DEFLATE fragment per frame (Deflated Image Frame Compression, PS3.5 8.2.16).
    case deflatedFrames

    public var transferSyntax: DicomTransferSyntax {
        switch self {
        case .native: .explicitVRLittleEndian
        case .deflatedDataSet: .deflatedExplicitVRLittleEndian
        case .rleLossless: .rleLossless
        case .deflatedFrames: .deflatedImageFrameCompression
        }
    }

    /// The encoding a segmentation of `type` is written with: RLE has no one-bit samples and the frames of an
    /// unknown type have no known layout, so those stay native.
    public func applied(to type: DicomSegmentationType) -> DicomSegmentationPixelEncoding {
        switch (self, type) {
        case (.rleLossless, .binary), (.rleLossless, .unknown), (.deflatedFrames, .unknown): .native
        default: self
        }
    }

    var encapsulatesFrames: Bool {
        self == .rleLossless || self == .deflatedFrames
    }
}

extension DicomSegmentationBuilder {
    /// Encapsulated Pixel Data with one fragment per frame, the frames encoded concurrently one at a time; a Basic
    /// Offset Table, or an Extended Offset Table when the fragments pass 4 GiB.
    static func encapsulatedPixelDataElements(from segmentation: DicomSegmentation, bitsAllocated: Int,
                                              encoding: DicomSegmentationPixelEncoding) throws -> [DicomDataElement] {
        let frames = segmentation.frames
        let fragments = EncodedFragments(count: frames.count)
        DispatchQueue.concurrentPerform(iterations: frames.count) { index in
            fragments.set(index, Result {
                let native = pixelData(of: CollectionOfOne(frames[index]), in: segmentation,
                                       wideLabels: bitsAllocated == 16)
                switch encoding {
                case .rleLossless:
                    return try DicomRLECodec.encodeFrame(native, width: segmentation.columns, height: segmentation.rows,
                                                         samplesPerPixel: 1, bytesPerSample: bitsAllocated / 8)
                default:
                    return try DicomDeflatedFrameCodec.encodeFrame(native)
                }
            })
        }
        let encapsulation = try DicomEncapsulatedPixelDataWriter.encapsulate(fragments: try fragments.values())
        var elements = [DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(encapsulation.pixelData))]
        if let offsets = encapsulation.extendedOffsetTable, let lengths = encapsulation.extendedOffsetTableLengths {
            elements.append(DicomDataElement(tag: DicomTag.extendedOffsetTable.rawValue, vr: .OV, value: .bytes(offsets)))
            elements.append(DicomDataElement(tag: DicomTag.extendedOffsetTableLengths.rawValue, vr: .OV,
                                             value: .bytes(lengths)))
        }
        return elements
    }

    private final class EncodedFragments: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Result<Data, any Error>?]
        init(count: Int) { storage = Array(repeating: nil, count: count) }
        func set(_ index: Int, _ value: Result<Data, any Error>) { lock.withLock { storage[index] = value } }
        func values() throws -> [Data] {
            try lock.withLock { try storage.map { try ($0 ?? .failure(CancellationError())).get() } }
        }
    }
}
