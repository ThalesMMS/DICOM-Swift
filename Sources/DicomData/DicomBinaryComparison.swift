//
//  DicomBinaryComparison.swift
//  DicomData
//
//  The bytes of two DICOM files, aligned element by element (PS3.5 7.1, 7.5, A.4): each file is
//  cut into blocks (preamble, DICM, each element, Sequence and Item headers, delimitation items,
//  fragments, bytes no element accounts for), the blocks of one are paired with those of the other
//  by their path of tags, and each pair is compared byte for byte.
//
//  The block model and the alignment are ported from DcmSwift (OPALE-dev/DcmSwift,
//  Sources/DcmSwift/Data/DICOMBinaryComparison.swift, commit cec65b7), MIT License,
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr. The walk that cuts a file into blocks is this
//  package's own: it reads the bytes as written, without building a data set.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Two files' bytes, block by block.
public struct DicomBinaryComparison: Equatable, Sendable {
    /// What a block of bytes holds.
    public enum Role: String, Equatable, Sendable {
        /// The 128-byte preamble (PS3.10 7.1).
        case preamble
        /// The prefix "DICM".
        case prefix
        /// A whole element that is not a Sequence: tag, VR, length, value.
        case element
        /// The tag, VR and length of a Sequence, or of encapsulated Pixel Data.
        case sequenceHeader
        /// The tag and length of an Item, or of a fragment.
        case itemHeader
        /// The value of a fragment of encapsulated Pixel Data, the Basic Offset Table included.
        case fragment
        /// An Item or Sequence Delimitation Item.
        case delimiter
        /// A data set compressed by a Deflate transfer syntax, compared as bytes.
        case deflated
        /// Bytes no element accounts for.
        case unparsed
    }

    public enum Kind: String, Equatable, Sendable, CaseIterable {
        /// In both, at the same place in the order, with the same bytes.
        case equal
        /// In both, at the same place, with other bytes.
        case changed
        /// In the second file only.
        case inserted
        /// In the first file only.
        case removed
        /// In both, in another order of the blocks; its bytes may differ too.
        case moved
    }

    /// A block of one file.
    public struct Segment: Equatable, Sendable {
        public let range: Range<Int>
        public let role: Role
        /// From a top-level element; the last component names the block. Empty for the preamble and the prefix.
        public let path: DicomTagPath
        /// The VR as its two letters, for an element or a Sequence in an Explicit VR encoding.
        public let vr: String?
        /// The Value Length as read; nil for an undefined length.
        public let length: Int?
        /// The Sequences above the block.
        public let depth: Int
        /// The bytes before the value: tag, VR and length.
        let headerLength: Int
        /// Its key in the pairing: the path, the role, and the rank of a repeated key.
        let key: String
    }

    /// A block of one file, the other, or both.
    public struct Block: Equatable, Sendable {
        public let kind: Kind
        public let left: Segment?
        public let right: Segment?
        /// For a block in both: the positions where the bytes differ, relative to the start of each; past the
        /// shorter, the rest.
        public let differingBytes: Int
        /// Whether the header (tag, VR, length) or the value differs.
        public let headerChanged: Bool
        public let valueChanged: Bool

        public var path: DicomTagPath { left?.path ?? right?.path ?? DicomTagPath(components: []) }
        public var role: Role { left?.role ?? right?.role ?? .unparsed }
        public var depth: Int { left?.depth ?? right?.depth ?? 0 }
        /// Whether it differs in any way.
        public var differs: Bool { kind != .equal }
    }

    /// Bytes equal, modified, inserted and removed.
    public struct Summary: Equatable, Sendable {
        public var equal = 0
        public var modified = 0
        public var inserted = 0
        public var removed = 0

        public init(equal: Int = 0, modified: Int = 0, inserted: Int = 0, removed: Int = 0) {
            self.equal = equal
            self.modified = modified
            self.inserted = inserted
            self.removed = removed
        }
    }

    /// The blocks in the order of the first file, those of the second only where they fall between its paired
    /// blocks; moved blocks at their place in the first file.
    public let blocks: [Block]
    /// The Transfer Syntax UID the File Meta declares, when there is one.
    public let leftTransferSyntaxUID: String?
    public let rightTransferSyntaxUID: String?
    public let leftSize: Int
    public let rightSize: Int

    /// Compares two files: Part 10, or a data set without File Meta, which is read as little endian with the
    /// VR encoding its first element shows.
    public init(left: Data, right: Data) {
        // Offsets count from zero, whatever slice was given.
        let leftBytes = Data(left), rightBytes = Data(right)
        let a = Self.segments(of: leftBytes), b = Self.segments(of: rightBytes)
        blocks = Self.align(a.segments, leftBytes, b.segments, rightBytes)
        leftTransferSyntaxUID = a.transferSyntaxUID
        rightTransferSyntaxUID = b.transferSyntaxUID
        leftSize = leftBytes.count
        rightSize = rightBytes.count
    }

