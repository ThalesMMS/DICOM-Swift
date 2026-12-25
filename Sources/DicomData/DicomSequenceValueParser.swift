//
//  DicomSequenceValueParser.swift
//  DicomData
//
//  Parses nested DICOM sequence items and their dataset boundaries.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

public enum DicomDataSetParser {
    /// Reads through the existing parser with explicit value validation and a bounded recovery report.
    ///
    /// The data set starts `offset` bytes into `data` and is parsed where it lies, without copying it out first.
    /// Recovery also ends the root data set where its Pixel Data value ends when the bytes that follow a complete Pixel
    /// Data element do not parse as data elements, or parse into elements no data set can hold: the elements before it
    /// are kept, Pixel Data stays skipped, and a `trailingBytesAfterPixelData` diagnostic gives the offset of the first
    /// byte that is not read (issue #3039).
    /// Corruption anywhere else, an incomplete Pixel Data value, an exhausted diagnostic budget, cancellation and the
    /// structural limits still throw.
    ///
    /// `skippingFloatingPointPixelData` is the request of `dataSet(from:startingAt:...)`: the values of the root
    /// Float and Double Float Pixel Data are not read and each element stays with no value (issue #3422).
    public static func read(from data: Data, startingAt offset: Int = 0,
                            transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
                            mode: DicomDataSetReadMode = .strict, limits: DicomDataSetParseLimits = .default,
                            privateDictionary: DicomPrivateDictionary = .standard,
                            maximumDiagnostics: Int = 128, dictionary: DCMDictionary = DCMDictionary(),
                            purpose: DicomDataSetPurpose = .instance,
                            skippingFloatingPointPixelData: Bool = false) throws -> DicomDataSetReadResult {
        try read(from: data, startingAt: offset, transferSyntax: transferSyntax, mode: mode, limits: limits,
                 privateDictionary: privateDictionary, maximumDiagnostics: maximumDiagnostics, dictionary: dictionary,
                 purpose: purpose, keepsPartialDataSet: false,
                 skippingFloatingPointPixelData: skippingFloatingPointPixelData)
    }

    /// A recovering read that also keeps what precedes a root element it cannot read, for diagnosis and for objects
    /// without pixels (issue #3390).
    ///
    /// When the data ends inside a root element, or the element's structure is invalid, the root elements before it
    /// are returned and the last diagnostic is `unreadableElement`, with the tag of that element and the offset of
    /// its header in `data`; nothing from that offset on is read, so a sequence cut inside an item is left out whole.
    /// The result of such a read is not a complete data set: `read` in recovery still refuses these inputs, and an
    /// importer that must not accept an image without its pixels keeps using it. Everything else is `read` in
    /// recovery, including the end of the data set after a complete Pixel Data element.
    public static func readPartial(from data: Data, startingAt offset: Int = 0,
                                   transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
                                   limits: DicomDataSetParseLimits = .default,
                                   privateDictionary: DicomPrivateDictionary = .standard,
                                   maximumDiagnostics: Int = 128, dictionary: DCMDictionary = DCMDictionary(),
                                   purpose: DicomDataSetPurpose = .instance,
                                   skippingFloatingPointPixelData: Bool = false) throws -> DicomDataSetReadResult {
        try read(from: data, startingAt: offset, transferSyntax: transferSyntax, mode: .recover, limits: limits,
                 privateDictionary: privateDictionary, maximumDiagnostics: maximumDiagnostics, dictionary: dictionary,
                 purpose: purpose, keepsPartialDataSet: true,
                 skippingFloatingPointPixelData: skippingFloatingPointPixelData)
    }

    private static func read(from data: Data, startingAt offset: Int, transferSyntax: DicomTransferSyntax,
                             mode: DicomDataSetReadMode, limits: DicomDataSetParseLimits,
                             privateDictionary: DicomPrivateDictionary, maximumDiagnostics: Int,
                             dictionary: DCMDictionary, purpose: DicomDataSetPurpose,
                             keepsPartialDataSet: Bool,
                             skippingFloatingPointPixelData: Bool) throws -> DicomDataSetReadResult {
        func state() -> DicomDataSetParseState {
            var state = DicomDataSetParseState(limits: limits, privateDictionary: privateDictionary,
                                               mode: mode, maximumDiagnostics: maximumDiagnostics,
                                               resolvesContext: true, dictionary: dictionary, purpose: purpose)
            state.skipsFloatingPointPixelData = skippingFloatingPointPixelData
            return state
        }
        // Some equipment declares Explicit VR Little Endian in the File Meta and writes the data set in Implicit VR
        // (issue #3387). Recovery reads it as it is encoded and says so; strict reading keeps the declared syntax.
        if mode == .recover, transferSyntax == .explicitVRLittleEndian,
           let tag = firstElementTagIfImplicitVR(in: data, at: offset) {
            var implicit = state()
            try implicit.diagnose(.implicitVRInExplicitTransferSyntax, tag: tag, offset: offset, path: [tag])
            let dataSet = try readDataSet(from: data, startingAt: offset, transferSyntax: .implicitVRLittleEndian,
                                          state: &implicit)
            return DicomDataSetReadResult(dataSet: dataSet, diagnostics: implicit.diagnostics,
                                          pixelDataHeader: implicit.rootPixelDataHeader)
        }
        var first = state()
        do {
            let dataSet = try readDataSet(from: data, startingAt: offset, transferSyntax: transferSyntax, state: &first)
            return DicomDataSetReadResult(dataSet: dataSet, diagnostics: first.diagnostics,
                                          pixelDataHeader: first.rootPixelDataHeader)
        } catch let error where error is DicomSequenceValueParserError
                    || error is DicomDataSetReadResult.Diagnostic && !first.diagnosticBudgetExhausted {
            // After a complete Pixel Data element a data set holds at most Digital Signatures and Trailing Padding
            // (PS3.3 C.12.1): bytes that fail to parse there, or parse into conflicting elements, are not its elements.
            guard mode == .recover else { throw error }
            guard let pixelDataEnd = first.rootPixelDataEnd else {
                guard keepsPartialDataSet, error is DicomSequenceValueParserError,
                      let elementOffset = first.rootElementOffset else { throw error }
                var partial = state()
                let dataSet = try readDataSet(from: data, startingAt: offset, end: elementOffset,
                                              transferSyntax: transferSyntax, state: &partial)
                let tag = first.rootElementTag ?? 0xFFFF_FFFF
                try partial.diagnose(.unreadableElement, tag: tag, offset: elementOffset, path: [tag])
                return DicomDataSetReadResult(dataSet: dataSet, diagnostics: partial.diagnostics)
            }
            var bounded = state()
            let dataSet = try readDataSet(from: data, startingAt: offset, end: pixelDataEnd,
                                          transferSyntax: transferSyntax, state: &bounded)
            let pixelData = DicomTag.pixelData.rawValue
            try bounded.diagnose(.trailingBytesAfterPixelData, tag: pixelData, offset: pixelDataEnd, path: [pixelData])
            return DicomDataSetReadResult(dataSet: dataSet, diagnostics: bounded.diagnostics,
                                          pixelDataHeader: bounded.rootPixelDataHeader)
        }
    }

    /// The tag of the first element at `offset` when a little-endian data set there is encoded in Implicit VR: the
    /// two bytes after the tag are not a VR code (in Explicit VR they always are two upper-case letters), and the
    /// four bytes read as an Implicit VR length fit in the data. Nil for Explicit VR and for data too short to tell.
    public static func firstElementTagIfImplicitVR(in data: Data, at offset: Int) -> Int? {
        guard offset >= 0, data.count - offset >= 8 else { return nil }
        let base = data.startIndex + offset
        func byte(_ index: Int) -> UInt32 { UInt32(data[base + index]) }
        let isLetter: (UInt32) -> Bool = { (0x41...0x5A).contains($0) }
        if isLetter(byte(4)) && isLetter(byte(5)) { return nil }
        let length = byte(4) | byte(5) << 8 | byte(6) << 16 | byte(7) << 24
        guard length == UInt32.max || Int(length) <= data.count - offset - 8 else { return nil }
        return Int(byte(1) << 8 | byte(0)) << 16 | Int(byte(3) << 8 | byte(2))
    }

    /// `end` bounds the parse within the (inflated) payload; nil reads to its end.
    static func readDataSet(from data: Data, startingAt offset: Int = 0, end: Int? = nil,
                            transferSyntax: DicomTransferSyntax,
                            state: inout DicomDataSetParseState) throws -> DicomDataSet {
        try Task.checkCancellation()
        let payload = transferSyntax.usesDataSetDeflate
            ? try DicomDeflatedDataSetCodec.inflate(offset == 0 ? data : Data(data.dropFirst(offset)))
            : data
        try Task.checkCancellation()
        var offset = transferSyntax.usesDataSetDeflate ? 0 : offset
        let parsed = try DicomSequenceValueParser.parseDataSet(in: payload, offset: &offset, end: end ?? payload.count,
            littleEndian: !transferSyntax.isBigEndian, explicitVR: transferSyntax.isExplicitVR, state: &state)
        return try DicomContextualVRResolver.resolve(parsed, state: &state)
    }

    /// Parses metadata elements from an encoded dataset.
    ///
    /// Pixel Data is intentionally omitted because the value-type dataset does not preserve
    /// encapsulated fragment boundaries. The parser still skips the encoded pixel payload and
    /// continues parsing any following metadata elements. Callers that need pixels must retain
    /// and consume the original encoded dataset bytes.
    public static func dataSet(from data: Data,
                               transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian) throws -> DicomDataSet {
        try dataSet(from: data, transferSyntax: transferSyntax, limits: .default)
    }

    /// Parses metadata elements with an explicit structural resource budget.
    public static func dataSet(from data: Data,
                               transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
                               limits: DicomDataSetParseLimits) throws -> DicomDataSet {
        try dataSet(from: data, transferSyntax: transferSyntax, limits: limits, privateDictionary: .standard)
    }

