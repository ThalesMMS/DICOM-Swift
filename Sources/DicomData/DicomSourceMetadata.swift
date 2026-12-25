//
//  DicomSourceMetadata.swift
//  DicomData
//
//  Existing value-type metadata plus source-relative bulk offsets. Values are decoded by
//  DicomDataSetParser; this framing scan never materializes top-level Pixel Data.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Existing value-type metadata plus source-relative bulk offsets. Values are decoded
/// by DicomDataSetParser; this framing scan never materializes top-level Pixel Data.
public struct DicomSourceMetadata: Sendable {
    public let dataSet: DicomDataSet
    public let fileMetaInformation: DicomDataSet
    public let transferSyntax: DicomTransferSyntax
    public let sourceRevision: UUID
    public let pixelDataRange: Range<Int>?
    public let pixelDataTag: Int?
    /// Value Representation of the Pixel Data element as encoded in the source (OB or OW). Under Explicit VR
    /// Big Endian an OW element holds 16-bit words even for 8-bit samples (PS3.5 §7.6.1.1.1), so readers need
    /// it to restore the sample order.
    public let pixelDataVR: DicomVR?
    public let pixelDataIsEncapsulated: Bool
    /// Bytes appended to the bounded metadata buffers, excluding allocator bookkeeping.
    public let metadataCopiedBytes: Int
    /// Offsets are relative to the compact metadata buffer, which omits pixel values
    /// but retains a zero-length Pixel Data header for VR validation,
    /// rather than the original file. Empty for compatibility-mode reads.
    public let dataSetDiagnostics: [DicomDataSetReadResult.Diagnostic]
    /// Offsets are relative to the separate File Meta Information buffer.
    public let fileMetaDiagnostics: [DicomDataSetReadResult.Diagnostic]
    /// Partial reads only: the offset in the source of the header of the root element that could not be read, where
    /// the data set returned ends. `dataSetDiagnostics` then ends with `unreadableElement`, which names its tag
    /// (issue #3390). Nil for a source read whole.
    public let unreadableElementSourceOffset: Int?
    /// Display reads only: the root elements of the source that `dataSet` does not hold because their values are
    /// large and no frame is decoded with them (issue #4418). They are in the source, at these ranges: nothing may
    /// write the object from `dataSet` as if it did not have them. Empty for every other read.
    public let omittedElements: [OmittedElement]
    /// The part of `metadataCopiedBytes` that the Per-Frame Functional Groups Sequence takes: the header of one
    /// frame carries one of its items.
    package let perFrameFunctionalGroupsBytes: Int

    /// A root element a display read leaves in the source.
    public struct OmittedElement: Equatable, Sendable {
        public let tag: Int
        public let vr: DicomVR
        /// Where the value is in the source, its sequence delimiter included.
        public let valueRange: Range<Int>
    }

    /// The most metadata a read copies when its caller sets no limit. Each tile of a sparse whole-slide level takes some
    /// 300 bytes of functional groups, so a level within the element budget of `DicomDataSetParseLimits.default` fits:
    /// what opens on the display is also taken from a peer.
    public static let maximumDisplayMetadataBytes = 128 * 1024 * 1024
    /// A value a display read leaves in the source is longer than this.
    static let displayBulkValueBytes = 1024 * 1024

    public enum Failure: Error, Equatable, Sendable {
        case missingPart10Signature
        case missingTransferSyntax
        case nonSeekableTransferSyntax
        case metadataLimit
        case invalidFileMetaLength
        case duplicatePixelData
    }

    /// `fallbackCharacterSet` is the one of `DicomDataSetParser.dataSet(from:startingAt:)`.
    public static func readPart10(from source: DicomByteSource,
                                  maximumMetadataBytes: Int = DicomSourceMetadata.maximumDisplayMetadataBytes,
                                  limits: DicomDataSetParseLimits = .default,
                                  fallbackCharacterSet: DicomSpecificCharacterSet? = nil) async throws -> Self {
        try await readSource(from: source, maximumMetadataBytes: maximumMetadataBytes, limits: limits,
            mode: nil, privateDictionary: .standard, dictionary: DCMDictionary(), maximumDiagnostics: 128,
            fallbackCharacterSet: fallbackCharacterSet)
    }

