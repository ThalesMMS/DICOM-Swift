//
//  DicomSourceFrameIndex.swift
//  DicomCore
//
//  Revision-bound frame addresses, independent of materialized pixels. Native indexing stores one
//  stride, even for billions of frames; encapsulated indexing has an explicit budget.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Revision-bound frame addresses, independent of materialized pixels. Native indexing
/// stores one stride, even for billions of frames; encapsulated indexing has an explicit budget.
public struct DicomSourceFrameIndex: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case invalidLayout
        case unsupportedLayout(String)
        case invalidOffsetTable
        case invalidFragmentation(String)
        case ambiguousFrameBoundaries
        case truncatedItems
        case indexLimit
        case boundaryScanLimit
        case frameLimit
        case invalidPadding
    }

    public let metadata: DicomSourceMetadata
    public let frameCount: Int
    /// Single-frame storage shape; original frame count remains `frameCount`.
    public let nativeLayout: DicomPixelDataDescriptor?
    public let encapsulatedLayout: DicomEncapsulatedPixelDataDescriptor?
    /// Issue #3362: how native Pixel Data under Bits Allocated 12 is stored, told apart by its length as
    /// `DCMDecoder` tells it (issue #3342); nil for any other Bits Allocated. `nativeLayout` then describes the
    /// 16-bit words the frames are read as.
    var nativeTwelveBitStorage: NativeTwelveBitStorage?

    enum NativeTwelveBitStorage: Sendable {
        /// 16-bit words: the attribute is wrong and the frames are addressed as words.
        case words
        /// Packed 12-bit samples: a frame starts on a bit boundary, which is a half byte for every other frame of
        /// an odd sample count.
        case packed
    }

    public static func build(from source: DicomByteSource, metadata: DicomSourceMetadata,
                             maximumIndexBytes: Int = 32 * 1024 * 1024,
                             maximumBoundaryScanBytes: Int = 64 * 1024 * 1024) async throws -> Self {
        guard source.revision == metadata.sourceRevision else { throw DicomByteSource.Failure.changed }
        try await source.checkOpen()
        guard let pixels = metadata.pixelDataRange else { throw DicomDecodedFrameReader.ReadError.noPixelData }
        let dataSet = metadata.dataSet
        let frames = dataSet.int(for: .numberOfFrames) ?? (dataSet[.numberOfFrames] == nil ? 1 : 0)
        guard frames > 0 else { throw Failure.invalidLayout }
        if metadata.pixelDataIsEncapsulated {
            guard metadata.pixelDataTag == DicomTag.pixelData.rawValue else { throw Failure.invalidLayout }
            let descriptor = try await DicomEncapsulatedPixelDataParser().parse(
                source: source, pixelDataRange: pixels, numberOfFrames: frames, transferSyntax: metadata.transferSyntax,
                extendedOffsetTableData: dataSet[.extendedOffsetTable]?.bytesValue,
                extendedOffsetTableLengthsData: dataSet[.extendedOffsetTableLengths]?.bytesValue,
                maximumIndexBytes: maximumIndexBytes, maximumBoundaryScanBytes: maximumBoundaryScanBytes
            )
            return Self(metadata: metadata, frameCount: frames, nativeLayout: nil, encapsulatedLayout: descriptor)
        }
        guard [.implicitVRLittleEndian, .explicitVRLittleEndian, .explicitVRBigEndian].contains(metadata.transferSyntax) else {
            throw Failure.unsupportedLayout(metadata.transferSyntax.rawValue)
        }
        let declaredAllocated = dataSet.int(for: .bitsAllocated) ?? 0
        // Issue #3362: Bits Allocated 12 is no word size of native Pixel Data. The frames are 16-bit words, in
        // 16-bit words already or packed 12-bit samples; which one is decided below from the value's length.
        let allocated = declaredAllocated == 12 ? 16 : declaredAllocated
        guard [1, 8, 16, 32, 64].contains(allocated) else { throw Failure.invalidLayout }
        let floatWidth: Int? = metadata.pixelDataTag == 0x7FE00008 ? 32 : (metadata.pixelDataTag == 0x7FE00009 ? 64 : nil)
        let stored = dataSet.int(for: .bitsStored) ?? allocated
        let highBit = dataSet.int(for: .highBit).map { DicomHighBit.effective(declared: $0, bitsStored: stored) }
            ?? allocated - 1
        guard floatWidth == nil || floatWidth == allocated,
              stored > 0, stored <= allocated, highBit >= stored - 1, highBit < allocated,
              let descriptor = DicomPixelDataDescriptor(
                rows: dataSet.int(for: .rows) ?? 0, columns: dataSet.int(for: .columns) ?? 0,
                numberOfFrames: 1, bitsAllocated: allocated, bitsStored: stored, highBit: highBit,
                pixelRepresentation: dataSet.int(for: .pixelRepresentation) ?? 0,
                samplesPerPixel: dataSet.int(for: .samplesPerPixel) ?? 1,
                planarConfiguration: dataSet.int(for: .planarConfiguration),
                photometricInterpretation: dataSet.string(for: .photometricInterpretation) ?? "MONOCHROME2",
                pixelDataOffset: 0,
                eightBitSamplesAreWordSwapped: metadata.transferSyntax == .explicitVRBigEndian
                    && allocated == 8 && metadata.pixelDataVR == .OW) else { throw Failure.invalidLayout }
        let totalBits = descriptor.bitsPerFrame.multipliedReportingOverflow(by: frames)
        guard !totalBits.overflow else { throw Failure.invalidLayout }
        let totalBytes = totalBits.partialValue / 8 + (totalBits.partialValue % 8 == 0 ? 0 : 1)
        if declaredAllocated == 12 {
            guard metadata.pixelDataTag == DicomTag.pixelData.rawValue else { throw Failure.invalidLayout }
            let packedBits = totalBits.partialValue / 16 * 12
            let packedBytes = packedBits / 8 + (packedBits % 8 == 0 ? 0 : 1)
            let storage: NativeTwelveBitStorage
            if pixels.count >= totalBytes {
                storage = .words
            } else if metadata.transferSyntax != .explicitVRBigEndian,
                      pixels.count == packedBytes || pixels.count == packedBytes + packedBytes % 2 {
                storage = .packed
            } else {
                throw Failure.unsupportedLayout("Native Pixel Data under Bits Allocated 12 has \(pixels.count) bytes: "
                    + "neither packed 12-bit samples (\(packedBytes) bytes) nor 16-bit words (\(totalBytes) bytes)")
            }
            return Self(metadata: metadata, frameCount: frames, nativeLayout: descriptor, encapsulatedLayout: nil,
                        nativeTwelveBitStorage: storage)
        }
        // Bytes beyond the declared frames (and the even-length pad) do not change where the frames are: they are
        // addressed from the start, as GDCM, DCMTK and pydicom read them, and reported by `excessPixelDataBytes`
        // (issue #3043). A shorter value cannot hold the frames and stays refused.
        guard totalBytes <= pixels.count else { throw Failure.invalidLayout }
        return Self(metadata: metadata, frameCount: frames, nativeLayout: descriptor, encapsulatedLayout: nil)
    }

    /// Native Pixel Data bytes beyond the declared frames and the one pad byte of an odd length: 0 for a conformant
    /// value. A non-zero count is a typed diagnostic of a damaged or mis-described object (PS3.5 8.1.1).
    public var excessPixelDataBytes: Int {
        guard let frameBits = nativeFrameBits, let pixels = metadata.pixelDataRange else { return 0 }
        let bits = frameBits * frameCount
        let bytes = bits / 8 + (bits % 8 == 0 ? 0 : 1)
        return max(0, pixels.count - bytes - bytes % 2)
    }

    /// Exact source ranges for one frame. Native packed-bit ranges may overlap a byte;
    /// `packedBitOffset` identifies the first meaningful bit within the returned bytes.
    public func ranges(forFrame index: Int) throws -> [Range<Int>] {
        guard index >= 0, index < frameCount else {
            throw DicomDecodedFrameReader.ReadError.frameIndexOutOfRange(index: index, frameCount: frameCount)
        }
        if let layout = nativeLayout, let frameBits = nativeFrameBits, let pixels = metadata.pixelDataRange {
            let firstBit = index * frameBits
            let lastBit = firstBit + frameBits
            var first = firstBit / 8
            var end = lastBit / 8 + (lastBit % 8 == 0 ? 0 : 1)
            if layout.eightBitSamplesAreWordSwapped {
                // The samples of one frame live in the 16-bit words covering it, which may start one byte
                // before the frame and end one byte after it when the frame length is odd. The range covers
                // those whole words; `wordSwapLeadingBytes(forFrame:)` says where the frame begins in them.
                first -= first % 2
                end += end % 2
            }
            return [(pixels.lowerBound + first)..<(pixels.lowerBound + min(end, pixels.count))]
        }
        guard let layout = encapsulatedLayout else { throw Failure.invalidLayout }
        return layout.frameFragmentIndexes[index].map { layout.fragments[$0].valueRange }
    }

    /// Bytes of the returned frame range that precede the frame's first sample: 1 when the word covering the
    /// frame start also holds the previous frame's last sample, 0 otherwise (and always 0 unless the samples
    /// are word-swapped). Callers restoring the sample order drop this many bytes after unswapping.
    public func wordSwapLeadingBytes(forFrame index: Int) throws -> Int {
        _ = try ranges(forFrame: index)
        guard let layout = nativeLayout, layout.eightBitSamplesAreWordSwapped else { return 0 }
        return (index * layout.bitsPerFrame / 8) % 2
    }

    public func packedBitOffset(forFrame index: Int) throws -> Int {
        _ = try ranges(forFrame: index)
        return nativeFrameBits.map { (index * $0) % 8 } ?? 0
    }

    /// The bits one native frame takes in the Pixel Data value: the layout's, or three quarters of them when the
    /// 16-bit words it describes are stored as packed 12-bit samples.
    var nativeFrameBits: Int? {
        nativeLayout.map { nativeTwelveBitStorage == .packed ? $0.bitsPerFrame / 16 * 12 : $0.bitsPerFrame }
    }

    /// Materializes just one raw frame. EOT lengths exclude the optional final pad byte.
    public func frameData(at index: Int, from source: DicomByteSource,
                          maximumFrameBytes: Int = 64 * 1024 * 1024) async throws -> Data {
        guard source.revision == metadata.sourceRevision else { throw DicomByteSource.Failure.changed }
        let ranges = try ranges(forFrame: index)
        var length = 0
        for range in ranges {
            guard range.count <= maximumFrameBytes - length else { throw Failure.frameLimit }
            length += range.count
        }
        var result = Data()
        result.reserveCapacity(length)
        for range in ranges {
            try Task.checkCancellation()
            let lease = try await source.read(range)
            result.append(try lease.retainedData())
        }
        await source.recordCompatibilityCopy(length)
        if let exact = encapsulatedLayout?.extendedOffsetTable?.lengths[index], exact < UInt64(result.count) {
            guard result.last == 0 else { throw Failure.invalidPadding }
            result.removeLast()
        }
        try await source.checkOpen()
        return result
    }
}
