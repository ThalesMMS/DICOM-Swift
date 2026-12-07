//
//  DicomSourceFrameIndex+Decoding.swift
//  DicomCore
//
//  Adds decoding support to DicomSourceFrameIndex.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

extension DicomSourceFrameIndex {
    /// Writes one selected frame through the existing writer, retaining stored sample
    /// representation and selected functional groups. The source frame count lives in this index.
    func part10Data(frame: Int, rawFrame: Data) throws -> Data {
        _ = try ranges(forFrame: frame)
        var rawFrame = rawFrame
        var packedBitOffset = try packedBitOffset(forFrame: frame)
        if nativeTwelveBitStorage == .packed, let frameBits = nativeFrameBits {
            // Issue #3362: the frame's packed 12-bit samples start at its first bit. The decoder of this
            // single-frame object unpacks them by the value's length, as it does for a whole file (issue #3342).
            rawFrame = try DicomSingleFramePart10Writer.alignedPackedBits(rawFrame, shift: packedBitOffset, bitCount: frameBits)
            packedBitOffset = 0
        }
        return try DicomSingleFramePart10Writer.data(
            dataSet: metadata.dataSet, transferSyntax: metadata.transferSyntax,
            frameCount: frameCount, frame: frame, rawFrame: rawFrame,
            nativeLayout: nativeLayout, packedBitOffset: packedBitOffset,
            pixelDataTag: metadata.pixelDataTag, wordSwapLeadingBytes: try wordSwapLeadingBytes(forFrame: frame)
        )
    }

    /// JPEG 2000 Part 2 Multi-component objects (`.92/.93`): every fragment is one component collection whose
    /// components are consecutive frames, so a frame is decoded together with its collection (issue #3256).
    var holdsComponentCollections: Bool {
        encapsulatedLayout != nil && DicomJ2KPart2Profile.isPart2(metadata.transferSyntax.rawValue)
    }

    /// The fragment of the collection holding `frame` and the frames that collection carries.
    func componentCollection(forFrame frame: Int) throws -> (fragment: Int, frames: Range<Int>) {
        guard let layout = encapsulatedLayout, holdsComponentCollections else { throw Failure.invalidLayout }
        _ = try ranges(forFrame: frame)
        guard let fragment = layout.frameFragmentIndexes[frame].first else { throw Failure.invalidLayout }
        var lower = frame
        while lower > 0, layout.frameFragmentIndexes[lower - 1].first == fragment { lower -= 1 }
        var upper = frame + 1
        while upper < frameCount, layout.frameFragmentIndexes[upper].first == fragment { upper += 1 }
        return (fragment, lower..<upper)
    }

    /// A Part 10 codec input holding one component collection: its frames' count and functional groups, and the
    /// collection codestream as the single fragment.
    func collectionPart10Data(frames: Range<Int>, rawCollection: Data) throws -> Data {
        try DicomSingleFramePart10Writer.data(
            dataSet: metadata.dataSet, transferSyntax: metadata.transferSyntax,
            frameCount: frameCount, frame: frames.lowerBound, rawFrame: rawCollection,
            nativeLayout: nil, packedBitOffset: 0, pixelDataTag: metadata.pixelDataTag, frames: frames
        )
    }

    func decodedByteCount() throws -> Int {
        let dataSet = metadata.dataSet
        let allocated = dataSet.int(for: .bitsAllocated) ?? 0
        // Issue #3053: compressed samples under Bits Allocated 12 decode into 16-bit words, as GDCM delivers them;
        // issue #3362: so do the native layouts the index accepted under it.
        let twelve = allocated == 12 && (metadata.pixelDataIsEncapsulated || nativeTwelveBitStorage != nil)
        guard metadata.pixelDataTag == DicomTag.pixelData.rawValue, [1, 8, 16].contains(allocated) || twelve else {
            throw Failure.unsupportedLayout("Display decoding requires qualified integer 1/8/16-bit pixels; raw extraction preserves wider and floating samples.")
        }
        let rows = dataSet.int(for: .rows) ?? 0
        let columns = dataSet.int(for: .columns) ?? 0
        let components = dataSet.int(for: .samplesPerPixel) ?? 1
        // Three-sample frames decode as 8-bit or, since issue #3034, 16-bit colour.
        guard rows > 0, columns > 0, components == 1 || (components == 3 && allocated != 1) else { throw Failure.invalidLayout }
        let pixels = rows.multipliedReportingOverflow(by: columns)
        guard !pixels.overflow else { throw Failure.frameLimit }
        // Palette color expands to RGB, even though its stored component count is one.
        let outputComponents = dataSet.string(for: .photometricInterpretation) == "PALETTE COLOR" ? 3 : components
        let bytes = pixels.partialValue.multipliedReportingOverflow(by: outputComponents * (allocated <= 8 ? 1 : 2))
        guard !bytes.overflow else { throw Failure.frameLimit }
        return bytes.partialValue
    }

    func decode(frame: Int, part10: Data) async throws -> DicomDataBackedDecodedFrame {
        _ = try decodedByteCount()
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
        let decoded = try await reader.dataBackedFrame(at: 0)
        return DicomDataBackedDecodedFrame(index: frame, pixels: decoded.pixels,
            metadata: reader.makeMetadata(width: decoded.metadata.width, height: decoded.metadata.height,
                                          frameCount: frameCount, frameIndex: 0,
                                          codestreamPrecision: decoded.metadata.bitsStored,
                                          decodedSampleBits: decoded.metadata.bitsAllocated))
    }

    func decodeArray(frame: Int, part10: Data) async throws -> DicomDecodedFrame {
        _ = try decodedByteCount()
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
        let decoded = try await reader.frame(at: 0)
        return DicomDecodedFrame(index: frame, pixels: decoded.pixels,
            metadata: reader.makeMetadata(width: decoded.metadata.width, height: decoded.metadata.height,
                                          frameCount: frameCount, frameIndex: 0,
                                          codestreamPrecision: decoded.metadata.bitsStored,
                                          decodedSampleBits: decoded.metadata.bitsAllocated))
    }

    func decodePartial(frame: Int, part10: Data, request: DicomPartialFrameDecodeRequest) async throws -> DicomPartialFrameDecodeResult {
        _ = try decodedByteCount()
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
        let result = try await reader.frame(at: 0, partial: request)
        let decoded = DicomDecodedFrame(index: frame, pixels: result.frame.pixels,
            metadata: reader.makeMetadata(width: result.frame.metadata.width, height: result.frame.metadata.height,
                                          frameCount: frameCount, frameIndex: 0,
                                          codestreamPrecision: result.frame.metadata.bitsStored,
                                          decodedSampleBits: result.frame.metadata.bitsAllocated))
        return DicomPartialFrameDecodeResult(frame: decoded, decodedSourceRegion: result.decodedSourceRegion,
            coordinateTransform: result.coordinateTransform, deliveredQualityLayer: result.deliveredQualityLayer,
            qualityState: result.qualityState, execution: result.execution, codecBytesAvoided: result.codecBytesAvoided)
    }
}