    /// The metadata to decode and show the frames of a source. Large values that take no part in it stay in the source
    /// and are listed in `omittedElements` (issue #4418): private elements, bulk values outside the Image Pixel,
    /// Pixel Data and overlay groups, and whatever follows Pixel Data. A source whose other metadata passes
    /// `maximumMetadataBytes` is refused with `metadataLimit`.
    public static func readPart10ForDisplay(from source: DicomByteSource,
                                            maximumMetadataBytes: Int = DicomSourceMetadata.maximumDisplayMetadataBytes,
                                            limits: DicomDataSetParseLimits = .default) async throws -> Self {
        try await readSource(from: source, maximumMetadataBytes: maximumMetadataBytes, limits: limits,
            mode: nil, privateDictionary: .standard, dictionary: DCMDictionary(), maximumDiagnostics: 128,
            omitsDisplayBulk: true)
    }

    /// Validates both datasets without materializing top-level Pixel Data. The
    /// diagnostic budget is shared by the file-meta and dataset reports.
    ///
    /// `keepsPartialDataSet`, in recovery only, keeps what precedes a root element of the data set that cannot be
    /// read (the source ends inside it, or its structure is invalid) instead of throwing: for diagnosis and for
    /// objects without pixels, never to accept an image (issue #3390). See `unreadableElementSourceOffset`.
    public static func readPart10(from source: DicomByteSource, mode: DicomDataSetReadMode,
                                  maximumMetadataBytes: Int = DicomSourceMetadata.maximumDisplayMetadataBytes,
                                  limits: DicomDataSetParseLimits = .default,
                                  privateDictionary: DicomPrivateDictionary = .standard,
                                  dictionary: DCMDictionary = DCMDictionary(),
                                  maximumDiagnostics: Int = 128,
                                  keepsPartialDataSet: Bool = false) async throws -> Self {
        try await readSource(from: source, maximumMetadataBytes: maximumMetadataBytes, limits: limits,
            mode: mode, privateDictionary: privateDictionary, dictionary: dictionary, maximumDiagnostics: maximumDiagnostics,
            keepsPartialDataSet: keepsPartialDataSet && mode == .recover)
    }

