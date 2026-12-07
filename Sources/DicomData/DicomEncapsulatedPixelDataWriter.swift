//
//  DicomEncapsulatedPixelDataWriter.swift
//  DicomData
//
//  Encodes compressed fragments as the value of an encapsulated Pixel Data element (PS3.5 A.4), with its Basic or
//  Extended Offset Table.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Encodes compressed fragments as the value of an encapsulated Pixel Data element (PS3.5 A.4).
package enum DicomEncapsulatedPixelDataWriter {
    /// The fragments' item offsets do not fit the 64-bit Extended Offset Table.
    package struct OffsetsExceedTableRange: Error, Equatable, Sendable {
        package init() {}
    }

    /// The item stream of `fragments`, one item per fragment after the Basic Offset Table item, closed by the
    /// Sequence Delimitation Item. Odd fragments are padded with a zero byte. The Basic Offset Table holds the
    /// fragment offsets unless it is asked empty or an offset passes 32 bits; then, or when forced, the offsets and
    /// unpadded lengths are returned as the values of the Extended Offset Table attributes and the Basic Offset
    /// Table stays empty.
    package static func encapsulate(
        fragments: [Data],
        forceExtendedOffsets: Bool = false,
        emptyBasicOffsetTable: Bool = false
    ) throws -> (
        pixelData: Data,
        extendedOffsetTable: Data?,
        extendedOffsetTableLengths: Data?
    ) {
        let paddedFragments = fragments.map { fragment -> Data in
            guard !fragment.count.isMultiple(of: 2) else { return fragment }
            var padded = fragment
            padded.append(0x00)
            return padded
        }
        var offsets: [UInt64] = []
        var running: UInt64 = 0
        for fragment in paddedFragments {
            offsets.append(running)
            let itemLength = UInt64(fragment.count) + 8
            let next = running.addingReportingOverflow(itemLength)
            guard !next.overflow else { throw OffsetsExceedTableRange() }
            running = next.partialValue
        }
        let useExtendedOffsets = forceExtendedOffsets
            || offsets.contains { $0 > UInt64(UInt32.max) }
        var basicOffsetTable = Data()
        if !useExtendedOffsets, !emptyBasicOffsetTable {
            for offset in offsets {
                let value = UInt32(offset)
                withUnsafeBytes(of: value.littleEndian) {
                    basicOffsetTable.append(contentsOf: $0)
                }
            }
        }

        var data = Data()
        appendItem(basicOffsetTable, to: &data)
        for fragment in paddedFragments {
            appendItem(fragment, to: &data)
        }
        // Sequence delimiter.
        data.append(contentsOf: [0xFE, 0xFF, 0xDD, 0xE0, 0x00, 0x00, 0x00, 0x00])
        guard useExtendedOffsets else { return (data, nil, nil) }
        var extendedOffsets = Data()
        var extendedLengths = Data()
        // EOT lengths exclude item padding; offsets still include the stored items.
        for (offset, fragment) in zip(offsets, fragments) {
            withUnsafeBytes(of: offset.littleEndian) { extendedOffsets.append(contentsOf: $0) }
            let length = UInt64(fragment.count)
            withUnsafeBytes(of: length.littleEndian) { extendedLengths.append(contentsOf: $0) }
        }
        return (data, extendedOffsets, extendedLengths)
    }

    private static func appendItem(_ payload: Data, to data: inout Data) {
        data.append(contentsOf: [0xFE, 0xFF, 0x00, 0xE0])
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(payload)
    }
}