    public var isIdentical: Bool { blocks.allSatisfy { !$0.differs } }

    public var summary: Summary {
        var summary = Summary()
        for block in blocks {
            switch block.kind {
            case .inserted: summary.inserted += block.right?.range.count ?? 0
            case .removed: summary.removed += block.left?.range.count ?? 0
            case .equal, .changed, .moved:
                let left = block.left?.range.count ?? 0, right = block.right?.range.count ?? 0
                let common = min(left, right)
                // Past the shorter, the bytes are inserted or removed, not modified.
                let differing = min(block.differingBytes - abs(left - right), common)
                summary.modified += differing
                summary.equal += common - differing
                summary.inserted += max(0, right - left)
                summary.removed += max(0, left - right)
            }
        }
        return summary
    }

    // MARK: Segments

    /// Sequences nested deeper than this are kept as one element block.
    static let maximumDepth = 64

    static func segments(of bytes: Data) -> (segments: [Segment], transferSyntaxUID: String?) {
        var walk = Walk(bytes: bytes)
        var offset = 0
        if DicomPart10FileMetaParser.hasPart10Prefix(bytes) {
            walk.add(0..<128, .preamble, [], headerLength: 0, depth: 0)
            walk.add(128..<132, .prefix, [], headerLength: 0, depth: 0)
            offset = 132
        }
        // File Meta is Explicit VR Little Endian (PS3.10 7.1) and ends where group 0002 does.
        let fileMeta = Encoding(explicitVR: true, littleEndian: true)
        var transferSyntaxUID: String?
        while let header = walk.header(at: offset, fileMeta, end: bytes.count), header.tag >> 16 == 0x0002,
              let length = header.length, offset + header.size + length <= bytes.count {
            if header.tag == 0x0002_0010 {
                transferSyntaxUID = String(decoding: bytes[(offset + header.size)..<(offset + header.size + length)], as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
            }
            walk.add(offset..<(offset + header.size + length), .element, [.init(tag: header.tag)], vr: header.vr, length: length,
                     headerLength: header.size, depth: 0)
            offset += header.size + length
        }
        let syntax = transferSyntaxUID.flatMap(DicomTransferSyntax.init(uid:))
        if syntax?.usesDataSetDeflate == true {
            walk.add(offset..<bytes.count, .deflated, [], headerLength: 0, depth: 0)
        } else {
            let encoding: Encoding
            if let syntax {
                encoding = Encoding(explicitVR: syntax.isExplicitVR, littleEndian: !syntax.isBigEndian)
            } else if transferSyntaxUID != nil {
                // A syntax this package does not know: every encapsulated syntax is Explicit VR Little Endian.
                encoding = fileMeta
            } else {
                encoding = Encoding(explicitVR: walk.header(at: offset, fileMeta, end: bytes.count) != nil, littleEndian: true)
            }
            _ = walk.dataSet(from: offset, to: bytes.count, encoding, parent: [], depth: 0, inItem: false)
        }
        return (walk.finished(), transferSyntaxUID)
    }

    struct Encoding {
        var explicitVR: Bool
        var littleEndian: Bool
    }

    struct Header {
        var tag: Int
        var vr: String?
        /// nil for an undefined length.
        var length: Int?
        var size: Int
    }

    struct Walk {
        let bytes: Data
        let dictionary = DCMDictionary()
        var found: [Segment] = []
        var counts: [String: Int] = [:]

        mutating func add(_ range: Range<Int>, _ role: Role, _ path: [DicomTagPath.Component], vr: String? = nil,
                          length: Int? = nil, headerLength: Int, depth: Int) {
            guard range.lowerBound >= 0, range.upperBound <= bytes.count, !range.isEmpty else { return }
            let path = DicomTagPath(components: path)
            let base = path.description + "|" + role.rawValue
            let rank = counts[base, default: 0]
            counts[base] = rank + 1
            found.append(Segment(range: range, role: role, path: path, vr: vr, length: length, depth: depth,
                                 headerLength: min(headerLength, range.count), key: rank == 0 ? base : "\(base)#\(rank)"))
        }

        func uint16(_ offset: Int, _ littleEndian: Bool) -> Int {
            let first = Int(bytes[offset]), second = Int(bytes[offset + 1])
            return littleEndian ? first | second << 8 : first << 8 | second
        }

        func uint32(_ offset: Int, _ littleEndian: Bool) -> Int {
            littleEndian ? uint16(offset, true) | uint16(offset + 2, true) << 16
                : uint16(offset, false) << 16 | uint16(offset + 2, false)
        }

        /// The header of the element at `offset`, or nil when the bytes there are none: too few, or, in an
        /// Explicit VR encoding, without a VR.
        func header(at offset: Int, _ encoding: Encoding, end: Int) -> Header? {
            guard offset + 8 <= end else { return nil }
            let tag = uint16(offset, encoding.littleEndian) << 16 | uint16(offset + 2, encoding.littleEndian)
            func length(_ value: Int) -> Int? { value == 0xFFFF_FFFF ? nil : value }
            // Items and delimitation items carry no VR in any encoding (PS3.5 7.5).
            guard encoding.explicitVR, tag >> 16 != 0xFFFE else {
                return Header(tag: tag, vr: nil, length: length(uint32(offset + 4, encoding.littleEndian)), size: 8)
            }
            guard let vr = DicomVR(rawValue: Int(bytes[offset + 4]) << 8 | Int(bytes[offset + 5])), vr != .unknown,
                  vr != .implicitRaw else { return nil }
            guard vr.uses32BitLength else {
                return Header(tag: tag, vr: vr.code, length: uint16(offset + 6, encoding.littleEndian), size: 8)
            }
            guard offset + 12 <= end else { return nil }
            return Header(tag: tag, vr: vr.code, length: length(uint32(offset + 8, encoding.littleEndian)), size: 12)
        }

        /// Cuts the elements from `start` up to `end`, or up to the Item Delimitation Item that ends an item of
        /// undefined length; returns the offset just past what it cut.
        mutating func dataSet(from start: Int, to end: Int, _ encoding: Encoding, parent: [DicomTagPath.Component],
                              depth: Int, inItem: Bool) -> Int {
            var offset = start
            while let header = header(at: offset, encoding, end: end) {
                let path = parent + [DicomTagPath.Component(tag: header.tag)]
                if header.tag >> 16 == 0xFFFE {
                    add(offset..<(offset + 8), .delimiter, parent, headerLength: 8, depth: depth)
                    offset += 8
                    if inItem, header.tag == 0xFFFE_E00D { return offset }
                    continue
                }
                let valueStart = offset + header.size
                let encapsulated = header.tag == 0x7FE0_0010 && header.length == nil
                let isSequence = header.vr == "SQ" || (header.length == nil && !encapsulated)
                    || (header.vr == nil && dictionary.vrCode(forTag: header.tag) == "SQ")
                guard depth < DicomBinaryComparison.maximumDepth, isSequence || encapsulated else {
                    // A value that runs past the end is cut there; what follows it stays unparsed.
                    guard let length = header.length, valueStart + length <= end else { return offset }
                    add(offset..<(valueStart + length), .element, path, vr: header.vr, length: length,
                        headerLength: header.size, depth: depth)
                    offset = valueStart + length
                    continue
                }
                add(offset..<valueStart, .sequenceHeader, path, vr: header.vr, length: header.length,
                    headerLength: header.size, depth: depth)
                let sequenceEnd = header.length.map { min(valueStart + $0, end) } ?? end
                // An undefined-length UN value is a Sequence in Implicit VR Little Endian (PS3.5 6.2.2).
                let inner = header.vr == "UN" ? Encoding(explicitVR: false, littleEndian: true) : encoding
                offset = items(from: valueStart, to: sequenceEnd, inner, tag: header.tag, parent: parent, depth: depth,
                               fragments: encapsulated, delimited: header.length == nil)
                if header.length != nil { offset = max(offset, sequenceEnd) }
            }
            return offset
        }

        /// Cuts the items of a Sequence, or the fragments of encapsulated Pixel Data, and its delimitation item.
        mutating func items(from start: Int, to end: Int, _ encoding: Encoding, tag: Int, parent: [DicomTagPath.Component],
                            depth: Int, fragments: Bool, delimited: Bool) -> Int {
            var offset = start, index = 0
            while offset + 8 <= end {
                let itemTag = uint16(offset, encoding.littleEndian) << 16 | uint16(offset + 2, encoding.littleEndian)
                let value = uint32(offset + 4, encoding.littleEndian)
                let path = parent + [DicomTagPath.Component(tag: tag)]
                if itemTag == 0xFFFE_E0DD {
                    add(offset..<(offset + 8), .delimiter, path, headerLength: 8, depth: depth)
                    return offset + 8
                }
                guard itemTag == 0xFFFE_E000 else { return offset }
                let itemPath = parent + [DicomTagPath.Component(tag: tag, item: .index(index))]
                let length: Int? = value == 0xFFFF_FFFF ? nil : value
                add(offset..<(offset + 8), .itemHeader, itemPath, length: length, headerLength: 8, depth: depth + 1)
                offset += 8
                if fragments {
                    guard let length, offset + length <= end else { return offset }
                    add(offset..<(offset + length), .fragment, itemPath, length: length, headerLength: 0, depth: depth + 1)
                    offset += length
                } else {
                    let itemEnd = length.map { min(offset + $0, end) } ?? end
                    offset = dataSet(from: offset, to: itemEnd, encoding, parent: itemPath, depth: depth + 1, inItem: length == nil)
                    if length != nil { offset = max(offset, itemEnd) }
                }
                index += 1
            }
            return offset
        }

        /// In order, without overlaps; the gaps, unparsed, named after the block before them.
        func finished() -> [Segment] {
            var result: [Segment] = []
            var position = 0
            func gap(upTo end: Int) {
                guard end > position else { return }
                result.append(Segment(range: position..<end, role: .unparsed, path: result.last?.path ?? DicomTagPath(components: []),
                                      vr: nil, length: nil, depth: result.last?.depth ?? 0, headerLength: 0,
                                      key: "gap after " + (result.last?.key ?? "start")))
            }
            for segment in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where segment.range.lowerBound >= position {
                gap(upTo: segment.range.lowerBound)
                result.append(segment)
                position = segment.range.upperBound
            }
            gap(upTo: bytes.count)
            return result
        }
    }

    // MARK: Alignment

    /// Pairs the segments by key; the longest run of pairs in the same order on both sides stays in place, the
    /// other pairs are moved.
    static func align(_ a: [Segment], _ aBytes: Data, _ b: [Segment], _ bBytes: Data) -> [Block] {
        var bIndex: [String: Int] = [:]
        for (index, segment) in b.enumerated() { bIndex[segment.key] = index }
        // The pairs in the order of the first file.
        let pairs: [(Int, Int)] = a.enumerated().compactMap { index, segment in bIndex[segment.key].map { (index, $0) } }
        let inPlace = Set(longestIncreasing(pairs.map(\.1)).map { pairs[$0].0 })
        let pairedB = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, $0.1) })
        let bPaired = Set(pairs.map(\.1))

        func compared(moved: Bool, _ left: Segment, _ right: Segment) -> Block {
            let l = aBytes.subdata(in: left.range), r = bBytes.subdata(in: right.range)
            var differing = abs(l.count - r.count)
            l.withUnsafeBytes { (lb: UnsafeRawBufferPointer) in
                r.withUnsafeBytes { (rb: UnsafeRawBufferPointer) in
                    for index in 0..<min(lb.count, rb.count) where lb[index] != rb[index] { differing += 1 }
                }
            }
            let headerChanged = l.prefix(left.headerLength) != r.prefix(right.headerLength)
            let valueChanged = l.dropFirst(left.headerLength) != r.dropFirst(right.headerLength)
            return Block(kind: moved ? .moved : (differing == 0 ? .equal : .changed), left: left, right: right,
                         differingBytes: differing, headerChanged: headerChanged, valueChanged: valueChanged)
        }

        var blocks: [Block] = []
        var nextB = 0
        /// The blocks of the second file only, up to a position in it.
        func insertions(upTo end: Int) {
            while nextB < end {
                if !bPaired.contains(nextB) {
                    blocks.append(Block(kind: .inserted, left: nil, right: b[nextB], differingBytes: b[nextB].range.count,
                                        headerChanged: false, valueChanged: false))
                }
                nextB += 1
            }
        }
        for (index, segment) in a.enumerated() {
            if let other = pairedB[index] {
                if inPlace.contains(index) {
                    insertions(upTo: other)
                    blocks.append(compared(moved: false, segment, b[other]))
                    nextB = max(nextB, other + 1)
                } else {
                    blocks.append(compared(moved: true, segment, b[other]))
                }
            } else {
                blocks.append(Block(kind: .removed, left: segment, right: nil, differingBytes: segment.range.count,
                                    headerChanged: false, valueChanged: false))
            }
        }
        insertions(upTo: b.count)
        return blocks
    }

    /// The indexes of a longest strictly increasing subsequence.
    static func longestIncreasing(_ values: [Int]) -> [Int] {
        var tails: [Int] = [], previous = [Int](repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]] < value { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var result: [Int] = []
        var current = tails.last ?? -1
        while current >= 0 { result.append(current); current = previous[current] }
        return result.reversed()
    }
}
