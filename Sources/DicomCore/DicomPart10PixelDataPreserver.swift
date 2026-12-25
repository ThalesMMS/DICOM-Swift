//
//  DicomPart10PixelDataPreserver.swift
//  DicomCore
//
//  Extracts the exact Pixel Data value carried by a decoder. Rebuilds the full data set of a
//  decoded Part 10 file, Pixel Data bytes preserved as the decoder reads them.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

/// Extracts the exact Pixel Data value carried by a decoder.
/// Rebuilds the full data set of a decoded Part 10 file, Pixel Data bytes preserved as the decoder reads them: native
/// samples under Bits Allocated 12 are the 16-bit words it reads them as, and Bits Allocated is then 16 (issue #4516).
public enum DicomPart10PixelDataPreserver {
    /// The elements after Pixel Data are part of the data set; one that cannot be read throws (issue #4338).
    public static func dataSet(from decoder: DCMDecoder) throws -> DicomDataSet {
        var source = decoder.dataSet
        guard source.contains(.pixelData) else {
            return source
        }
        source = describingPixelWords(of: decoder, in: source)
        source.set(try pixelDataElement(from: decoder))
        for element in try decoder.elementsAfterPixelData() { source.set(element) }
        return source
    }

    /// `dataSet` with the Bits Allocated of the words ``pixelDataElement(from:)`` gives.
    static func describingPixelWords(of decoder: DCMDecoder, in dataSet: DicomDataSet) -> DicomDataSet {
        guard dataSet.contains(.pixelData), readsTwelveBitAllocationAsWords(decoder) else { return dataSet }
        var result = dataSet
        result.set(DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16]),
                                    name: dataSet[.bitsAllocated]?.name))
        return result
    }

    static func readsTwelveBitAllocationAsWords(_ decoder: DCMDecoder) -> Bool {
        decoder.pixelDataCorrections.contains { $0 == .bitsAllocatedTwelvePacked || $0 == .bitsAllocatedTwelveHoldsWords }
    }

    /// The Pixel Data element of a decoder that has one, with its value as read.
    static func pixelDataElement(from decoder: DCMDecoder) throws -> DicomDataElement {
        if decoder.compressedImage {
            guard let encapsulated = rawEncapsulatedPixelDataRegion(from: decoder) else {
                throw DicomPart10RewriteError.pixelDataUnavailable
            }
            return DicomDataElement(
                tag: DicomTag.pixelData.rawValue,
                vr: .OB,
                value: .bytes(encapsulated)
            )
        }

        guard let descriptor = decoder.pixelDataDescriptor else {
            throw DicomPart10RewriteError.pixelDataUnavailable
        }
        let fileData = decoder.dicomDataSnapshot()
        let start = descriptor.pixelDataOffset
        var length = descriptor.totalPixelBytes
        // A value that goes on after the frames is kept whole: those bytes are part of the element (issue #3436).
        // One byte more is the pad of an odd value, which is not.
        if start >= 4, start <= fileData.count {
            let declared = fileData.dicomInteger(at: start - 4, as: UInt32.self, littleEndian: decoder.littleEndian)
            if declared != UInt32.max, Int(declared) > length + 1 { length = Int(declared) }
        }
        let end = start + length
        guard start >= 0, end >= start, end <= fileData.count else {
            throw DicomPart10RewriteError.pixelDataUnavailable
        }
        var bytes = Data(fileData[start..<end])
        if decoder.nativeEightBitSamplesAreWordSwapped {
            // 8-bit samples in an OW value of Explicit VR Big Endian are byte-swapped 16-bit words (PS3.5 7.6.1.1.1,
            // issue #3436): the value is given in sample order, as its OB form and the frame readers have it.
            let wordEnd = min(fileData.count, end + length % 2)
            bytes = DicomDataSet.swappingByteOrder(of: Data(fileData[start..<wordEnd]), width: 2).prefix(length)
        }
        return DicomDataElement(
            tag: DicomTag.pixelData.rawValue,
            vr: descriptor.bitsAllocated > 8 ? .OW : .OB,
            value: .bytes(bytes)
        )
    }

    /// Includes the Basic Offset Table, fragments, and sequence delimiter.
    public static func rawEncapsulatedPixelDataRegion(from decoder: DCMDecoder) -> Data? {
        guard let descriptor = decoder.encapsulatedPixelDataDescriptor else {
            return nil
        }
        let fileData = decoder.dicomDataSnapshot()
        let start = decoder.offset
        guard start >= 0, start < fileData.count,
              let delimiterOffset = sequenceDelimiterOffset(of: descriptor, in: fileData) else { return nil }
        return Data(fileData[start..<(delimiterOffset + 8)])
    }

    /// Where the Sequence Delimitation Item that ends the encapsulated value starts, nil when it is not there.
    static func sequenceDelimiterOffset(of descriptor: DicomEncapsulatedPixelDataDescriptor, in fileData: Data) -> Int? {
        let delimiterOffset = descriptor.fragments.map(\.itemRange.upperBound).max()
            ?? descriptor.basicOffsetTable.byteRange.upperBound
        guard delimiterOffset + 8 <= fileData.count,
              fileData[delimiterOffset] == 0xFE, fileData[delimiterOffset + 1] == 0xFF,
              fileData[delimiterOffset + 2] == 0xDD, fileData[delimiterOffset + 3] == 0xE0,
              fileData[(delimiterOffset + 4)..<(delimiterOffset + 8)].allSatisfy({ $0 == 0 }) else {
            return nil
        }
        return delimiterOffset
    }
}
