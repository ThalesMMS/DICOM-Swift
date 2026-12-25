//
//  DCMDecoder+DataSet.swift
//  DicomCore
//
//  Adds data set support to DCMDecoder.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import DicomData

public extension DCMDecoder {
    var dataSet: DicomDataSet { dataSet(withPixelData: true) }

    /// ``dataSet`` without Pixel Data (7FE0,0010). ``dataSet`` copies that value whole, also from a mapped file: this
    /// is for a caller that reads the frames one by one, or none of them, from an object of any size.
    var dataSetWithoutPixelData: DicomDataSet { dataSet(withPixelData: false) }

    private func dataSet(withPixelData: Bool) -> DicomDataSet {
        synchronized {
            var tags = Set(dicomInfoDict.keys).union(tagMetadataCache.keys)
            if !withPixelData { tags.remove(DicomTag.pixelData.rawValue) }
            let context = contextualVRContextUnsafe()
            let elements = tags.compactMap { dataElementUnsafe(for: $0, context: context) }
            return DicomDataSet(elements: elements)
        }
    }

    /// The elements the file has after Pixel Data (7FE0,0010), in tag order: private groups such as the raw data of an
    /// ultrasound clip, Digital Signatures, Data Set Trailing Padding. The header parse ends at Pixel Data, so
    /// ``dataSet`` does not have them (issue #4338). Bytes there that no element header can be, such as the zeros that
    /// pad some files, are not elements; an element whose header is there and whose value cannot be read, or whose bytes
    /// the declared frames would take for samples, throws `DicomPart10RewriteError.elementAfterPixelDataUnreadable`.
    func elementsAfterPixelData() throws -> [DicomDataElement] {
        try synchronized {
            guard dicomInfoDict[DicomTag.pixelData.rawValue] != nil, let end = try pixelDataEndUnsafe() else { return [] }
            return try elementsUnsafe(from: end).map {
                DicomDataElement(tag: $0.tag, vr: $0.vr, value: $0.value, name: dict.description(forTag: $0.tag),
                                 verbatimText: $0.verbatimText, hasUndefinedLengthFragments: $0.hasUndefinedLengthFragments)
            }
        }
    }

