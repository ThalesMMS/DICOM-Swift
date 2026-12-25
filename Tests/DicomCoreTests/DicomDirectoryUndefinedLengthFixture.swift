//
//  DicomDirectoryUndefinedLengthFixture.swift
//  DicomCoreTests
//
//  Re-encodes the DICOMDIR of `DicomDirectoryWriter` with sequences and items of undefined length, which end at
//  their delimitation items (PS3.5 7.5.2), and moves the record offsets to the new item positions (issue #3868).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
@testable import DicomCore

enum DicomDirectoryUndefinedLengthFixture {
    static let referencedImageSequence = 0x0008_1140

    /// `directory` with the Directory Record Sequence, its items, or both of undefined length. The Referenced Image
    /// Sequence of a record, when it has one, takes the same form.
    static func data(from directory: DicomDirectory, undefinedSequence: Bool, undefinedItems: Bool) throws -> Data {
        let encoded = reencoding(0x0004_1220, in: try DicomDirectoryWriter.part10Data(from: directory),
                                 undefinedSequence: undefinedSequence, undefinedItems: undefinedItems)
        var data = encoded.data
        for tag in [0x0004_1200, 0x0004_1202, 0x0004_1400, 0x0004_1420] {
            let header = tagBytes(tag) + Data("UL".utf8) + Data([4, 0])
            var searchOffset = 0
            while let range = data[searchOffset...].range(of: header) {
                if let moved = encoded.itemOffsets[Int(uint32(in: data, at: range.upperBound))] {
                    data.replaceSubrange(range.upperBound..<range.upperBound + 4, with: uint32Bytes(UInt32(moved)))
                }
                searchOffset = range.upperBound
            }
        }
        return data
    }

    /// The data with its sequence `tag` re-encoded, and the new offset of each item of that sequence by its old one.
    private static func reencoding(_ tag: Int, in data: Data, undefinedSequence: Bool,
                                   undefinedItems: Bool) -> (data: Data, itemOffsets: [Int: Int]) {
        guard let header = data.range(of: tagBytes(tag) + Data("SQ".utf8) + Data([0, 0])) else { return (data, [:]) }
        let start = header.upperBound + 4
        let end = start + Int(uint32(in: data, at: header.upperBound))
        var items = Data()
        var itemOffsets: [Int: Int] = [:]
        var cursor = start
        while cursor < end {
            let content = cursor + 8..<cursor + 8 + Int(uint32(in: data, at: cursor + 4))
            let item = reencoding(referencedImageSequence, in: Data(data[content]),
                                  undefinedSequence: undefinedSequence, undefinedItems: undefinedItems).data
            itemOffsets[cursor] = start + items.count
            items += tagBytes(0xFFFE_E000) + uint32Bytes(undefinedItems ? .max : UInt32(item.count)) + item
            if undefinedItems { items += tagBytes(0xFFFE_E00D) + uint32Bytes(0) }
            cursor = content.upperBound
        }
        if undefinedSequence { items += tagBytes(0xFFFE_E0DD) + uint32Bytes(0) }
        let length = uint32Bytes(undefinedSequence ? .max : UInt32(items.count))
        return (Data(data[..<header.upperBound]) + length + items + Data(data[end...]), itemOffsets)
    }

    private static func tagBytes(_ tag: Int) -> Data {
        Data([UInt8(tag >> 16 & 0xFF), UInt8(tag >> 24 & 0xFF), UInt8(tag & 0xFF), UInt8(tag >> 8 & 0xFF)])
    }

    private static func uint32Bytes(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func uint32(in data: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << (8 * UInt32($1)) }
    }
}