    private static func readSource(from source: DicomByteSource, maximumMetadataBytes: Int,
                                   limits: DicomDataSetParseLimits, mode: DicomDataSetReadMode?,
                                   privateDictionary: DicomPrivateDictionary, dictionary: DCMDictionary,
                                   maximumDiagnostics: Int, keepsPartialDataSet: Bool = false,
                                   omitsDisplayBulk: Bool = false,
                                   fallbackCharacterSet: DicomSpecificCharacterSet? = nil) async throws -> Self {
        var scanner = Scanner(source: source, maximumBytes: max(0, maximumMetadataBytes), limits: limits)
        let signature = try await scanner.readBytes(132, followedByHeader: true)
        guard signature.suffix(4) == Data("DICM".utf8) else { throw Failure.missingPart10Signature }
        var meta = Data()
        var fileMetaEndOffset: Int?
        while scanner.offset < source.count {
            if scanner.offset == fileMetaEndOffset { break }
            let groupBytes = try await scanner.peekGroup()
            guard groupBytes.dicomInteger(at: 0, as: UInt16.self, littleEndian: true) == 2 else {
                // Compatibility reads take the end of group 0002 when the declared length runs past it (issue #3053).
                if fileMetaEndOffset != nil, mode != nil { throw Failure.invalidFileMetaLength }
                break
            }
            let header = try await scanner.header(syntax: .explicitVRLittleEndian)
            try scanner.append(header.bytes, to: &meta)
            guard header.length != UInt32.max else { throw DicomSequenceValueParserError.unsupportedUndefinedLengthElement(header.tag) }
            if let end = fileMetaEndOffset, scanner.offset > end || Int(header.length) > end - scanner.offset {
                // Issue #3053: a File Meta Information Group Length that ends inside an element is wrong, not a
                // boundary. Compatibility reads walk group 0002 to its end, as GDCM, DCMTK and pydicom do; the
                // validated modes still refuse it. A length that ends on an element boundary is honoured.
                guard mode == nil else { throw Failure.invalidFileMetaLength }
                fileMetaEndOffset = nil
            }
            let value = try await scanner.readMetadataBytes(Int(header.length))
            try scanner.append(value, to: &meta)
            if header.tag == 0x00020000 {
                guard header.vr == .UL, value.count == 4 else { throw Failure.invalidFileMetaLength }
                let length = Int(value.dicomInteger(at: 0, as: UInt32.self, littleEndian: true))
                guard length <= source.count - scanner.offset else { throw Failure.invalidFileMetaLength }
                fileMetaEndOffset = scanner.offset + length
            }
        }
        if mode != nil, fileMetaEndOffset == nil { throw Failure.invalidFileMetaLength }
        if let end = fileMetaEndOffset, scanner.offset != end, mode != nil { throw Failure.invalidFileMetaLength }
        let fileMeta: DicomDataSetReadResult
        if let mode {
            fileMeta = try DicomDataSetParser.read(from: meta, mode: mode, limits: limits,
                maximumDiagnostics: maximumDiagnostics, dictionary: dictionary)
        } else {
            fileMeta = .init(dataSet: try DicomDataSetParser.dataSet(from: meta, limits: limits), diagnostics: [])
        }
        guard let uid = fileMeta.dataSet.string(for: .transferSyntaxUID),
              let syntax = DicomTransferSyntax(rawValue: uid) else { throw Failure.missingTransferSyntax }
        guard !syntax.usesDataSetDeflate else { throw Failure.nonSeekableTransferSyntax }
        // The parser gives each of the two data sets the whole budget.
        (scanner.elements, scanner.items) = (0, 0)
        var metadata = Data()
        var pixelRange: Range<Int>?
        var pixelTag: Int?
        var pixelVR: DicomVR?
        var encapsulated = false
        var unreadable: (tag: Int, sourceOffset: Int)?
        var omitted: [OmittedElement] = []
        var perFrameBytes = 0
        while scanner.offset < source.count {
            let elementOffset = scanner.offset
            let metadataCount = metadata.count
            var elementTag: Int?
            do {
                let header = try await scanner.header(syntax: syntax)
                elementTag = header.tag
                if [DicomTag.pixelData.rawValue, 0x7FE00008, 0x7FE00009].contains(header.tag) {
                    guard pixelRange == nil else { throw Failure.duplicatePixelData }
                    let start = scanner.offset
                    pixelTag = header.tag
                    pixelVR = header.vr
                    encapsulated = header.length == UInt32.max
                    if encapsulated { try await scanner.skipFragments(syntax: syntax) }
                    else {
                        let end = try scanner.boundedEnd(Int(header.length))
                        // Issue #3053: an encapsulated syntax's item sequence under a defined length (PS3.5 A.4 requires
                        // an undefined one). GDCM and pydicom read the items; the parser checks them within the value.
                        if syntax.isEncapsulated, header.tag == DicomTag.pixelData.rawValue, header.length >= 8,
                           try await scanner.peekGroup() == Data([0xFE, 0xFF, 0x00, 0xE0]) {
                            encapsulated = true
                        }
                        scanner.offset = end
                    }
                    pixelRange = start..<scanner.offset
                    if mode != nil, header.tag == DicomTag.pixelData.rawValue {
                        // Reuse the dataset parser's VR checks without copying the bulk value.
                        // Framing/length bounds were checked against the original source above.
                        var validationHeader = header.bytes
                        let lengthWidth = syntax.isExplicitVR && !header.vr.uses32BitLength ? 2 : 4
                        validationHeader.replaceSubrange((validationHeader.endIndex - lengthWidth)..<validationHeader.endIndex,
                                                         with: repeatElement(UInt8(0), count: lengthWidth))
                        try scanner.append(validationHeader, to: &metadata)
                    }
                } else if omitsDisplayBulk, let range = try await scanner.skipDisplayBulk(
                    header, syntax: syntax, isAfterPixelData: pixelRange != nil) {
                    omitted.append(.init(tag: header.tag, vr: header.vr, valueRange: range))
                } else {
                    try scanner.append(header.bytes, to: &metadata)
                    try await scanner.appendValue(header, syntax: syntax, depth: 0, to: &metadata)
                    if header.tag == DicomTag.perFrameFunctionalGroupsSequence.rawValue {
                        perFrameBytes = metadata.count - metadataCount
                    }
                }
            } catch let error as DicomSequenceValueParserError {
                guard keepsPartialDataSet else { throw error }
                // The data set kept ends before this element; what was copied of it is dropped.
                metadata.removeSubrange((metadata.startIndex + metadataCount)...)
                if pixelRange == nil { (pixelTag, pixelVR, encapsulated) = (nil, nil, false) }
                unreadable = (elementTag ?? 0xFFFF_FFFF, elementOffset)
                break
            }
        }
        var dataSet: DicomDataSetReadResult
        if let mode {
            dataSet = try DicomDataSetParser.read(from: metadata, transferSyntax: syntax, mode: mode,
                limits: limits, privateDictionary: privateDictionary,
                maximumDiagnostics: max(0, maximumDiagnostics) - fileMeta.diagnostics.count, dictionary: dictionary)
            if let unreadable {
                dataSet = .init(dataSet: dataSet.dataSet, diagnostics: dataSet.diagnostics + [
                    .init(tag: unreadable.tag, offset: metadata.count, reason: .unreadableElement)
                ], pixelDataHeader: dataSet.pixelDataHeader)
            }
        } else {
            dataSet = .init(dataSet: try DicomDataSetParser.dataSet(from: metadata, startingAt: 0, transferSyntax: syntax,
                limits: limits, fallbackCharacterSet: fallbackCharacterSet), diagnostics: [])
        }
        try await scanner.flushBlockReads()
        // The scan's reads skip the per-read revision check: this one covers a change at any point since the
        // source was opened, and a changed source discards everything the scan read.
        _ = try await source.read(scanner.offset..<scanner.offset)
        try await source.checkOpen()
        return Self(dataSet: dataSet.dataSet, fileMetaInformation: fileMeta.dataSet, transferSyntax: syntax,
                    sourceRevision: source.revision, pixelDataRange: pixelRange,
                    pixelDataTag: pixelTag, pixelDataVR: pixelVR, pixelDataIsEncapsulated: encapsulated,
                    metadataCopiedBytes: scanner.copiedBytes,
                    dataSetDiagnostics: dataSet.diagnostics, fileMetaDiagnostics: fileMeta.diagnostics,
                    unreadableElementSourceOffset: unreadable?.sourceOffset,
                    omittedElements: omitted, perFrameFunctionalGroupsBytes: perFrameBytes)
    }