    /// The root elements from `end` on, where the Pixel Data value ends.
    private func elementsUnsafe(from end: Int) throws -> [DicomDataElement] {
        let dataSetOffset = try? DicomPart10FileMetaParser.parse(dicomData).dataSetOffset
        let explicitVR = dataSetOffset.map(encodesExplicitVRUnsafe) ?? isExplicitVRTransferSyntax
        do {
            return try DicomDataSetParser.elementsAfterPixelData(
                in: dicomData, startingAt: end, littleEndian: littleEndian, explicitVR: explicitVR,
                characterSet: activeCharacterSet
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DicomPart10RewriteError.elementAfterPixelDataUnreadable
        }
    }

    /// The data set as the file has it, each value with its bytes, for a check that a copy kept them (issue #4364).
    internal func sourceValues() throws -> DicomDataSet {
        try synchronized {
            let offset = try DicomPart10FileMetaParser.parse(dicomData).dataSetOffset
            return try DicomDataSetParser.sourceValues(in: dicomData, startingAt: offset, littleEndian: littleEndian,
                                                       explicitVR: encodesExplicitVRUnsafe(at: offset),
                                                       readingTextIn: assumedCharacterSet)
        }
    }

    /// Refuses a file whose damage before Pixel Data ended the header parse: ``dataSet`` lacks what comes after it, the
    /// image included (issue #4368). A file whose image was reached has all that a rewrite writes back, and so has an
    /// object without one when the parser that reads to the end of the file finds no other element.
    internal func requireWholeDataSet() throws {
        guard !readsWholeDataSet else { return }
        let read = dataSet
        guard !read.contains(.pixelData) else { return }
        do {
            if try sourceValues().elements.allSatisfy({ read.contains($0.tag) }) { return }
        } catch is CancellationError {
            throw CancellationError()
        } catch {}
        throw DicomPart10RewriteError.dataSetNotReadWhole
    }

    /// Whether the data set at `offset` has VR fields: one in Implicit VR under a File Meta that declares Explicit VR
    /// is read as it is encoded.
    private func encodesExplicitVRUnsafe(at offset: Int) -> Bool {
        isExplicitVRTransferSyntax && DicomDataSetParser.firstElementTagIfImplicitVR(in: dicomData, at: offset) == nil
    }

    /// ``dataSet`` with the elements after Pixel Data, for a caller that writes the data set back.
    func dataSetForWriting() throws -> DicomDataSet {
        var complete = dataSet
        for element in try elementsAfterPixelData() { complete.set(element) }
        return complete
    }

    /// Where the Pixel Data element ends: after its Sequence Delimitation Item when encapsulated, else after the longer
    /// of its declared length and its frames. Nil when that cannot be told or the file ends first.
    ///
    /// Throws when Number of Frames declares more frames than the value holds and elements follow the value: the last
    /// frames would be read from the bytes of those elements, and the elements would be lost.
    private func pixelDataEndUnsafe() throws -> Int? {
        let end: Int
        if compressedImage {
            guard let descriptor = makeEncapsulatedPixelDataDescriptorUnsafe(),
                  let delimiter = DicomPart10PixelDataPreserver.sequenceDelimiterOffset(of: descriptor, in: dicomData) else { return nil }
            end = delimiter + 8
        } else {
            guard offset >= 4, offset <= dicomData.count else { return nil }
            let declared = dicomData.dicomInteger(at: offset - 4, as: UInt32.self, littleEndian: littleEndian)
            guard declared != UInt32.max else { return nil }
            let declaredEnd = offset + Int(declared)
            // No descriptor when the file ends before its frames do.
            let framesEnd = makePixelDataDescriptorUnsafe().map { $0.pixelDataOffset + $0.totalPixelBytes }
            if framesEnd.map({ $0 > declaredEnd }) ?? true, try !elementsUnsafe(from: declaredEnd).isEmpty {
                throw DicomPart10RewriteError.elementAfterPixelDataUnreadable
            }
            guard let framesEnd else { return nil }
            end = max(declaredEnd, framesEnd)
        }
        return end <= dicomData.count ? end : nil
    }

    /// The top-level sequences ``dataSet`` gives without items because their value could not be parsed whole, in
    /// tag order: a file that ends inside an item, an item that declares more bytes than remain. A caller that
    /// rewrites or converts the data set reads this to tell an empty sequence from a lost one (issue #3438).
    var unreadableSequences: [DicomUnreadableSequence] {
        synchronized {
            let context = contextualVRContextUnsafe()
            return Set(dicomInfoDict.keys).union(tagMetadataCache.keys).sorted().compactMap { tag in
                let metadata = tagMetadataCache[tag]
                guard effectiveVR(for: tag, metadata: metadata) == .SQ else { return nil }
                do {
                    _ = try sequenceItems(for: tag, metadata: metadata, context: context)
                    return nil
                } catch {
                    return DicomUnreadableSequence(tag: tag, reason: String(describing: error))
                }
            }
        }
    }

    /// Refuses, naming its tag, a sequence that ``dataSet`` gives without items because it could not be read whole, but
    /// for those of `replacedTags`: an object derived from this one would lose what it holds (issue #4572).
    func requireReadableSequences(except replacedTags: Set<Int> = []) throws {
        if let unreadable = unreadableSequences.first(where: { !replacedTags.contains($0.tag) }) {
            throw DicomPart10RewriteError.unreadableSequence(tag: unreadable.tag)
        }
    }

    /// ``dataSet`` or another read of this file with the bytes of each sequence in ``unreadableSequences``, but for
    /// those of `excludedTags`, in place of the empty one: it can be written back only in the encoding of this file
    /// (issue #4341).
    internal func restoringUnreadableSequences(in dataSet: DicomDataSet, except excludedTags: Set<Int> = []) throws -> DicomDataSet {
        var result = dataSet
        for sequence in unreadableSequences where !excludedTags.contains(sequence.tag) && dataSet.contains(sequence.tag) {
            let element: DicomDataElement? = synchronized {
                guard let metadata = tagMetadataCache[sequence.tag], let bytes = rawValueData(for: metadata) else { return nil }
                return DicomDataElement(tag: sequence.tag, vr: metadata.valueIsImplicitVRLittleEndian ? .UN : .SQ,
                                        value: .bytes(Data(bytes)), name: dict.description(forTag: sequence.tag))
            }
            guard let element else { throw DicomPart10RewriteError.unreadableSequence(tag: sequence.tag) }
            result.set(element)
        }
        return result
    }

    func dataElement(for tag: DicomTag) -> DicomDataElement? {
        dataElement(for: tag.rawValue)
    }

    func dataElement(for tag: Int) -> DicomDataElement? {
        synchronized {
            dataElementUnsafe(for: tag, context: contextualVRContextUnsafe())
        }
    }

    /// The bytes the file has for the value of a top-level element before Pixel Data that the header parse left
    /// undecoded, as it does with every private one; empty for a value of zero length, nil for any other element.
    /// They tell whether a copy that gives the element with another VR kept its value (issue #4385).
    func valueBytes(for tag: Int) -> Data? {
        synchronized { () -> Data? in
            guard let metadata = tagMetadataCache[tag] else { return nil }
            return metadata.elementLength == 0 ? Data() : rawValueData(for: metadata).map { Data($0) }
        }
    }

    /// Builds the data element for `tag` without taking the decoder lock; nil when the tag was never read.
    /// Keeps the source bytes of text the declared character set cannot carry and resolves context-dependent VRs.
    private func dataElementUnsafe(for tag: Int, context: DicomPixelValueContext) -> DicomDataElement? {
        guard dicomInfoDict[tag] != nil || tagMetadataCache[tag] != nil else {
            return nil
        }

        let metadata = tagMetadataCache[tag]
        if let metadata, metadata.vr == .UN, let resolved = privateElementWrittenAsUN(tag: tag, metadata: metadata) {
            return resolved
        }
        let vr = effectiveVR(for: tag, metadata: metadata)
        let name = dict.description(forTag: tag)
        let value = dataValue(for: tag, vr: vr, metadata: metadata, context: context)
        // Text the declared character set cannot carry is written back as read (issue #3255).
        let verbatim = metadata.flatMap { rawValueData(for: $0) }.flatMap {
            DicomVerbatimText.capture(tag: tag, vr: vr, bytes: $0, value: value, characterSet: activeCharacterSet)
        }
        let element = DicomDataElement(tag: tag, vr: vr, value: value, name: name, verbatimText: verbatim)
        guard DicomContextualVRResolver.needsContext(tag), let metadata, let bytes = rawValueData(for: metadata) else { return element }
        return DicomContextualVRResolver.resolveLegacyElement(element, bytes: bytes,
            explicitVR: isExplicitVRTransferSyntax, littleEndian: littleEndian, context: context)
    }

    /// A private element the file writes with explicit VR UN, given with the VR its creator's definition in
    /// `DicomPrivateDictionary.standard` has: the value of a UN element is in Implicit VR Little Endian
    /// (PS3.5 6.2.2), so it is read as an Implicit VR file's element is, by its creator (issue #3438). Nil keeps
    /// the element UN: no creator, no definition, a sequence, text outside the default repertoire (an item of an
    /// Implicit VR value has no Specific Character Set of its own to read it by), or a value the VR cannot hold.
    private func privateElementWrittenAsUN(tag: Int, metadata: TagMetadata) -> DicomDataElement? {
        let group = tag >> 16, number = tag & 0xFFFF
        guard !group.isMultiple(of: 2), number >= 0x1000, metadata.elementLength >= 0,
              metadata.offset >= 0, metadata.offset + metadata.elementLength <= dicomData.count else { return nil }
        let creatorTag = group << 16 | number >> 8
        let creator = infoUnsafe(for: creatorTag).trimmingCharacters(in: .whitespaces)
        guard !creator.isEmpty, creator.utf8.count <= 64,
              let vr = DicomData.DicomPrivateDictionary.standard.vr(group: UInt16(group), creator: creator, offset: UInt8(number & 0xFF)),
              vr != .SQ, vr != .UN else { return nil }
        let raw = dicomData[metadata.offset..<(metadata.offset + metadata.elementLength)]
        func implicitElement(_ tag: Int, _ value: Data) -> Data {
            var bytes = Data()
            for word in [UInt16(tag >> 16), UInt16(tag & 0xFFFF)] { bytes.append(contentsOf: [UInt8(word & 0xFF), UInt8(word >> 8)]) }
            let length = UInt32(value.count)
            bytes.append(contentsOf: [UInt8(length & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length >> 16 & 0xFF), UInt8(length >> 24)])
            return bytes + value
        }
        var creatorBytes = Data(creator.utf8)
        if !creatorBytes.count.isMultiple(of: 2) { creatorBytes.append(0x20) }
        guard let element = (try? DicomDataSetParser.dataSet(
                  from: implicitElement(creatorTag, creatorBytes) + implicitElement(tag, Data(raw)),
                  transferSyntax: .implicitVRLittleEndian, limits: .default, privateDictionary: .standard))?[tag],
              element.vr == vr else { return nil }
        if case .strings = element.value, !raw.allSatisfy({ $0 < 0x80 && $0 != 0x1B }) { return nil }
        // Raw words follow the byte order of the file in a data set, which a UN value does not (issue #4387).
        let value = littleEndian ? element.value : element.swappingWordValueByteOrder().value
        return DicomDataElement(tag: tag, vr: vr, value: value, name: dict.description(forTag: tag),
                                verbatimText: element.verbatimText)
    }

    /// Called under the decoder lock. Context contains only small discriminators;
    /// the modality LUT needs a presence marker, not a recursive read of its table.
    internal func contextualVRContextUnsafe() -> DicomPixelValueContext {
        let elements = DicomPixelValueContext.discriminatorTags.compactMap { tag -> DicomDataElement? in
            guard dicomInfoDict[tag] != nil || tagMetadataCache[tag] != nil else { return nil }
            let metadata = tagMetadataCache[tag]
            let vr = effectiveVR(for: tag, metadata: metadata)
            if tag == 0x00283000, vr == .SQ {
                let items: [DicomSequenceItem] = (metadata?.elementLength ?? 0) > 0 ? [.init(dataSet: .init())] : []
                return .init(tag: tag, vr: vr, value: .sequence(items))
            }
            return .init(tag: tag, vr: vr, value: dataValue(for: tag, vr: vr, metadata: metadata, context: .init()))
        }
        return DicomPixelValueContext(.init(elements: elements))
    }

    internal func effectiveVR(for tag: Int, metadata: TagMetadata?) -> DicomVR {
        if let metadata, metadata.vr != .implicitRaw && metadata.vr != .unknown {
            return metadata.vr
        }
        // A Private Creator is LO (PS3.5 7.8.1), which an Implicit VR file cannot say.
        if !(tag >> 16).isMultiple(of: 2), (0x0010...0x00FF).contains(tag & 0xFFFF) { return .LO }
        return dictionaryVR(for: tag) ?? metadata?.vr ?? .unknown
    }

    private func dictionaryVR(for tag: Int) -> DicomVR? {
        guard let code = dict.vrCode(forTag: tag) else {
            return nil
        }
        return DicomVR(code: code)
    }

    private func dataValue(for tag: Int, vr: DicomVR, metadata: TagMetadata?, context: DicomPixelValueContext) -> DicomDataValue {
        if vr == .SQ {
            return .sequence((try? sequenceItems(for: tag, metadata: metadata, context: context)) ?? [])
        }

        // An implicit-VR element absent from the bundled dictionary, or one whose explicit VR field names no known
        // VR, has no trustworthy typed interpretation. Preserve its exact value bytes so
        // a later Explicit-VR rewrite can encode it as UN without corrupting
        // private or newly standardized attributes.
        if vr == .implicitRaw || vr == .unknown, let metadata, let raw = rawValueData(for: metadata) {
            return raw.isEmpty ? .empty : .bytes(raw)
        }

        if let metadata,
           let raw = rawValueData(for: metadata),
           let value = DicomDataValueDecoder.binaryValue(
               for: vr,
               data: raw,
               littleEndian: tag >> 16 == 2 ? true : littleEndian
           ) {
            return value
        }

        // LT, ST and UT are VM 1 and permit significant leading whitespace, line breaks,
        // and a literal backslash. Routing it through `dicomMultiValues` would
        // trim the value and split it as though it were a multi-valued UI
        // string. Remove only the single byte that can be DICOM even-length
        // padding, then preserve the decoded text verbatim.
        if [DicomVR.LT, .ST, .UT].contains(vr), let metadata, let raw = rawValueData(for: metadata) {
            var unpadded = raw
            if let last = unpadded.last, last == 0x20 || last == 0x00 {
                unpadded.removeLast()
            }
            let value = activeCharacterSet.decodePreservingWhitespace(unpadded)
            return value.isEmpty ? .empty : .strings([value])
        }

        let rawString = infoUnsafe(for: tag)
        let values = rawString.dicomMultiValues
        return values.isEmpty ? .empty : .strings(values)
    }

    /// The items of a top-level sequence for the readers of one kind of object: none when the file does not have it
    /// or its value cannot be read, which is logged. A sequence written with VR UN is read as any other (issue #4388).
    /// Called under the decoder lock.
    internal func sequenceItemsUnsafe(for tag: DicomTag, valueLengthLimit: DicomSequenceValueParser.ValueLengthLimit? = nil,
                                      context: DicomPixelValueContext? = nil) -> [DicomSequenceItem] {
        do {
            return try sequenceItems(for: tag.rawValue, metadata: tagMetadataCache[tag.rawValue], context: context,
                                     valueLengthLimit: valueLengthLimit, keepsNestedPixelData: false)
        } catch {
            if !(error is CancellationError) {
                logger.warning(String(format: "The items of sequence (%04X,%04X) cannot be read: ",
                                      tag.rawValue >> 16, tag.rawValue & 0xFFFF) + String(describing: error))
            }
            return []
        }
    }

    /// The items of the sequence `tag`, or the error that kept its value from being parsed whole.
    private func sequenceItems(for tag: Int, metadata: TagMetadata?, context: DicomPixelValueContext?,
                               valueLengthLimit: DicomSequenceValueParser.ValueLengthLimit? = nil,
                               keepsNestedPixelData: Bool = true) throws -> [DicomSequenceItem] {
        guard let metadata else { return [] }
        guard metadata.offset >= 0,
              metadata.elementLength >= 0,
              metadata.offset + metadata.elementLength <= dicomData.count else {
            throw DicomSequenceValueParserError.unexpectedEnd
        }
        func items(littleEndian: Bool, explicitVR: Bool) throws -> [DicomSequenceItem] {
            try DicomSequenceValueParser.parseItems(
                in: dicomData,
                valueOffset: metadata.offset,
                valueLength: metadata.elementLength,
                littleEndian: littleEndian,
                explicitVR: explicitVR,
                characterSet: activeCharacterSet, valueLengthLimit: valueLengthLimit, parentContext: context,
                parentSequenceTag: tag, keepsNestedPixelData: keepsNestedPixelData
            )
        }
        guard metadata.valueIsImplicitVRLittleEndian else {
            return try items(littleEndian: littleEndian, explicitVR: isExplicitVRTransferSyntax)
        }
        do {
            let implicit = try items(littleEndian: true, explicitVR: false)
            // The binary values of a data set are in the byte order of its file, which a UN value does not follow.
            return littleEndian ? implicit : implicit.map { $0.swappingWordValueByteOrder() }
        } catch is CancellationError {
            throw CancellationError()
        } catch let implicitError {
            // A system that only renames SQ to UN leaves the items in the Explicit VR of the file (issue #4388).
            do {
                return try items(littleEndian: littleEndian, explicitVR: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw implicitError
            }
        }
    }

    private func rawValueData(for metadata: TagMetadata) -> Data? {
        guard metadata.elementLength > 0,
              metadata.offset >= 0,
              metadata.offset <= dicomData.count,
              metadata.offset + metadata.elementLength <= dicomData.count else {
            return nil
        }
        return dicomData[metadata.offset..<(metadata.offset + metadata.elementLength)]
    }
}