    /// Resolves private implicit VRs using each dataset item's own creator reservations.
    public static func dataSet(from data: Data,
                               transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
                               limits: DicomDataSetParseLimits,
                               privateDictionary: DicomPrivateDictionary) throws -> DicomDataSet {
        try dataSet(from: data, startingAt: 0, transferSyntax: transferSyntax, limits: limits,
                    privateDictionary: privateDictionary)
    }

    /// Parses the dataset that starts `offset` bytes into `data`, such as the one after a Part 10 File Meta,
    /// without copying it out first (issue #2793). With `throughTag`, the root data set is read through that tag
    /// and the rest is neither read nor validated: for a caller that needs a few leading attributes (issue #3277).
    ///
    /// `skippingFloatingPointPixelData` is for a caller that reads metadata only: the values of the root Float Pixel
    /// Data (7FE0,0008) and Double Float Pixel Data (7FE0,0009) are not read, as the value of Pixel Data never is,
    /// and each element stays in the data set with no value, as evidence that the object has such pixels. Reading
    /// them costs twice the value's size for OF and once for OD (issue #3388; half of what it was before each value
    /// was decoded into a single array, issue #3422). A caller that writes the data set back must leave it off, or
    /// the pixels are lost.
    ///
    /// `fallbackCharacterSet` is the set the caller expects of text without a declared Specific Character Set, or not
    /// valid in the declared one. Text that is valid UTF-8 is still read as such; without it, the rest is read as
    /// Latin-1. ``DicomDataSet`` keeps the declaration as it is.
    public static func dataSet(from data: Data,
                               startingAt offset: Int,
                               transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
                               limits: DicomDataSetParseLimits = .default,
                               privateDictionary: DicomPrivateDictionary = .standard,
                               throughTag lastRootTag: Int? = nil,
                               skippingFloatingPointPixelData: Bool = false,
                               fallbackCharacterSet: DicomSpecificCharacterSet? = nil) throws -> DicomDataSet {
        try dataSetLocatingPixelData(from: data, startingAt: offset, transferSyntax: transferSyntax, limits: limits,
                                     privateDictionary: privateDictionary, throughTag: lastRootTag,
                                     skippingFloatingPointPixelData: skippingFloatingPointPixelData,
                                     fallbackCharacterSet: fallbackCharacterSet).dataSet
    }

    /// The parse of `dataSet(from:startingAt:transferSyntax:limits:privateDictionary:throughTag:)`, with the header
    /// of the root data set's Pixel Data when it has one, for a caller that reads the pixels from the encoded bytes.
    /// `valueOffset` counts from the start of the bytes that were parsed: `data`, or the inflated data set when
    /// `transferSyntax` deflates it, which such a caller inflates itself first.
    public static func dataSetLocatingPixelData(
        from data: Data,
        startingAt offset: Int = 0,
        transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
        limits: DicomDataSetParseLimits = .default,
        privateDictionary: DicomPrivateDictionary = .standard,
        throughTag lastRootTag: Int? = nil,
        skippingFloatingPointPixelData: Bool = false,
        fallbackCharacterSet: DicomSpecificCharacterSet? = nil
    ) throws -> (dataSet: DicomDataSet, pixelDataHeader: DicomPixelDataHeaderEvidence?) {
        let parse = try parseLocatingPixelData(from: data, startingAt: offset, transferSyntax: transferSyntax, limits: limits,
                                               privateDictionary: privateDictionary, throughTag: lastRootTag,
                                               recordsOmissions: false,
                                               skippingFloatingPointPixelData: skippingFloatingPointPixelData,
                                               fallbackCharacterSet: fallbackCharacterSet)
        return (parse.dataSet, parse.pixelDataHeader)
    }

    /// The parse of `dataSetLocatingPixelData`, saying also whether Pixel Data inside a Sequence Item was left out
    /// of the data set: a caller that needs the encoding of every element cannot rebuild such a sequence.
    package static func dataSetLocatingOmittedPixelData(
        from data: Data,
        startingAt offset: Int = 0,
        transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
        limits: DicomDataSetParseLimits = .default,
        privateDictionary: DicomPrivateDictionary = .standard,
        throughTag lastRootTag: Int? = nil
    ) throws -> (dataSet: DicomDataSet, pixelDataHeader: DicomPixelDataHeaderEvidence?, omitsNestedPixelData: Bool) {
        try parseLocatingPixelData(from: data, startingAt: offset, transferSyntax: transferSyntax, limits: limits,
                                   privateDictionary: privateDictionary, throughTag: lastRootTag, recordsOmissions: true,
                                   skippingFloatingPointPixelData: false, fallbackCharacterSet: nil)
    }

    /// The root elements from `offset` on, where the value of the root Pixel Data ends, for a caller that writes the
    /// data set back (issue #4338). They end at the first bytes that cannot be the header of an element: zeros and
    /// other bytes that pad a file are not refused. An element whose header is there and whose value cannot be read
    /// throws.
    package static func elementsAfterPixelData(in data: Data, startingAt offset: Int, littleEndian: Bool,
                                               explicitVR: Bool,
                                               characterSet: DicomSpecificCharacterSet) throws -> [DicomDataElement] {
        guard offset >= 0, offset < data.count else { return [] }
        var offset = offset
        var state = DicomDataSetParseState(limits: .default)
        state.keepsNestedPixelData = true
        state.trailingElementsOffset = offset
        return try DicomSequenceValueParser.parseDataSet(in: data, offset: &offset, end: data.count,
                                                         littleEndian: littleEndian, explicitVR: explicitVR,
                                                         characterSet: characterSet, state: &state).elements
    }

    /// The data set at `offset` with the bytes of every value beside its text, to compare what two files hold (issue
    /// #4364). The value of the root Pixel Data is left out; the padding or junk that ends some files is not an error.
    /// A root sequence of defined length whose items cannot be parsed is given with the bytes of its value. The text
    /// is read in `characterSet`, when one is given, and not in the set that the file declares.
    package static func sourceValues(in data: Data, startingAt offset: Int, littleEndian: Bool,
                                     explicitVR: Bool,
                                     readingTextIn characterSet: DicomSpecificCharacterSet? = nil) throws -> DicomDataSet {
        var offset = offset
        var state = DicomDataSetParseState(limits: .default)
        state.keepsNestedPixelData = true
        state.assumedCharacterSet = characterSet
        state.keepsSourceBytes = true
        return try DicomSequenceValueParser.parseDataSet(in: data, offset: &offset, end: data.count,
                                                         littleEndian: littleEndian, explicitVR: explicitVR, state: &state)
    }

    /// The items, as `sourceValues` gives them, of a sequence whose value a file has as the bytes of a UN element or
    /// of an Implicit VR element no dictionary names: they are in Implicit VR Little Endian (PS3.5 6.2.2).
    package static func sourceItems(inOpaqueValue value: Data,
                                    characterSet: DicomSpecificCharacterSet) throws -> [DicomSequenceItem] {
        var state = DicomDataSetParseState(limits: .default)
        state.keepsNestedPixelData = true
        state.keepsSourceBytes = true
        return try DicomSequenceValueParser.parseImplicitItems(in: value, characterSet: characterSet, state: &state)
    }

    private static func parseLocatingPixelData(
        from data: Data,
        startingAt offset: Int,
        transferSyntax: DicomTransferSyntax,
        limits: DicomDataSetParseLimits,
        privateDictionary: DicomPrivateDictionary,
        throughTag lastRootTag: Int?,
        recordsOmissions: Bool,
        skippingFloatingPointPixelData: Bool,
        fallbackCharacterSet: DicomSpecificCharacterSet?
    ) throws -> (dataSet: DicomDataSet, pixelDataHeader: DicomPixelDataHeaderEvidence?, omitsNestedPixelData: Bool) {
        try Task.checkCancellation()
        let payload = transferSyntax.usesDataSetDeflate
            ? try DicomDeflatedDataSetCodec.inflate(Data(data.dropFirst(offset)))
            : data
        try Task.checkCancellation()
        var offset = transferSyntax.usesDataSetDeflate ? 0 : offset
        var state = DicomDataSetParseState(limits: limits, privateDictionary: privateDictionary, resolvesContext: true)
        state.lastRootTag = lastRootTag
        state.skipsFloatingPointPixelData = skippingFloatingPointPixelData
        state.recordsValidationPaths = recordsOmissions
        state.fallbackCharacterSet = fallbackCharacterSet
        state.pixelDataIsEncapsulated = transferSyntax.isEncapsulated
        let parsed = try DicomSequenceValueParser.parseDataSet(
            in: payload,
            offset: &offset,
            end: payload.count,
            littleEndian: !transferSyntax.isBigEndian,
            explicitVR: transferSyntax.isExplicitVR,
            state: &state
        )
        let dataSet = try DicomContextualVRResolver.resolve(parsed, state: &state)
        let nested = state.omittedPixelDataPathsTruncated || state.omittedPixelDataPaths.contains { $0.count > 1 }
        return (dataSet, state.rootPixelDataHeader, nested)
    }
}