    private struct Scanner {
        struct Header {
            let tag: Int
            let vr: DicomVR
            let length: UInt32
            let bytes: Data
        }
        let source: DicomByteSource
        let maximumBytes: Int
        let limits: DicomDataSetParseLimits
        var offset = 0
        var copiedBytes = 0
        var elements = 0
        var items = 0

        func boundedEnd(_ length: Int) throws -> Int {
            guard length >= 0, offset >= 0, offset <= source.count, length <= source.count - offset else {
                throw DicomSequenceValueParserError.unexpectedEnd
            }
            return offset + length
        }

        /// The start of the next element header, read with the value before it (issue #3051). Every element
        /// header is at least `headerLookahead` bytes, so these bytes never belong to a value: the scan never
        /// requests Pixel Data payload, and it costs one source read per element instead of two or three.
        var lookahead = Data()
        var lookaheadOffset = 0
        static let headerLookahead = 8

        /// Issue #3111: the header bytes come in blocks (`DicomByteSource.scanBlock`) and are parsed in place, so the
        /// scan awaits the source once per block instead of once per element. The ranges it consumes are reported
        /// to the source at the end (`flushBlockReads`), merged when contiguous. `blockMode` turns off for a source
        /// that serves no block (remote, mapped), whose scan keeps the per-element reads.
        var blockMode = true
        var block = Data()
        var blockOffset = 0
        var blockReads: [Range<Int>] = []

