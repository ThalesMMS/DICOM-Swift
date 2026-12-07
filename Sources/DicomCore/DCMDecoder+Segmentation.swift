//
//  DCMDecoder+Segmentation.swift
//  DicomCore
//
//  Adds Segmentation and Label Map Segmentation reading to DCMDecoder.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

extension DCMDecoder {
    public var segmentation: DicomSegmentation? {
        synchronized {
            DicomSegmentationParser.makeSegmentation(from: makeSegmentationSourceUnsafe())
        }
    }

    /// Series Instance UIDs of the Referenced Series Sequence (0008,1115), read without decoding any frame.
    public var segmentationReferencedSeriesInstanceUIDs: [String] {
        synchronized {
            DicomSegmentationParser.referencedSeriesInstanceUIDs(
                in: segmentationSequenceItemsUnsafe(for: .referencedSeriesSequence))
        }
    }

    /// The header this decoder parsed, as the segmentation parser reads it. Its closures read the decoder's state
    /// and are called under the same lock as this method.
    private func makeSegmentationSourceUnsafe() -> DicomSegmentationSource {
        let bitsAllocated = intValue(for: DicomTag.bitsAllocated.rawValue) ?? bitDepth
        let uid = transferSyntaxUID
        let pixelData: DicomSegmentationSource.PixelData
        if compressedImage {
            let rows = height, columns = width
            pixelData = .encapsulated { [self] in
                try DicomSegmentationEncapsulatedFrames(
                    transferSyntaxUID: uid, rows: rows, columns: columns, bitsAllocated: bitsAllocated,
                    additionalCodec: segmentationWaveletAndJPEGLSCodecUnsafe(rows: rows, columns: columns,
                                                                             bitsAllocated: bitsAllocated)
                ) {
                    try makeEncapsulatedPixelDataDescriptorUnsafe().map {
                        try DicomEncapsulatedPixelFrameReader(descriptor: $0, fileData: dicomData)
                    }
                }
            }
        } else {
            pixelData = .native(bytes: dicomData, range: segmentationPixelDataRangeUnsafe(), bigEndian: !littleEndian)
        }
        return DicomSegmentationSource(
            rows: height,
            columns: width,
            numberOfFrames: nImages,
            bitsAllocated: bitsAllocated,
            transferSyntaxUID: uid,
            hasSegmentSequence: tagMetadataCache[DicomTag.segmentSequence.rawValue] != nil,
            text: { [self] in info(for: $0) },
            integer: { [self] in intValue(for: $0) },
            sequenceItems: { [self] in segmentationSequenceItemsUnsafe(for: $0) },
            pixelData: pixelData,
            paletteColorElements: { [self] in
                // The data set is parsed again for the attributes as stored; the palette handler decodes the LUT.
                let start = (try? DicomPart10FileMetaParser.parse(dicomData).dataSetOffset) ?? 0
                let syntax = DicomTransferSyntax(uid: uid) ?? .explicitVRLittleEndian
                guard let metadata = try? DicomDataSetParser.dataSet(from: Data(dicomData.dropFirst(start)),
                                                                    transferSyntax: syntax) else { return [] }
                return DicomSegmentationSource.paletteColorTags.compactMap { tag in
                    metadata[tag].map { DicomDataElement(tag: tag, vr: $0.vr, value: $0.value) }
                }
            }
        )
    }

    /// JPEG-LS Lossless and the lossless JPEG 2000 family, which the segmentation target does not link.
    private func segmentationWaveletAndJPEGLSCodecUnsafe(
        rows: Int, columns: Int, bitsAllocated: Int
    ) -> DicomSegmentationEncapsulatedFrames.AdditionalCodec {
        let bitsStored = intValue(for: DicomTag.bitsStored.rawValue) ?? bitsAllocated
        // SEG labels are stored codes even if display or signed-pixel attributes say otherwise.
        let descriptor = DicomCompressedFrameDescriptor(
            transferSyntaxUID: transferSyntaxUID, rows: rows, columns: columns, bitsAllocated: bitsAllocated,
            bitsStored: bitsStored, highBit: bitsStored - 1, pixelRepresentation: 0,
            samplesPerPixel: 1, photometricInterpretation: "MONOCHROME2", planarConfiguration: nil)
        return .init(transferSyntaxes: [.jpegLSLossless, .jpeg2000Lossless, .jpeg2000, .htj2kLossless,
                                        .htj2kLosslessRPCL]) { fragment, transferSyntax in
            if transferSyntax == .jpegLSLossless {
                return try DicomJLSwiftBackend.decodeSynchronously(fragment, descriptor: descriptor).buffer.data
            }
            let inspection = try DicomJ2KCodestreamInspector.inspect(fragment)
            guard inspection.isLosslessCoding else {
                throw DicomSegmentationDiagnostic(code: .lossySegmentationFrame)
            }
            guard DicomHTJ2KProfile.violation(of: transferSyntax.rawValue, in: fragment) == nil,
                  inspection.width == columns, inspection.height == rows, inspection.components.count == 1,
                  inspection.components[0].precision == descriptor.bitsStored else {
                throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
            }
            // This codec returns stored bytes, before the image reader applies presentation/sign handling.
            let decoded = try DicomJPEG2000Codec.decode(fragment)
            guard decoded.width == columns, decoded.height == rows, decoded.componentCount == 1 else {
                throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
            }
            return decoded.bytes
        }
    }

    private func segmentationPixelDataRangeUnsafe() -> Range<Int>? {
        if let metadata = tagMetadataCache[DicomTag.pixelData.rawValue],
           metadata.offset >= 0,
           metadata.elementLength >= 0,
           metadata.offset <= dicomData.count,
           metadata.offset + metadata.elementLength <= dicomData.count {
            return metadata.offset..<(metadata.offset + metadata.elementLength)
        }

        guard offset >= 0,
              offset < dicomData.count else {
            return nil
        }
        return offset..<dicomData.count
    }

    private func segmentationSequenceItemsUnsafe(for tag: DicomTag) -> [DicomSequenceItem] {
        guard let metadata = tagMetadataCache[tag.rawValue],
              metadata.offset >= 0,
              metadata.elementLength >= 0,
              metadata.offset + metadata.elementLength <= dicomData.count else {
            return []
        }

        let syntax = DicomTransferSyntax(uid: transferSyntaxUID) ?? .explicitVRLittleEndian
        return (try? DicomSequenceValueParser.parseItems(
            in: dicomData,
            valueOffset: metadata.offset,
            valueLength: metadata.elementLength,
            littleEndian: littleEndian,
            explicitVR: syntax.isExplicitVR,
            characterSet: activeCharacterSet
        )) ?? []
    }
}