package enum DicomSequenceValueParser {
    package typealias ValueLengthLimit = @Sendable (
        _ tag: Int,
        _ vr: DicomVR,
        _ precedingElements: [DicomDataElement]
    ) -> Int?
    package typealias ValueDataReader = (_ data: Data, _ range: Range<Int>, _ tag: Int, _ vr: DicomVR) -> Data

    private static let itemTag = 0xFFFEE000
    private static let itemDelimiterTag = 0xFFFEE00D
    private static let sequenceDelimiterTag = 0xFFFEE0DD
    private static let undefinedLength = UInt32.max
    private static let tagDictionary = DCMDictionary()
    /// The VRs whose values are binary, with the size of the unit whose byte order the transfer syntax gives.
    private static let binaryValueWidths: [DicomVR: Int] = [
        .OB: 1, .UN: 1, .US: 2, .SS: 2, .OW: 2, .AT: 2, .UL: 4, .SL: 4, .FL: 4, .OF: 4, .OL: 4,
        .FD: 8, .OD: 8, .OV: 8, .SV: 8, .UV: 8
    ]

    package static func undefinedLengthSequenceBounds(
        in data: Data,
        valueOffset: Int,
        end: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        characterSet: DicomSpecificCharacterSet = .defaultCharacterSet,
        valueLengthLimit: ValueLengthLimit? = nil,
        valueDataReader: ValueDataReader? = nil,
        limits: DicomDataSetParseLimits = .default
    ) throws -> (valueLength: Int, endOffset: Int) {
        var offset = valueOffset
        var state = DicomDataSetParseState(limits: limits)
        let sequenceDepth = try state.nestedSequenceDepth(after: 0)
        let result = try parseSequenceItemsResult(
            in: data,
            offset: &offset,
            end: end,
            littleEndian: littleEndian,
            explicitVR: explicitVR,
            characterSet: characterSet,
            requiresSequenceDelimiter: true,
            valueLengthLimit: valueLengthLimit,
            valueDataReader: valueDataReader,
            state: &state,
            sequenceDepth: sequenceDepth
        )
        guard let delimiterOffset = result.delimiterOffset else {
            throw DicomSequenceValueParserError.missingSequenceDelimiter
        }
        return (delimiterOffset - valueOffset, offset)
    }

    package static func parseItems(
        in data: Data,
        valueOffset: Int,
        valueLength: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        characterSet: DicomSpecificCharacterSet = .defaultCharacterSet,
        valueLengthLimit: ValueLengthLimit? = nil,
        valueDataReader: ValueDataReader? = nil,
        limits: DicomDataSetParseLimits = .default
    ) throws -> [DicomSequenceItem] {
        try parseItems(in: data, valueOffset: valueOffset, valueLength: valueLength,
            littleEndian: littleEndian, explicitVR: explicitVR, characterSet: characterSet,
            valueLengthLimit: valueLengthLimit, valueDataReader: valueDataReader, limits: limits,
            parentContext: nil, parentSequenceTag: 0)
    }

    package static func parseItems(
        in data: Data,
        valueOffset: Int,
        valueLength: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        characterSet: DicomSpecificCharacterSet = .defaultCharacterSet,
        valueLengthLimit: ValueLengthLimit? = nil,
        valueDataReader: ValueDataReader? = nil,
        limits: DicomDataSetParseLimits = .default,
        parentContext: DicomPixelValueContext?,
        parentSequenceTag: Int,
        keepsNestedPixelData: Bool = false
    ) throws -> [DicomSequenceItem] {
        guard valueOffset >= 0,
              valueLength >= 0,
              valueOffset <= data.count,
              valueLength <= data.count - valueOffset else {
            throw DicomSequenceValueParserError.invalidBounds
        }

        var offset = valueOffset
        var state = DicomDataSetParseState(limits: limits, resolvesContext: parentContext != nil)
        if parentContext != nil { state.itemPath = [parentSequenceTag] }
        state.keepsNestedPixelData = keepsNestedPixelData
        let sequenceDepth = try state.nestedSequenceDepth(after: 0)
        let items = try parseSequenceItemsResult(
            in: data,
            offset: &offset,
            end: valueOffset + valueLength,
            littleEndian: littleEndian,
            explicitVR: explicitVR,
            characterSet: characterSet,
            requiresSequenceDelimiter: false,
            valueLengthLimit: valueLengthLimit,
            valueDataReader: valueDataReader,
            state: &state,
            sequenceDepth: sequenceDepth
        ).items
        guard let parentContext else { return items }
        return try items.enumerated().map { index, item in
            .init(dataSet: try DicomContextualVRResolver.resolve(item.dataSet,
                path: [parentSequenceTag, index], inheritedContext: parentContext, state: &state))
        }
    }

    /// The items of a defined-length sequence value in Implicit VR Little Endian.
    static func parseImplicitItems(in value: Data, characterSet: DicomSpecificCharacterSet,
                                   state: inout DicomDataSetParseState) throws -> [DicomSequenceItem] {
        var offset = 0
        return try parseSequenceItemsResult(in: value, offset: &offset, end: value.count, littleEndian: true,
                                            explicitVR: false, characterSet: characterSet,
                                            requiresSequenceDelimiter: false, state: &state, sequenceDepth: 1).items
    }

    static func parseDataSet(
        in data: Data,
        offset: inout Int,
        end: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        characterSet: DicomSpecificCharacterSet = .defaultCharacterSet,
        state: inout DicomDataSetParseState
    ) throws -> DicomDataSet {
        try parseDataSet(
            in: data,
            offset: &offset,
            end: end,
            littleEndian: littleEndian,
            explicitVR: explicitVR,
            inheritedCharacterSet: characterSet,
            requiresItemDelimiter: false,
            valueLengthLimit: nil,
            valueDataReader: nil,
            state: &state,
            sequenceDepth: 0
        )
    }

    private static func parseDataSet(
        in data: Data,
        offset: inout Int,
        end: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        inheritedCharacterSet: DicomSpecificCharacterSet?,
        requiresItemDelimiter: Bool,
        valueLengthLimit: ValueLengthLimit?,
        valueDataReader: ValueDataReader?,
        state: inout DicomDataSetParseState,
        sequenceDepth: Int
    ) throws -> DicomDataSet {
        var elements: [DicomDataElement] = []
        let assumedCharacterSet = sequenceDepth == 0 ? state.assumedCharacterSet : nil
        var characterSet = assumedCharacterSet ?? inheritedCharacterSet
        // Each item owns its reservations. Parent creators are deliberately absent.
        var privateCreators: [Int: String] = [:]
        var privateCreatorNames: [Int: Set<String>] = [:]
        var seenTags: Set<Int> = []

        while offset < end {
            try Task.checkCancellation()
            state.recordStructuralLocation()
            if sequenceDepth == 0, let start = state.trailingElementsOffset, offset >= start,
               !startsElement(after: max(elements.last?.tag ?? 0, DicomTag.pixelData.rawValue), in: data, at: offset,
                              end: end, littleEndian: littleEndian, explicitVR: explicitVR,
                              privateCreators: privateCreators, dictionary: state.dictionary) {
                break
            }
            if state.keepsSourceBytes, sequenceDepth == 0,
               data[(data.startIndex + offset)..<(data.startIndex + end)].allSatisfy({ $0 == 0 }) {
                break // Zeros that pad an object without Pixel Data.
            }
            if sequenceDepth == 0 { state.recordRootElement(offset: offset, tag: nil) }
            guard offset + 8 <= end else {
                throw requiresItemDelimiter
                    ? DicomSequenceValueParserError.missingItemDelimiter
                    : DicomSequenceValueParserError.unexpectedEnd
            }

            let tag = try readTag(data, offset: &offset, littleEndian: littleEndian)
            if sequenceDepth == 0 { state.recordRootElement(offset: offset - 4, tag: tag) }
            if tag == itemDelimiterTag || tag == sequenceDelimiterTag {
                let delimiterLength = try readUInt32(data, offset: &offset, littleEndian: littleEndian)
                try validateDelimiterLength(delimiterLength, tag: tag)
                if tag == itemDelimiterTag, requiresItemDelimiter {
                    return DicomDataSet(elements: elements)
                }
                throw tag == itemDelimiterTag
                    ? DicomSequenceValueParserError.unexpectedItemDelimiter
                    : DicomSequenceValueParserError.unexpectedSequenceDelimiter
            }
            if sequenceDepth == 0, let lastRootTag = state.lastRootTag, tag > lastRootTag {
                offset -= 4
                break
            }
            state.recordStructuralLocation(tag: tag)
            try state.consumeElement()
            var elementHeader = try readElementHeader(
                data,
                offset: &offset,
                tag: tag,
                littleEndian: littleEndian,
                explicitVR: explicitVR,
                dictionary: state.dictionary
            )
            if state.mode != nil, elementHeader.hasUnknownVR {
                try state.diagnose(.unknownVR, tag: tag, offset: offset)
            }
            if state.mode != nil, !seenTags.insert(tag).inserted {
                // A dataset cannot represent both values. Recovery must not
                // discard one, especially a creator or a contextual discriminator.
                throw state.diagnostic(.duplicateElement, tag: tag, offset: offset)
            }
            if !explicitVR {
                if DicomPrivateDictionary.isCreatorTag(tag) {
                    elementHeader.vr = .LO
                } else if !(tag >> 16).isMultiple(of: 2), tag & 0xFFFF >= 0x1000 {
                    let creatorTag = (tag & 0xFFFF0000) | ((tag >> 8) & 0xFF)
                    elementHeader.vr = privateCreators[creatorTag].flatMap {
                        state.privateDictionary.vr(group: UInt16(tag >> 16), creator: $0, offset: UInt8(tag & 0xFF))
                    } ?? .UN
                }
            }
            if state.mode != nil, DicomPrivateDictionary.isCreatorTag(tag), elementHeader.vr == .SQ {
                throw state.diagnostic(.invalidPrivateCreator, tag: tag, offset: offset)
            }
            let definition = state.dictionary.definition(forTag: tag)
            if state.mode != nil, let definition,
               elementHeader.vr == .SQ || definition.valueRepresentations.contains(.SQ),
               elementHeader.vr != .UN, !definition.valueRepresentations.contains(elementHeader.vr) {
                // A conflicting sequence changes structural interpretation and is fatal in both modes.
                throw state.diagnostic(.incompatibleVR, tag: tag, offset: offset)
            }

            if [0x7FE00010, 0x7FE00008, 0x7FE00009].contains(tag) {
                state.recordPixelDataHeader(tag: tag, vr: elementHeader.vr, length: elementHeader.length, valueOffset: offset)
            }
            let keepsPixelData = state.keepsNestedPixelData && sequenceDepth > 0
            // The fragments of an image in an item are kept as those of a private element (issue #4367).
            if tag == DicomTag.pixelData.rawValue, keepsPixelData, elementHeader.length == undefinedLength,
               elementHeader.vr == .UN {
                elementHeader.vr = .OB
            }
            if tag == DicomTag.pixelData.rawValue, !keepsPixelData {
                state.recordOmittedPixelData(tag: tag)
                if state.mode != nil, elementHeader.vr != .UN,
                   let definition, !definition.valueRepresentations.contains(elementHeader.vr) {
                    try state.diagnose(.incompatibleVR, tag: tag, offset: offset)
                }
                let valueOffset = offset
                let fragmentCount = try skipPixelData(
                    in: data,
                    offset: &offset,
                    end: end,
                    length: elementHeader.length,
                    littleEndian: littleEndian,
                    state: &state
                )
                if sequenceDepth == 0 {
                    state.recordRootPixelData(tag: tag, vr: elementHeader.vr, length: elementHeader.length,
                                              valueOffset: valueOffset, end: offset, fragmentCount: fragmentCount)
                    if state.keepsSourceBytes { state.trailingElementsOffset = offset }
                }
                continue
            }

            if elementHeader.vr == .SQ {
                state.itemPath.append(tag)
                defer { state.itemPath.removeLast() }
                let nestedDepth = try state.nestedSequenceDepth(after: sequenceDepth)
                let items: [DicomSequenceItem]
                if elementHeader.length == undefinedLength {
                    items = try parseSequenceItemsResult(
                        in: data,
                        offset: &offset,
                        end: end,
                        littleEndian: littleEndian,
                        explicitVR: explicitVR,
                        characterSet: characterSet,
                        requiresSequenceDelimiter: true,
                        valueLengthLimit: valueLengthLimit,
                        valueDataReader: valueDataReader,
                        state: &state,
                        sequenceDepth: nestedDepth
                    ).items
                } else {
                    let sequenceEnd = try boundedEnd(
                        offset: offset,
                        length: Int(elementHeader.length),
                        end: end,
                        error: DicomSequenceValueParserError.elementExceedsBounds(tag)
                    )
                    let valueStart = offset
                    // Only the read that compares two files goes on past an unreadable sequence. A copy held in any
                    // other would make each sequence duplicate the values recorded so far.
                    let stateBefore: DicomDataSetParseState? = state.keepsSourceBytes && sequenceDepth == 0 ? state : nil
                    do {
                        items = try parseSequenceItemsResult(
                            in: data,
                            offset: &offset,
                            end: sequenceEnd,
                            littleEndian: littleEndian,
                            explicitVR: explicitVR,
                            characterSet: characterSet,
                            requiresSequenceDelimiter: false,
                            valueLengthLimit: valueLengthLimit,
                            valueDataReader: valueDataReader,
                            state: &state,
                            sequenceDepth: nestedDepth
                        ).items
                    } catch {
                        guard let stateBefore, !(error is CancellationError) else { throw error }
                        // Compared by its bytes, as a rewrite keeps it (issue #4341).
                        state = stateBefore
                        offset = sequenceEnd
                        let value = Data(data[(data.startIndex + valueStart)..<(data.startIndex + sequenceEnd)])
                        elements.append(DicomDataElement(tag: tag, vr: .SQ, value: .bytes(value)))
                        continue
                    }
                    offset = sequenceEnd
                }
                elements.append(DicomDataElement(tag: tag, vr: .SQ, value: .sequence(items)))
            } else {
                if elementHeader.vr == .UN && elementHeader.length == undefinedLength {
                    state.itemPath.append(tag)
                    defer { state.itemPath.removeLast() }
                    let nestedDepth = try state.nestedSequenceDepth(after: sequenceDepth)
                    // Implicit VR Little Endian whatever the transfer syntax (PS3.5 6.2.2).
                    let items = try parseSequenceItemsResult(
                        in: data,
                        offset: &offset,
                        end: end,
                        littleEndian: true,
                        explicitVR: false,
                        characterSet: characterSet,
                        requiresSequenceDelimiter: true,
                        valueLengthLimit: valueLengthLimit,
                        valueDataReader: valueDataReader,
                        state: &state,
                        sequenceDepth: nestedDepth
                    ).items
                    elements.append(sequence(tag, writtenAsUN: items, littleEndian: littleEndian, state: state))
                    continue
                }
                if elementHeader.length == undefinedLength, elementHeader.vr == .OB || elementHeader.vr == .OW {
                    // Issue #3343: fragment items outside Pixel Data, kept opaque with their delimiter. GDCM reads
                    // (7FE1,1060) this way; refusing it failed the whole data set over a trailing private element.
                    let valueStart = offset
                    _ = try skipPixelData(in: data, offset: &offset, end: end, length: elementHeader.length,
                                      littleEndian: littleEndian, state: &state, tag: tag)
                    let fragments = Data(data[(data.startIndex + valueStart)..<(data.startIndex + offset)])
                    elements.append(DicomDataElement(tag: tag, vr: elementHeader.vr, value: .bytes(fragments),
                                                     hasUndefinedLengthFragments: true))
                    continue
                }
                guard elementHeader.length != undefinedLength else {
                    throw DicomSequenceValueParserError.unsupportedUndefinedLengthElement(tag)
                }
                let declaredValueLength = Int(elementHeader.length)
                let valueEnd = try boundedEnd(
                    offset: offset,
                    length: declaredValueLength,
                    end: end,
                    error: DicomSequenceValueParserError.elementExceedsBounds(tag)
                )
                if explicitVR, elementHeader.vr == .UN, definition?.valueRepresentations == [.SQ],
                   let sequence = try sequenceWrittenAsUN(
                       tag, in: data, offset: offset, end: valueEnd, littleEndian: littleEndian, characterSet: characterSet,
                       valueLengthLimit: valueLengthLimit, valueDataReader: valueDataReader, state: &state,
                       sequenceDepth: sequenceDepth) {
                    offset = valueEnd
                    elements.append(sequence)
                    continue
                }
                if state.skipsFloatingPointPixelData, sequenceDepth == 0, tag == 0x7FE00008 || tag == 0x7FE00009 {
                    // Keep the length for frame validation without enabling trailing-byte recovery for floats.
                    state.recordRootPixelData(tag: tag, vr: elementHeader.vr, length: elementHeader.length,
                                              valueOffset: offset, end: nil)
                    offset = valueEnd
                    elements.append(DicomDataElement(tag: tag, vr: elementHeader.vr, value: .empty))
                    continue
                }
                let requestedValueLength = min(
                    declaredValueLength,
                    max(0, valueLengthLimit?(tag, elementHeader.vr, elements) ?? declaredValueLength)
                )
                let valueRange = offset..<(offset + requestedValueLength)
                let absoluteRange = (data.startIndex + valueRange.lowerBound)..<(data.startIndex + valueRange.upperBound)
                let valueData = valueDataReader?(data, absoluteRange, tag, elementHeader.vr)
                    ?? Data(data[absoluteRange])
                offset = valueEnd
                // Issue #2835: an explicit UN on a public tag whose dictionary gives it one VR carries that VR's
                // value in Implicit VR Little Endian (PS3.5 6.2.2); multi-VR tags keep their contextual rules.
                var valueLittleEndian = littleEndian
                if explicitVR, elementHeader.vr == .UN, (tag >> 16).isMultiple(of: 2),
                   !DicomContextualVRResolver.needsContext(tag),
                   let vrs = definition?.valueRepresentations, vrs.count == 1, let dictionaryVR = vrs.first,
                   dictionaryVR != .SQ, dictionaryVR != .UN {
                    elementHeader.vr = dictionaryVR
                    valueLittleEndian = true
                } else if explicitVR, elementHeader.vr == .UN, !(tag >> 16).isMultiple(of: 2), tag & 0xFFFF >= 0x1000,
                          let creator = privateCreators[(tag & 0xFFFF0000) | ((tag >> 8) & 0xFF)],
                          let privateVR = state.privateDictionary.vr(group: UInt16(tag >> 16), creator: creator,
                                                                     offset: UInt8(tag & 0xFF)),
                          privateVR != .SQ, privateVR != .UN {
                    // Issue #3438: the same for a private element whose creator's definition gives the VR, as an
                    // Implicit VR data set resolves it.
                    elementHeader.vr = privateVR
                    valueLittleEndian = true
                }
                if state.resolvesContext, DicomContextualVRResolver.needsContext(tag),
                   valueData.count.isMultiple(of: 2), !valueData.isEmpty {
                    state.contextualValues[state.itemPath + [tag]] = .init(bytes: valueData, vr: elementHeader.vr,
                        explicitVR: explicitVR, littleEndian: valueLittleEndian, offset: valueRange.lowerBound)
                }
                let decodedValue: DicomDataValue
                if state.mode != nil {
                    var textFailure: DicomDataSetReadResult.Diagnostic.Reason?
                    var unreturnedRepertoire = false
                    do {
                        if DicomPrivateDictionary.isCreatorTag(tag),
                           let creator = try DicomPrivateDictionary.creatorIdentifier(vr: elementHeader.vr, bytes: valueData),
                           privateCreatorNames[tag >> 16, default: []].contains(creator) {
                            throw DicomDataSetReadResult.Diagnostic.Reason.duplicatePrivateCreator
                        }
                        if let definition, elementHeader.vr != .UN, !definition.valueRepresentations.contains(elementHeader.vr) {
                            throw DicomDataSetReadResult.Diagnostic.Reason.incompatibleVR
                        }
                        if !explicitVR, !valueData.isEmpty, let definition, definition.valueRepresentations.count > 1,
                           !definition.valueRepresentations.contains(.OW), !DicomContextualVRResolver.needsContext(tag) {
                            throw DicomDataSetReadResult.Diagnostic.Reason.ambiguousVR
                        }
                        // An invalid text value comes back as a reason, not as a throw: it is the
                        // common finding in old data sets and a throw per value is measurable.
                        var validated = try validatedValue(for: elementHeader.vr, data: valueData,
                            littleEndian: valueLittleEndian,
                            characterSet: DicomPrivateDictionary.isCreatorTag(tag) ? .defaultCharacterSet : characterSet,
                            purpose: state.purpose, preserveLeadingWhitespace: tag == 0x00080201,
                            unreturnedRepertoire: &unreturnedRepertoire)
                        if elementHeader.vr == .UI, case .failure = validated,
                           let inherited = state.inheritedUIDValues(tag: tag, bytes: valueData) {
                            validated = .success(.strings(inherited))
                        }
                        switch validated {
                        case .failure(let reason):
                            textFailure = reason
                            decodedValue = .bytes(valueData)
                        case .success(let value):
                            if let definition, elementHeader.vr != .UN,
                               !definition.acceptsMultiplicity(of: DicomDataElement(tag: tag, vr: elementHeader.vr, value: value),
                                   purpose: state.purpose) {
                                throw DicomDataSetReadResult.Diagnostic.Reason.invalidMultiplicity
                            }
                            decodedValue = value
                        }
                    } catch {
                        let reason: DicomDataSetReadResult.Diagnostic.Reason
                        if let failure = error as? DicomDataSetReadResult.Diagnostic.Reason { reason = failure }
                        else if error as? DicomSpecificCharacterSet.Failure == .unsupportedDeclaration { reason = .unsupportedCharacterSet }
                        else { reason = .invalidTextEncoding }
                        try state.diagnose(reason, tag: tag, offset: valueRange.lowerBound)
                        elementHeader.vr = .UN
                        decodedValue = .bytes(valueData)
                        unreturnedRepertoire = false
                    }
                    if let textFailure {
                        try state.diagnose(textFailure, tag: tag, offset: valueRange.lowerBound)
                        elementHeader.vr = .UN
                    } else if unreturnedRepertoire {
                        // The text is kept; a strict read refuses it here.
                        try state.diagnose(.textNotReturnedToInitialRepertoire, tag: tag, offset: valueRange.lowerBound)
                    }
                } else {
                    if state.keepsSourceBytes, let width = binaryValueWidths[elementHeader.vr] {
                        decodedValue = .bytes(valueLittleEndian ? valueData : DicomDataSet.swappingByteOrder(of: valueData, width: width))
                    } else {
                        decodedValue = value(for: elementHeader.vr, data: valueData, littleEndian: valueLittleEndian,
                                             characterSet: DicomPrivateDictionary.isCreatorTag(tag)
                                                ? .defaultCharacterSet : characterSet ?? .defaultCharacterSet,
                                             fallback: state.fallbackCharacterSet)
                    }
                }
                let element = DicomDataElement(
                    tag: tag,
                    vr: elementHeader.vr,
                    value: decodedValue,
                    // A lenient read keeps what it cannot write back (issue #3255).
                    verbatimText: state.keepsSourceBytes ? DicomVerbatimText(bytes: valueData, value: decodedValue)
                        : state.mode == nil
                        ? DicomVerbatimText.capture(tag: tag, vr: elementHeader.vr, bytes: valueData, value: decodedValue,
                                                    characterSet: characterSet ?? .defaultCharacterSet)
                        : nil
                )
                // The words of a UN value are put in the order of the file, which the rest of the data set has.
                elements.append(valueLittleEndian == littleEndian || state.keepsSourceBytes
                    ? element : element.swappingWordValueByteOrder())
                if DicomPrivateDictionary.isCreatorTag(tag),
                   let creator = try? DicomPrivateDictionary.creatorIdentifier(vr: elementHeader.vr, bytes: valueData),
                   privateCreatorNames[tag >> 16, default: []].insert(creator).inserted {
                    privateCreators[tag] = creator
                }
                if tag == DicomTag.specificCharacterSet.rawValue {
                    switch decodedValue {
                    case .strings(let terms):
                        let declared = DicomSpecificCharacterSet(definedTerms: terms)
                        characterSet = declared
                        if state.mode != nil {
                            do { try declared.validateDeclaration() }
                            catch { try state.diagnose(.unsupportedCharacterSet, tag: tag, offset: valueRange.lowerBound) }
                        }
                    case .empty: characterSet = .defaultCharacterSet
                    default:
                        // Recovery retained the declaration's bytes, but its
                        // meaning is unavailable to this dataset and descendants.
                        characterSet = nil
                    }
                    if let assumedCharacterSet { characterSet = assumedCharacterSet }
                }
            }
        }

        if requiresItemDelimiter {
            state.recordStructuralLocation()
            throw DicomSequenceValueParserError.missingItemDelimiter
        }
        return DicomDataSet(elements: elements)
    }

    /// The standard sequence that an Explicit VR data set gives as a UN value of defined length. Its items are in
    /// Implicit VR Little Endian (PS3.5 6.2.2, issue #4388) or, from a system that only renamed the VR, in the encoding
    /// of the data set. Nil, with `state` as it was, when the value cannot be read as items: the element stays UN.
    private static func sequenceWrittenAsUN(
        _ tag: Int, in data: Data, offset: Int, end: Int, littleEndian: Bool, characterSet: DicomSpecificCharacterSet?,
        valueLengthLimit: ValueLengthLimit?, valueDataReader: ValueDataReader?,
        state: inout DicomDataSetParseState, sequenceDepth: Int
    ) throws -> DicomDataElement? {
        for explicitVR in [false, true] {
            var attempt = state
            var offset = offset
            attempt.itemPath.append(tag)
            do {
                let nestedDepth = try attempt.nestedSequenceDepth(after: sequenceDepth)
                let items = try parseSequenceItemsResult(
                    in: data, offset: &offset, end: end, littleEndian: explicitVR ? littleEndian : true,
                    explicitVR: explicitVR, characterSet: characterSet, requiresSequenceDelimiter: false,
                    valueLengthLimit: valueLengthLimit, valueDataReader: valueDataReader,
                    state: &attempt, sequenceDepth: nestedDepth
                ).items
                attempt.itemPath.removeLast()
                state = attempt
                return explicitVR ? DicomDataElement(tag: tag, vr: .SQ, value: .sequence(items))
                    : sequence(tag, writtenAsUN: items, littleEndian: littleEndian, state: state)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        return nil
    }

    /// The sequence of a UN value. The binary values of a data set are in the byte order of its file, which the value
    /// does not follow, but for a read that gives every value in little endian order.
    private static func sequence(_ tag: Int, writtenAsUN items: [DicomSequenceItem], littleEndian: Bool,
                                 state: DicomDataSetParseState) -> DicomDataElement {
        let isInFileOrder = littleEndian || state.keepsSourceBytes
        return DicomDataElement(tag: tag, vr: .SQ,
                                value: .sequence(isInFileOrder ? items : items.map { $0.swappingWordValueByteOrder() }))
    }

    /// Whether the bytes at `offset` can be the header of the element that follows `previousTag`: the tags of a data
    /// set ascend (PS3.5 7.1). An Explicit VR header has two upper-case letters after the tag; an Implicit VR one
    /// names a tag that the dictionary or a Private Creator defines or, failing that, a length that fits in the data.
    private static func startsElement(after previousTag: Int, in data: Data, at offset: Int, end: Int,
                                      littleEndian: Bool, explicitVR: Bool, privateCreators: [Int: String],
                                      dictionary: DCMDictionary) -> Bool {
        var position = offset
        guard offset + 8 <= end, let tag = try? readTag(data, offset: &position, littleEndian: littleEndian),
              tag > previousTag, tag >> 16 != 0xFFFE, tag >> 16 != 0xFFFF else { return false }
        if explicitVR {
            let uppercase: ClosedRange<UInt8> = 0x41...0x5A
            return uppercase.contains(data[data.startIndex + position])
                && uppercase.contains(data[data.startIndex + position + 1])
        }
        if dictionary.definition(forTag: tag) != nil
            || privateCreators[(tag & 0xFFFF0000) | ((tag >> 8) & 0xFF)] != nil { return true }
        guard let length = try? readUInt32(data, offset: &position, littleEndian: littleEndian) else { return false }
        return Int(length) <= end - position
    }

    private struct SequenceParseResult {
        let items: [DicomSequenceItem]
        let delimiterOffset: Int?
    }

    private static func parseSequenceItemsResult(
        in data: Data,
        offset: inout Int,
        end: Int,
        littleEndian: Bool,
        explicitVR: Bool,
        characterSet: DicomSpecificCharacterSet?,
        requiresSequenceDelimiter: Bool,
        valueLengthLimit: ValueLengthLimit? = nil,
        valueDataReader: ValueDataReader? = nil,
        state: inout DicomDataSetParseState,
        sequenceDepth: Int
    ) throws -> SequenceParseResult {
        var items: [DicomSequenceItem] = []

        while offset < end {
            try Task.checkCancellation()
            state.recordStructuralLocation()
            guard offset + 8 <= end else {
                throw requiresSequenceDelimiter
                    ? DicomSequenceValueParserError.missingSequenceDelimiter
                    : DicomSequenceValueParserError.unexpectedEnd
            }

            let tagOffset = offset
            let tag = try readTag(data, offset: &offset, littleEndian: littleEndian)
            let length = try readUInt32(data, offset: &offset, littleEndian: littleEndian)

            if tag == sequenceDelimiterTag {
                try validateDelimiterLength(length, tag: tag)
                guard requiresSequenceDelimiter else {
                    throw DicomSequenceValueParserError.unexpectedSequenceDelimiter
                }
                return SequenceParseResult(items: items, delimiterOffset: tagOffset)
            }

            if tag == itemDelimiterTag {
                try validateDelimiterLength(length, tag: tag)
                throw DicomSequenceValueParserError.unexpectedItemDelimiter
            }

            guard tag == itemTag else {
                throw DicomSequenceValueParserError.expectedItem(tag)
            }
            state.recordStructuralLocation(item: items.count)
            try state.consumeItem()
            state.itemPath.append(items.count)
            defer { state.itemPath.removeLast() }

            if length == undefinedLength {
                let dataSet = try parseDataSet(
                    in: data,
                    offset: &offset,
                    end: end,
                    littleEndian: littleEndian,
                    explicitVR: explicitVR,
                    inheritedCharacterSet: characterSet,
                    requiresItemDelimiter: true,
                    valueLengthLimit: valueLengthLimit,
                    valueDataReader: valueDataReader,
                    state: &state,
                    sequenceDepth: sequenceDepth
                )
                items.append(DicomSequenceItem(dataSet: dataSet))
            } else {
                let itemEnd = try boundedEnd(
                    offset: offset,
                    length: Int(length),
                    end: end,
                    error: DicomSequenceValueParserError.itemExceedsBounds
                )
                let dataSet = try parseDataSet(
                    in: data,
                    offset: &offset,
                    end: itemEnd,
                    littleEndian: littleEndian,
                    explicitVR: explicitVR,
                    inheritedCharacterSet: characterSet,
                    requiresItemDelimiter: false,
                    valueLengthLimit: valueLengthLimit,
                    valueDataReader: valueDataReader,
                    state: &state,
                    sequenceDepth: sequenceDepth
                )
                items.append(DicomSequenceItem(dataSet: dataSet))
                offset = itemEnd
            }
        }

        if requiresSequenceDelimiter {
            state.recordStructuralLocation()
            throw DicomSequenceValueParserError.missingSequenceDelimiter
        }
        return SequenceParseResult(items: items, delimiterOffset: nil)
    }

    private static func validateDelimiterLength(_ length: UInt32, tag: Int) throws {
        guard length == 0 else {
            throw DicomSequenceValueParserError.invalidDelimiterLength(tag: tag, length: length)
        }
    }

    private static func boundedEnd(offset: Int, length: Int, end: Int, error: Error) throws -> Int {
        guard offset >= 0, length >= 0, offset <= end, length <= end - offset else {
            throw error
        }
        return offset + length
    }

    package static func readElementHeader(
        _ data: Data,
        offset: inout Int,
        tag: Int,
        littleEndian: Bool,
        explicitVR: Bool
    ) throws -> (vr: DicomVR, length: UInt32) {
        let header = try readElementHeader(data, offset: &offset, tag: tag, littleEndian: littleEndian,
                                           explicitVR: explicitVR, dictionary: tagDictionary)
        return (header.vr, header.length)
    }

    /// `hasUnknownVR` marks an explicit VR field that names no known VR: the element is read by the layout of
    /// `DicomVR.unknownExplicitLayout` and returned as UN (issue #3344).
    private static func readElementHeader(
        _ data: Data, offset: inout Int, tag: Int, littleEndian: Bool,
        explicitVR: Bool, dictionary: DCMDictionary
    ) throws -> (vr: DicomVR, length: UInt32, hasUnknownVR: Bool) {
        if explicitVR {
            let vrCode = try readASCII(data, offset: &offset, length: 2)
            // `DicomVR` also names `??`, `RT` and `--`, which no standard element carries.
            guard let vr = DicomVR(code: vrCode), ![.QQ, .RT, .implicitRaw, .unknown].contains(vr) else {
                guard offset + 2 <= data.count else {
                    throw DicomSequenceValueParserError.unexpectedEnd
                }
                let field = data.startIndex + offset - 2
                guard let layout = DicomVR.unknownExplicitLayout(first: data[field], second: data[field + 1],
                                                                 following: (data[field + 2], data[field + 3])) else {
                    throw DicomSequenceValueParserError.unsupportedVR(vrCode)
                }
                if layout == .longLength {
                    offset += 2
                    return (.UN, try readUInt32(data, offset: &offset, littleEndian: littleEndian), true)
                }
                return (.UN, UInt32(try readUInt16(data, offset: &offset, littleEndian: littleEndian)), true)
            }
            if vr.uses32BitLength {
                guard offset + 2 <= data.count else {
                    throw DicomSequenceValueParserError.unexpectedEnd
                }
                offset += 2
                return (vr, try readUInt32(data, offset: &offset, littleEndian: littleEndian), false)
            }
            return (vr, UInt32(try readUInt16(data, offset: &offset, littleEndian: littleEndian)), false)
        }

        let vr = dictionary.vrCode(forTag: tag).flatMap(DicomVR.init(code:)) ?? implicitVR(for: tag)
        return (vr, try readUInt32(data, offset: &offset, littleEndian: littleEndian), false)
    }

    private static func implicitVR(for tag: Int) -> DicomVR {
        switch tag {
        case DicomTag.sharedFunctionalGroupsSequence.rawValue,
             DicomTag.perFrameFunctionalGroupsSequence.rawValue,
             DicomTag.frameContentSequence.rawValue,
             DicomTag.planePositionSequence.rawValue,
             DicomTag.planeOrientationSequence.rawValue,
             DicomTag.pixelMeasuresSequence.rawValue,
             DicomTag.frameVOILUTSequence.rawValue,
             DicomTag.derivationImageSequence.rawValue,
             DicomTag.sourceImageSequence.rawValue,
             DicomTag.referencedSOPSequence.rawValue,
             DicomTag.referencedSeriesSequence.rawValue,
             DicomTag.segmentSequence.rawValue,
             DicomTag.segmentedPropertyCategoryCodeSequence.rawValue,
             DicomTag.segmentedPropertyTypeCodeSequence.rawValue,
             DicomTag.segmentIdentificationSequence.rawValue,
             DicomTag.surfaceSequence.rawValue,
             DicomTag.surfacePointsSequence.rawValue,
             DicomTag.surfacePointsNormalsSequence.rawValue,
             DicomTag.surfaceMeshPrimitivesSequence.rawValue,
             DicomTag.triangleStripSequence.rawValue,
             DicomTag.triangleFanSequence.rawValue,
             DicomTag.lineSequence.rawValue,
             DicomTag.referencedSurfaceSequence.rawValue,
             DicomTag.segmentSurfaceSourceInstanceSequence.rawValue,
             DicomTag.facetSequence.rawValue,
             DicomTag.referencedFrameOfReferenceSequence.rawValue,
             DicomTag.rtReferencedStudySequence.rawValue,
             DicomTag.rtReferencedSeriesSequence.rawValue,
             DicomTag.contourImageSequence.rawValue,
             DicomTag.structureSetROISequence.rawValue,
             DicomTag.rtROIObservationsSequence.rawValue,
             DicomTag.roiContourSequence.rawValue,
             DicomTag.contourSequence.rawValue,
             DicomTag.beamSequence.rawValue,
             DicomTag.controlPointSequence.rawValue,
             DicomTag.patientSetupSequence.rawValue,
             DicomTag.referencedSetupImageSequence.rawValue,
             DicomTag.referencedRTPlanSequence.rawValue,
             DicomTag.referencedReferenceImageSequence.rawValue,
             DicomTag.referencedStructureSetSequence.rawValue,
             DicomTag.referencedDoseSequence.rawValue,
             DicomTag.modalityLUTSequence.rawValue,
             DicomTag.voiLUTSequence.rawValue,
             DicomTag.presentationLUTSequence.rawValue,
             DicomTag.realWorldValueMappingSequence.rawValue,
             DicomTag.quantityDefinitionSequence.rawValue,
             DicomTag.measurementUnitsCodeSequence.rawValue,
             DicomTag.conceptNameCodeSequence.rawValue,
             DicomTag.conceptCodeSequence.rawValue,
             DicomTag.measuredValueSequence.rawValue,
             DicomTag.currentRequestedProcedureEvidenceSequence.rawValue,
             DicomTag.pertinentOtherEvidenceSequence.rawValue,
             DicomTag.contentTemplateSequence.rawValue,
             DicomTag.contentSequence.rawValue,
             DicomTag.sourceInstanceSequence.rawValue,
             DicomTag.waveformSequence.rawValue,
             DicomTag.channelDefinitionSequence.rawValue,
             DicomTag.channelSourceSequence.rawValue,
             DicomTag.channelSourceModifiersSequence.rawValue,
             DicomTag.sourceWaveformSequence.rawValue,
             DicomTag.channelSensitivityUnitsSequence.rawValue,
             DicomTag.waveformPresentationGroupSequence.rawValue,
             DicomTag.referencedImageSequence.rawValue,
             DicomTag.graphicAnnotationSequence.rawValue,
             DicomTag.textObjectSequence.rawValue,
             DicomTag.graphicObjectSequence.rawValue,
             DicomTag.graphicLayerSequence.rawValue,
             DicomTag.displayedAreaSelectionSequence.rawValue,
             DicomTag.radiopharmaceuticalInformationSequence.rawValue:
            return .SQ
        case DicomTag.dimensionIndexValues.rawValue,
             DicomTag.temporalPositionIndex.rawValue,
             DicomTag.frameAcquisitionNumber.rawValue,
             DicomTag.inStackPositionNumber.rawValue,
             DicomTag.numberOfWaveformSamples.rawValue,
             DicomTag.triggerSamplePosition.rawValue,
             DicomTag.numberOfSurfaces.rawValue,
             DicomTag.surfaceNumber.rawValue,
             DicomTag.numberOfSurfacePoints.rawValue,
             DicomTag.numberOfVectors.rawValue,
             DicomTag.surfaceCount.rawValue,
             DicomTag.referencedSurfaceNumber.rawValue:
            return .UL
        case DicomTag.longPrimitivePointIndexList.rawValue,
             DicomTag.longTrianglePointIndexList.rawValue:
            return .OL
        case DicomTag.lutDescriptor.rawValue,
             DicomTag.realWorldValueFirstValueMapped.rawValue,
             DicomTag.realWorldValueLastValueMapped.rawValue,
             DicomTag.segmentNumber.rawValue,
             DicomTag.referencedSegmentNumber.rawValue,
             DicomTag.recommendedDisplayCIELabValue.rawValue,
             DicomTag.maximumFractionalValue.rawValue,
             DicomTag.numberOfWaveformChannels.rawValue,
             DicomTag.waveformBitsStored.rawValue,
             DicomTag.waveformBitsAllocated.rawValue,
             DicomTag.referencedWaveformChannels.rawValue,
             DicomTag.graphicLayerRecommendedDisplayGrayscaleValue.rawValue,
             DicomTag.graphicLayerRecommendedDisplayCIELabValue.rawValue,
             DicomTag.graphicDimensions.rawValue,
             DicomTag.numberOfGraphicPoints.rawValue,
             DicomTag.imageRotation.rawValue:
            return .US
        case DicomTag.vectorDimensionality.rawValue:
            return .US
        case DicomTag.pointCoordinatesData.rawValue,
             DicomTag.vectorCoordinateData.rawValue:
            return .OF
        case DicomTag.recommendedPresentationOpacity.rawValue:
            return .FL
        case DicomTag.trianglePointIndexList.rawValue,
             DicomTag.primitivePointIndexList.rawValue:
            return .OW
        case DicomTag.lutData.rawValue:
            // LUT Data is US or OW. In Implicit VR, preserving the raw words
            // lets the descriptor-aware validator handle both encodings,
            // including packed 8-bit OW data.
            return .OW
        case DicomTag.roiNumber.rawValue,
             DicomTag.roiDisplayColor.rawValue,
             DicomTag.numberOfContourPoints.rawValue,
             DicomTag.contourNumber.rawValue,
             DicomTag.observationNumber.rawValue,
             DicomTag.referencedROINumber.rawValue,
             DicomTag.beamNumber.rawValue,
             DicomTag.numberOfControlPoints.rawValue,
             DicomTag.controlPointIndex.rawValue,
             DicomTag.waveformChannelNumber.rawValue,
             DicomTag.shutterLeftVerticalEdge.rawValue,
             DicomTag.shutterRightVerticalEdge.rawValue,
             DicomTag.shutterUpperHorizontalEdge.rawValue,
             DicomTag.shutterLowerHorizontalEdge.rawValue,
             DicomTag.centerOfCircularShutter.rawValue,
             DicomTag.radiusOfCircularShutter.rawValue,
             DicomTag.verticesOfPolygonalShutter.rawValue,
             DicomTag.graphicLayerOrder.rawValue:
            return .IS
        case DicomTag.realWorldValueSlope.rawValue,
             DicomTag.realWorldValueIntercept.rawValue,
             DicomTag.realWorldValueLUTData.rawValue,
             DicomTag.doubleFloatRealWorldValueFirstValueMapped.rawValue,
             DicomTag.doubleFloatRealWorldValueLastValueMapped.rawValue,
             DicomTag.floatingPointValue.rawValue:
            return .FD
        case DicomTag.referencedFrameNumber.rawValue,
             DicomTag.seriesNumber.rawValue,
             DicomTag.instanceNumber.rawValue,
             DicomTag.numberOfSeriesRelatedInstances.rawValue:
            return .IS
        case DicomTag.displayedAreaTopLeftHandCorner.rawValue,
             DicomTag.displayedAreaBottomRightHandCorner.rawValue:
            return .SL
        case DicomTag.pixelSpacing.rawValue,
             DicomTag.imagePositionPatient.rawValue,
             DicomTag.imageOrientationPatient.rawValue,
             DicomTag.sliceThickness.rawValue,
             DicomTag.sliceSpacing.rawValue,
             DicomTag.gridFrameOffsetVector.rawValue,
             DicomTag.doseGridScaling.rawValue,
             DicomTag.contourData.rawValue,
             DicomTag.sourceAxisDistance.rawValue,
             DicomTag.nominalBeamEnergy.rawValue,
             DicomTag.gantryAngle.rawValue,
             DicomTag.beamLimitingDeviceAngle.rawValue,
             DicomTag.patientSupportAngle.rawValue,
             DicomTag.tableTopEccentricAngle.rawValue,
             DicomTag.isocenterPosition.rawValue,
             DicomTag.cumulativeMetersetWeight.rawValue,
             DicomTag.windowCenter.rawValue,
             DicomTag.windowWidth.rawValue,
             DicomTag.rescaleIntercept.rawValue,
             DicomTag.rescaleSlope.rawValue,
             DicomTag.patientSize.rawValue,
             DicomTag.patientWeight.rawValue,
             DicomTag.radionuclideTotalDose.rawValue,
             DicomTag.radionuclideHalfLife.rawValue,
             DicomTag.decayFactor.rawValue,
             DicomTag.numericValue.rawValue,
             DicomTag.multiplexGroupTimeOffset.rawValue,
             DicomTag.triggerTimeOffset.rawValue,
             DicomTag.samplingFrequency.rawValue,
             DicomTag.channelSensitivity.rawValue,
             DicomTag.channelSensitivityCorrectionFactor.rawValue,
             DicomTag.channelBaseline.rawValue,
             DicomTag.channelTimeSkew.rawValue,
             DicomTag.channelSampleSkew.rawValue,
             DicomTag.channelOffset.rawValue,
             DicomTag.filterLowFrequency.rawValue,
             DicomTag.filterHighFrequency.rawValue,
             DicomTag.notchFilterFrequency.rawValue:
            return .DS
        case DicomTag.stackID.rawValue,
             DicomTag.codeValue.rawValue,
             DicomTag.codingSchemeDesignator.rawValue,
             DicomTag.mappingResource.rawValue,
             DicomTag.templateIdentifier.rawValue,
             DicomTag.realWorldValueLUTLabel.rawValue,
             DicomTag.multiplexGroupLabel.rawValue,
             DicomTag.channelLabel.rawValue:
            return .SH
        case DicomTag.referencedSOPClassUID.rawValue,
             DicomTag.referencedSOPInstanceUID.rawValue,
             DicomTag.sopClassUID.rawValue,
             DicomTag.sopInstanceUID.rawValue,
             DicomTag.referencedFrameOfReferenceUID.rawValue,
             DicomTag.trackingUID.rawValue,
             DicomTag.uid.rawValue:
            return .UI
        case DicomTag.photometricInterpretation.rawValue,
             DicomTag.imageType.rawValue,
             DicomTag.conversionType.rawValue,
             DicomTag.presentationLUTShape.rawValue,
             DicomTag.voiLUTFunction.rawValue,
             DicomTag.valueType.rawValue,
             DicomTag.relationshipType.rawValue,
             DicomTag.continuityOfContent.rawValue,
             DicomTag.graphicType.rawValue,
             DicomTag.graphicAnnotationUnits.rawValue,
             DicomTag.graphicFilled.rawValue,
             DicomTag.presentationSizeMode.rawValue,
             DicomTag.imageHorizontalFlip.rawValue,
             DicomTag.shutterShape.rawValue,
             DicomTag.completionFlag.rawValue,
             DicomTag.verificationFlag.rawValue,
             DicomTag.segmentationType.rawValue,
             DicomTag.segmentAlgorithmType.rawValue,
             DicomTag.segmentationFractionalType.rawValue,
             DicomTag.doseUnits.rawValue,
             DicomTag.doseType.rawValue,
             DicomTag.doseSummationType.rawValue,
             DicomTag.contourGeometricType.rawValue,
             DicomTag.roiGenerationAlgorithm.rawValue,
             DicomTag.rtROIInterpretedType.rawValue,
             DicomTag.rtPlanGeometry.rawValue,
             DicomTag.rtPlanRelationship.rawValue,
             DicomTag.beamType.rawValue,
             DicomTag.radiationType.rawValue,
             DicomTag.primaryDosimeterUnit.rawValue:
            return .CS
        case DicomTag.units.rawValue,
             DicomTag.suvType.rawValue,
             DicomTag.decayCorrection.rawValue,
             DicomTag.correctedImage.rawValue,
             DicomTag.patientSex.rawValue,
             DicomTag.modalitiesInStudy.rawValue,
             DicomTag.waveformOriginality.rawValue,
             DicomTag.channelStatus.rawValue,
             DicomTag.waveformSampleInterpretation.rawValue:
            return .CS
        case DicomTag.windowCenterWidthExplanation.rawValue,
             DicomTag.rescaleType.rawValue,
             DicomTag.lutExplanation.rawValue,
             DicomTag.modalityLUTType.rawValue,
             DicomTag.codeMeaning.rawValue,
             DicomTag.segmentLabel.rawValue,
             DicomTag.segmentAlgorithmName.rawValue,
             DicomTag.trackingID.rawValue,
             DicomTag.contentLabel.rawValue,
             DicomTag.graphicLayer.rawValue,
             DicomTag.structureSetName.rawValue,
             DicomTag.roiName.rawValue,
             DicomTag.roiObservationLabel.rawValue,
             DicomTag.rtPlanName.rawValue,
             DicomTag.beamName.rawValue,
             DicomTag.beamDescription.rawValue,
             DicomTag.treatmentMachineName.rawValue,
             DicomTag.secondaryCaptureDeviceID.rawValue,
             DicomTag.secondaryCaptureDeviceManufacturer.rawValue,
             DicomTag.secondaryCaptureDeviceManufacturerModelName.rawValue,
             DicomTag.secondaryCaptureDeviceSoftwareVersions.rawValue,
             DicomTag.channelDerivationDescription.rawValue:
            return .LO
        case DicomTag.segmentDescription.rawValue,
             DicomTag.contentDescription.rawValue,
             DicomTag.unformattedTextValue.rawValue,
             DicomTag.graphicLayerDescription.rawValue,
             DicomTag.structureSetDescription.rawValue,
             DicomTag.roiDescription.rawValue,
             DicomTag.rtPlanDescription.rawValue,
             DicomTag.derivationDescription.rawValue:
            return .ST
        case DicomTag.textValue.rawValue:
            return .UT
        case DicomTag.rationalNumeratorValue.rawValue:
            return .SL
        case DicomTag.rationalDenominatorValue.rawValue,
             DicomTag.encapsulatedDocumentLength.rawValue:
            return .UL
        case DicomTag.encapsulatedDocument.rawValue:
            return .OB
        case DicomTag.waveformData.rawValue,
             DicomTag.waveformPaddingValue.rawValue:
            return .OW
        case DicomTag.contentCreatorName.rawValue,
             DicomTag.roiInterpreter.rawValue,
             DicomTag.personName.rawValue:
            return .PN
        case DicomTag.radiopharmaceuticalStartTime.rawValue,
             DicomTag.acquisitionTime.rawValue,
             DicomTag.instanceCreationTime.rawValue,
             DicomTag.contentTime.rawValue,
             DicomTag.presentationCreationTime.rawValue,
             DicomTag.timeOfSecondaryCapture.rawValue,
             DicomTag.seriesTime.rawValue,
             DicomTag.time.rawValue:
            return .TM
        case DicomTag.radiopharmaceuticalStartDateTime.rawValue,
             DicomTag.dateTime.rawValue:
            return .DT
        case DicomTag.date.rawValue,
             DicomTag.instanceCreationDate.rawValue,
             DicomTag.contentDate.rawValue,
             DicomTag.presentationCreationDate.rawValue,
             DicomTag.dateOfSecondaryCapture.rawValue:
            return .DA
        case DicomTag.graphicData.rawValue,
             DicomTag.boundingBoxTopLeftHandCorner.rawValue,
             DicomTag.boundingBoxBottomRightHandCorner.rawValue,
             DicomTag.anchorPoint.rawValue,
             DicomTag.waveformDataDisplayScale.rawValue:
            return .FL
        case DicomTag.documentTitle.rawValue:
            return .ST
        case DicomTag.mimeTypeOfEncapsulatedDocument.rawValue,
             DicomTag.listOfMIMETypes.rawValue:
            return .LO
        default:
            return dictionaryVR(for: tag) ?? .UN
        }
    }

    /// Fallback for tags outside the curated switch above: resolves the VR from
    /// the bundled DICOM dictionary. Without this, implicit-VR network datasets
    /// (for example C-FIND responses) decode identifier tags as UN, whose bytes
    /// are dropped by every string accessor.
    private static func dictionaryVR(for tag: Int) -> DicomVR? {
        guard let code = tagDictionary.vrCode(forTag: tag) else { return nil }
        return DicomVR(code: code)
    }

    private static func value(
        for vr: DicomVR,
        data: Data,
        littleEndian: Bool,
        characterSet: DicomSpecificCharacterSet,
        fallback: DicomSpecificCharacterSet?
    ) -> DicomDataValue {
        if let value = DicomDataValueDecoder.binaryValue(for: vr, data: data, littleEndian: littleEndian) {
            return value
        }
        if [.LT, .ST, .UT].contains(vr) {
            var value = data
            while value.last == 0x20 { value.removeLast() }
            let text = characterSet.decodePreservingWhitespace(value, vr: vr, fallback: fallback)
            return text.isEmpty ? .empty : .strings([text])
        }
        let text = characterSet.decode(data, vr: vr, fallback: fallback).trimmingCharacters(in: valuePadding)
        let values = text.split(separator: "\\", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: valuePadding)
        }
        return values.isEmpty || (values.count == 1 && values[0].isEmpty) ? .empty : .strings(values)
    }

    /// Built once instead of twice per text value (issue #3051).
    private static let valuePadding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))

    private static func validatedValue(for vr: DicomVR, data: Data, littleEndian: Bool,
                                       characterSet: DicomSpecificCharacterSet?, purpose: DicomDataSetPurpose,
                                       preserveLeadingWhitespace: Bool, unreturnedRepertoire: inout Bool) throws
        -> Result<DicomDataValue, DicomDataSetReadResult.Diagnostic.Reason> {
        let width: Int
        switch vr {
        case .US, .SS, .OW: width = 2
        case .UL, .SL, .FL, .OF, .OL, .AT: width = 4
        case .UV, .SV, .FD, .OD, .OV: width = 8
        default: width = 1
        }
        guard data.count.isMultiple(of: width) else { throw DicomDataSetReadResult.Diagnostic.Reason.invalidBinaryLength }
        guard data.count.isMultiple(of: 2) else { throw DicomDataSetReadResult.Diagnostic.Reason.invalidValueLength }
        if data.isEmpty { return .success(.empty) }
        if let binary = DicomDataValueDecoder.binaryValue(for: vr, data: data, littleEndian: littleEndian) { return .success(binary) }
        let extended = [DicomVR.SH, .LO, .PN, .LT, .ST, .UC, .UT].contains(vr)
        guard let encoding = extended ? characterSet : .defaultCharacterSet else {
            throw DicomSpecificCharacterSet.Failure.unsupportedDeclaration
        }
        let text: String
        do {
            text = try encoding.decodeValidated(data, vr: vr)
        } catch DicomSpecificCharacterSet.Failure.invalidEncodedText {
            // The value may only lack the return to the initial repertoire (issue #3389).
            text = try encoding.decodeValidated(data, vr: vr, toleratesUnreturnedRepertoire: true)
            unreturnedRepertoire = true
        }
        if let reason = DicomTextValueValidator.failure(text, vr: vr, characterSet: encoding, purpose: purpose,
                                                         includesPadding: true) { return .failure(reason) }
        if [.LT, .ST, .UT, .UR].contains(vr) {
            var value = text
            while value.last == " " { value.removeLast() }
            return .success(value.isEmpty ? .empty : .strings([value]))
        }
        let values = text.split(separator: "\\", omittingEmptySubsequences: false).map {
            // Timezone Offset From UTC forbids leading spaces despite its SH representation.
            // Keep that evidence for SOP Common without hiding source multiplicity.
            if preserveLeadingWhitespace, vr == .SH {
                var value = String($0)
                while value.last == " " { value.removeLast() }
                return value
            }
            return String($0).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\0")))
        }
        return .success(values.count == 1 && values[0].isEmpty ? .empty : .strings(values))
    }

    private static func skipPixelData(
        in data: Data,
        offset: inout Int,
        end: Int,
        length: UInt32,
        littleEndian: Bool,
        state: inout DicomDataSetParseState,
        tag elementTag: Int = DicomTag.pixelData.rawValue
    ) throws -> Int? {
        try Task.checkCancellation()
        if length != undefinedLength {
            let valueEnd = try boundedEnd(
                offset: offset,
                length: Int(length),
                end: end,
                error: DicomSequenceValueParserError.elementExceedsBounds(elementTag)
            )
            defer { offset = valueEnd }
            guard state.pixelDataIsEncapsulated, elementTag == DicomTag.pixelData.rawValue else { return nil }
            return try definedLengthFragmentCount(in: data, from: offset, to: valueEnd, littleEndian: littleEndian,
                                                  state: &state)
        }

        var fragmentIndex = 0
        while offset < end {
            try Task.checkCancellation()
            state.recordStructuralLocation(tag: elementTag)
            guard offset + 8 <= end else {
                throw DicomSequenceValueParserError.unexpectedEnd
            }
            let tag = try readTag(data, offset: &offset, littleEndian: littleEndian)
            let itemLength = try readUInt32(data, offset: &offset, littleEndian: littleEndian)
            if tag == sequenceDelimiterTag {
                try validateDelimiterLength(itemLength, tag: tag)
                return max(0, fragmentIndex - 1) // The first item is the Basic Offset Table.
            }
            guard tag == itemTag else {
                throw DicomSequenceValueParserError.expectedItem(tag)
            }
            state.recordStructuralLocation(tag: elementTag, item: fragmentIndex)
            try state.consumeItem()
            guard itemLength != undefinedLength else {
                throw DicomSequenceValueParserError.unsupportedUndefinedLengthElement(tag)
            }
            let itemEnd = try boundedEnd(
                offset: offset,
                length: Int(itemLength),
                end: end,
                error: DicomSequenceValueParserError.elementExceedsBounds(tag)
            )
            offset = itemEnd
            fragmentIndex += 1
        }
        state.recordStructuralLocation(tag: elementTag)
        throw DicomSequenceValueParserError.missingSequenceDelimiter
    }

    /// The whole fragments of an item sequence written as a value of defined length, which PS3.5 A.4 does not allow
    /// and readers accept: what is not an item ends the count. Nil when the value does not start with an item.
    private static func definedLengthFragmentCount(
        in data: Data, from start: Int, to end: Int, littleEndian: Bool, state: inout DicomDataSetParseState
    ) throws -> Int? {
        var offset = start
        var itemCount = 0
        while offset + 8 <= end {
            try Task.checkCancellation()
            guard try readTag(data, offset: &offset, littleEndian: littleEndian) == itemTag else { break }
            let length = try readUInt32(data, offset: &offset, littleEndian: littleEndian)
            guard length != undefinedLength, Int(length) <= end - offset else { break }
            try state.consumeItem()
            offset += Int(length)
            itemCount += 1
        }
        return itemCount == 0 ? nil : itemCount - 1 // The first item is the Basic Offset Table.
    }

    package static func readTag(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> Int {
        let group = try readUInt16(data, offset: &offset, littleEndian: littleEndian)
        let element = try readUInt16(data, offset: &offset, littleEndian: littleEndian)
        return Int(group) << 16 | Int(element)
    }

    private static func readASCII(_ data: Data, offset: inout Int, length: Int) throws -> String {
        guard offset >= 0, length >= 0, offset <= data.count, length <= data.count - offset else {
            throw DicomSequenceValueParserError.unexpectedEnd
        }
        let start = data.startIndex + offset
        let value = String(data: data[start..<(start + length)], encoding: .ascii) ?? ""
        offset += length
        return value
    }

    private static func readUInt16(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> UInt16 {
        guard let value = data.dicomIntegerIfPresent(at: offset, as: UInt16.self, littleEndian: littleEndian) else {
            throw DicomSequenceValueParserError.unexpectedEnd
        }
        offset += 2
        return value
    }

    private static func readUInt32(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> UInt32 {
        guard let value = data.dicomIntegerIfPresent(at: offset, as: UInt32.self, littleEndian: littleEndian) else {
            throw DicomSequenceValueParserError.unexpectedEnd
        }
        offset += 4
        return value
    }
}

package enum DicomSequenceValueParserError: Error, Equatable {
    case invalidBounds
    case unexpectedEnd
    case unsupportedVR(String)
    case expectedItem(Int)
    case itemExceedsBounds
    case elementExceedsBounds(Int)
    case unsupportedUndefinedLengthElement(Int)
    case missingItemDelimiter
    case missingSequenceDelimiter
    case unexpectedItemDelimiter
    case unexpectedSequenceDelimiter
    case invalidDelimiterLength(tag: Int, length: UInt32)
}