        /// Reads `length` bytes at `offset`. `followedByHeader` also reads the next element header's first bytes
        /// when the caller knows an element header (or the end of the source) follows.
        mutating func readBytes(_ length: Int, followedByHeader: Bool = false) async throws -> Data {
            let end = try boundedEnd(length)
            if blockMode, let bytes = try await blockBytes(end: end) { return bytes }
            if offset >= lookaheadOffset, end <= lookaheadOffset + lookahead.count {
                let lower = lookahead.startIndex + (offset - lookaheadOffset)
                offset = end
                return Data(lookahead[lower..<(lower + length)])
            }
            let extra = followedByHeader ? min(Self.headerLookahead, source.count - end) : 0
            // `readSource` validates the source revision once, after the last read of the scan.
            let lease = try await source.read(offset..<(end + extra), validatesRevision: false)
            let bytes = try lease.retainedData()
            offset = end
            guard extra > 0 else { return bytes }
            lookahead = Data(bytes.suffix(extra))
            lookaheadOffset = end
            return Data(bytes.prefix(length))
        }

        /// The bytes from `offset` to `end` out of the current block, fetching the next block when it does not hold
        /// them; nil (and per-element reads from then on) when the source serves no block.
        mutating func blockBytes(end: Int) async throws -> Data? {
            let length = end - offset
            guard length <= source.limits.maximumReadBytes else { throw DicomByteSource.Failure.readLimit }
            if offset < blockOffset || end > blockOffset + block.count {
                guard let next = try await source.scanBlock(from: offset, minimumCount: length) else {
                    blockMode = false
                    return nil
                }
                block = next
                blockOffset = offset
            }
            let lower = block.startIndex + (offset - blockOffset)
            if let last = blockReads.last, offset >= last.lowerBound, offset <= last.upperBound {
                // Contiguous, or a re-read after `peekGroup`.
                blockReads[blockReads.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else if length > 0 {
                blockReads.append(offset..<end)
            }
            offset = end
            return Data(block[lower..<(lower + length)])
        }

        /// Reports the ranges consumed from blocks as the reads they replace.
        mutating func flushBlockReads() async throws {
            guard !blockReads.isEmpty else { return }
            try await source.recordScanReads(blockReads)
            blockReads.removeAll()
        }

        mutating func readMetadataBytes(_ length: Int) async throws -> Data {
            guard length <= maximumBytes - copiedBytes else { throw Failure.metadataLimit }
            return try await readBytes(length, followedByHeader: true)
        }

        /// The first four bytes of the next element header, without consuming them.
        mutating func peekGroup() async throws -> Data {
            let start = offset
            let header = try await readBytes(4)
            offset = start
            return header
        }

        mutating func append(_ bytes: Data, to output: inout Data) throws {
            guard bytes.count <= maximumBytes - copiedBytes else { throw Failure.metadataLimit }
            output.append(bytes)
            copiedBytes += bytes.count
        }

        mutating func header(syntax: DicomTransferSyntax) async throws -> Header {
            try Task.checkCancellation()
            var bytes = try await readBytes(8)
            var cursor = 0
            let little = !syntax.isBigEndian
            let tag = try DicomSequenceValueParser.readTag(bytes, offset: &cursor, littleEndian: little)
            if tag & 0xFFFF0000 == 0xFFFE0000 {
                if tag == 0xFFFEE000 {
                    guard items < limits.maximumItemCount else {
                        throw DicomDataSetParseError.maximumItemCountExceeded(limit: limits.maximumItemCount)
                    }
                    items += 1
                }
                return Header(tag: tag, vr: .UN, length: bytes.dicomInteger(at: 4, as: UInt32.self, littleEndian: little), bytes: bytes)
            }
            // Items and delimiters are no elements, as `DicomDataSetParser` counts them.
            guard elements < limits.maximumElementCount else {
                throw DicomDataSetParseError.maximumElementCountExceeded(limit: limits.maximumElementCount)
            }
            elements += 1
            if syntax.isExplicitVR {
                let vr = bytes.withUnsafeBytes { String(decoding: $0[4..<6], as: UTF8.self) }
                let long = DicomVR(code: vr)?.uses32BitLength ?? bytes.withUnsafeBytes {
                    DicomVR.unknownExplicitLayout(first: $0[4], second: $0[5], following: ($0[6], $0[7])) == .longLength
                }
                if long { bytes.append(try await readBytes(4)) }
            }
            let value = try DicomSequenceValueParser.readElementHeader(bytes, offset: &cursor, tag: tag,
                                                                      littleEndian: little, explicitVR: syntax.isExplicitVR)
            return Header(tag: tag, vr: value.vr, length: value.length, bytes: bytes)
        }

        mutating func appendValue(_ header: Header, syntax: DicomTransferSyntax, depth: Int,
                                  to output: inout Data) async throws {
            if header.length != UInt32.max {
                var remaining = Int(header.length)
                guard remaining <= maximumBytes - copiedBytes else { throw Failure.metadataLimit }
                _ = try boundedEnd(remaining)
                // In pieces: a value of functional groups may be longer than the source gives in one read.
                while remaining > Self.valueReadBytes {
                    try append(try await readBytes(Self.valueReadBytes), to: &output)
                    remaining -= Self.valueReadBytes
                }
                try append(try await readMetadataBytes(remaining), to: &output)
                return
            }
            if header.vr == .OB || header.vr == .OW {
                // Fragment items outside Pixel Data are copied whole, as the parser keeps them (issue #3343).
                while true {
                    let item = try await self.header(syntax: syntax)
                    try append(item.bytes, to: &output)
                    if item.tag == 0xFFFEE0DD, item.length == 0 { return }
                    guard item.tag == 0xFFFEE000, item.length != UInt32.max else {
                        throw DicomSequenceValueParserError.invalidBounds
                    }
                    try append(try await readMetadataBytes(Int(item.length)), to: &output)
                }
            }
            guard header.vr == .SQ || header.vr == .UN else {
                throw DicomSequenceValueParserError.unsupportedUndefinedLengthElement(header.tag)
            }
            let isItem = header.tag == 0xFFFEE000
            guard isItem || depth < limits.maximumSequenceDepth else {
                throw DicomDataSetParseError.maximumSequenceDepthExceeded(limit: limits.maximumSequenceDepth)
            }
            let delimiter = header.tag == 0xFFFEE000 ? 0xFFFEE00D : 0xFFFEE0DD
            let nestedSyntax = header.vr == .UN && header.tag != 0xFFFEE000 ? .implicitVRLittleEndian : syntax
            while true {
                let child = try await self.header(syntax: nestedSyntax)
                try append(child.bytes, to: &output)
                if child.tag == delimiter {
                    guard child.length == 0 else { throw DicomSequenceValueParserError.invalidBounds }
                    return
                }
                try await appendValue(child, syntax: nestedSyntax, depth: isItem ? depth : depth + 1, to: &output)
            }
        }

        private static let valueReadBytes = 16 * 1024 * 1024
        private static let tagDictionary = DCMDictionary()
        private static let bulkVRs: Set<DicomVR> = [.OB, .OW, .OL, .OF, .OD, .OV]

        /// Passes over the value of a root element that a display read leaves in the source, and returns its range.
        /// Nil, with nothing consumed, for an element to copy.
        mutating func skipDisplayBulk(_ header: Header, syntax: DicomTransferSyntax,
                                      isAfterPixelData: Bool) async throws -> Range<Int>? {
            guard isAfterPixelData || Self.isUnusedByDisplay(header) else { return nil }
            let start = offset
            if header.length != UInt32.max {
                guard Int(header.length) > DicomSourceMetadata.displayBulkValueBytes else { return nil }
                offset = try boundedEnd(Int(header.length))
                return start..<offset
            }
            // The size of an undefined length is known at its end. A short value is read again, to be copied.
            let counted = (elements, items)
            try await skipUndefinedLengthValue(header, syntax: syntax, depth: 0)
            guard offset - start <= DicomSourceMetadata.displayBulkValueBytes else { return start..<offset }
            offset = start
            (elements, items) = counted
            return nil
        }

        /// Whether no frame is decoded or shown with the value of `header`, whatever it holds. Large values of the
        /// Image Pixel group (palettes, LUTs, ICC profile), of the Pixel Data group (offset tables) and of overlays
        /// are read; so is every standard sequence, the functional groups among them, also when it comes as UN.
        private static func isUnusedByDisplay(_ header: Header) -> Bool {
            let group = header.tag >> 16
            guard group.isMultiple(of: 2) else { return true }
            guard group != 0x0028, group != 0x7FE0, !(0x6000...0x60FF).contains(group) else { return false }
            guard header.vr == .UN else { return bulkVRs.contains(header.vr) }
            guard let code = tagDictionary.vrCode(forTag: header.tag), let vr = DicomVR(code: code) else { return true }
            return bulkVRs.contains(vr)
        }

        /// Walks a value of undefined length to its delimiter, as `appendValue` does, without copying it.
        mutating func skipUndefinedLengthValue(_ header: Header, syntax: DicomTransferSyntax, depth: Int) async throws {
            if header.vr == .OB || header.vr == .OW { return try await skipFragments(syntax: syntax) }
            guard header.vr == .SQ || header.vr == .UN else {
                throw DicomSequenceValueParserError.unsupportedUndefinedLengthElement(header.tag)
            }
            let isItem = header.tag == 0xFFFEE000
            guard isItem || depth < limits.maximumSequenceDepth else {
                throw DicomDataSetParseError.maximumSequenceDepthExceeded(limit: limits.maximumSequenceDepth)
            }
            let delimiter = isItem ? 0xFFFEE00D : 0xFFFEE0DD
            let nestedSyntax = header.vr == .UN && !isItem ? .implicitVRLittleEndian : syntax
            while true {
                let child = try await self.header(syntax: nestedSyntax)
                if child.tag == delimiter {
                    guard child.length == 0 else { throw DicomSequenceValueParserError.invalidBounds }
                    return
                }
                if child.length == UInt32.max {
                    try await skipUndefinedLengthValue(child, syntax: nestedSyntax, depth: isItem ? depth : depth + 1)
                } else {
                    offset = try boundedEnd(Int(child.length))
                }
            }
        }

        mutating func skipFragments(syntax: DicomTransferSyntax) async throws {
            while true {
                let item = try await header(syntax: syntax)
                if item.tag == 0xFFFEE0DD, item.length == 0 { return }
                guard item.tag == 0xFFFEE000, item.length != UInt32.max else {
                    throw DicomSequenceValueParserError.invalidBounds
                }
                offset = try boundedEnd(Int(item.length))
            }
        }
    }
}
