//
//  SiemensCSAScrubber.swift
//  DicomCore
//
//  Clears the bytes a Siemens CSA writer leaves uninitialised in an SV10 or NOSV header: after the
//  NUL of each name, VR and value, and in the padding of each value. Those bytes can hold leftovers
//  of other memory, such as personal data; the header reads the same without them.
//

import Foundation

/// Clears the bytes a Siemens CSA writer leaves uninitialised in a CSA header (0029,xx10 and 0029,xx20 under
/// "SIEMENS CSA HEADER"): after the NUL of each name, VR and value, and in the padding of each value. Those bytes
/// can hold leftovers of other memory, such as personal data; the header reads the same without them.
public enum SiemensCSAScrubber {
    private static let elementHeaderBytes = 64 + 4 + 4 + 4 + 4 + 4
    private static let itemHeaderBytes = 16
    private static let maximumElements = 4096
    private static let maximumItems = 65536

    /// The header with its uninitialised bytes zeroed and the count of nonzero bytes cleared; nil when the blob
    /// does not follow the layout with the "SV10" signature or the older one without it, so it cannot be scrubbed.
    public static func scrub(_ data: Data) -> (data: Data, clearedByteCount: Int)? {
        var walker = Walker(bytes: [UInt8](data))
        let hasSignature = walker.bytes.starts(with: Array("SV10".utf8))
        if hasSignature { walker.position = 8 }
        guard let count = walker.uint32(), walker.uint32() == 77, count <= maximumElements,
              count * elementHeaderBytes <= walker.remaining else { return nil }
        var firstElementItems = 0
        for index in 0..<count {
            guard walker.skip(64) else { return nil }
            walker.clearAfterNUL(walker.position - 64..<walker.position)
            guard walker.uint32() != nil, walker.skip(4), walker.bytes[walker.position - 2] == 0 else { return nil }
            walker.clearAfterNUL(walker.position - 4..<walker.position)
            guard walker.uint32() != nil, let items = walker.uint32(), let marker = walker.uint32(), marker == 77 || marker == 205,
                  items <= maximumItems, items * itemHeaderBytes <= walker.remaining else { return nil }
            if index == 0 { firstElementItems = items }
            for _ in 0..<items {
                guard let first = walker.uint32(), let second = walker.uint32(), let itemMarker = walker.uint32(),
                      walker.uint32() != nil, itemMarker == 77 || itemMarker == 205 else { return nil }
                // Without the signature the length is the first field less the item count of the first element.
                let length = hasSignature ? second : first - firstElementItems
                guard length >= 0, walker.skip(length) else { return nil }
                walker.clearAfterNUL(walker.position - length..<walker.position)
                // Values are padded to a multiple of four bytes; the last pad may be missing at the end of the blob.
                let pad = min((4 - length % 4) % 4, walker.remaining)
                walker.clear(walker.position..<walker.position + pad)
                walker.position += pad
            }
        }
        return (Data(walker.bytes), walker.cleared)
    }

    private struct Walker {
        var bytes: [UInt8]
        var position = 0
        var cleared = 0

        var remaining: Int { bytes.count - position }

        mutating func skip(_ count: Int) -> Bool {
            guard count >= 0, count <= remaining else { return false }
            position += count
            return true
        }

        mutating func uint32() -> Int? {
            guard remaining >= 4 else { return nil }
            defer { position += 4 }
            return Int(bytes[position]) | Int(bytes[position + 1]) << 8 | Int(bytes[position + 2]) << 16 | Int(bytes[position + 3]) << 24
        }

        mutating func clear(_ range: Range<Int>) {
            for index in range where bytes[index] != 0 {
                bytes[index] = 0
                cleared += 1
            }
        }

        mutating func clearAfterNUL(_ range: Range<Int>) {
            guard let terminator = bytes[range].firstIndex(of: 0) else { return }
            clear(terminator + 1..<range.upperBound)
        }
    }
}
