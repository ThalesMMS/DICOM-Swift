//
//  DicomSingleFrameCodecHeader.swift
//  DicomCore
//
//  The elements that the codec inputs of all the frames of a compressed object have in common,
//  encoded once.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The File Meta Information and the elements that the codec inputs of all the frames of a compressed object have in
/// common, encoded once (issue #4420). A frame adds its own functional groups and its codestream.
struct DicomSingleFrameCodecHeader: Sendable {
    /// Everything before the Per-Frame Functional Groups Sequence, and the elements between it and Pixel Data.
    private let leading: Data
    private let trailing: Data
    private let perFrameItems: [DicomSequenceItem]?
    /// The declaration the common elements were encoded under, which the functional groups follow.
    private let characterSet: DicomDataElement?
    private let frameCount: Int
    private let framesPerObject: Int
    private let forDecodingOnly: Bool

    /// The bytes of the common elements.
    var byteCount: Int { leading.count + trailing.count }

    /// The header of objects of `framesPerObject` of the `frameCount` frames of `source`. `forDecodingOnly` leaves out
    /// what no frame is decoded or described with (`DicomDataSet.reducedForDecoding`).
    init(dataSet source: DicomDataSet, transferSyntax: DicomTransferSyntax, frameCount: Int, framesPerObject: Int = 1,
         forDecodingOnly: Bool) throws {
        var dataSet = DicomSingleFramePart10Writer.withoutPixels(
            forDecodingOnly ? source.reducedForDecoding() : source, frameCount: framesPerObject)
        if case .sequence(let items) = dataSet[.perFrameFunctionalGroupsSequence]?.value {
            guard items.count == frameCount else { throw DicomSourceFrameIndex.Failure.invalidLayout }
            perFrameItems = items
            dataSet.remove(.perFrameFunctionalGroupsSequence)
            // `encodable` drops an unsupported declaration when the common elements do not encode under it. The functional
            // groups are encoded apart from them and follow the same declaration, so what they need is decided here.
            if let declared = dataSet[.specificCharacterSet],
               (try? DicomSpecificCharacterSet(definedTerms: declared.stringValues).validateDeclaration()) == nil,
               (try? Self.encoded([Self.perFrameElement(items)], under: declared)) == nil {
                dataSet.remove(.specificCharacterSet)
            }
        } else {
            perFrameItems = nil
        }
        // Issue #3053: Bits Allocated 12 describes no word size a codec delivers. The codestream's precision (at
        // most Bits Stored) fits 16-bit words, which is what GDCM decodes it into; the codec input says so.
        if dataSet.int(for: .bitsAllocated) == 12, (dataSet.int(for: .bitsStored) ?? 12) <= 12 {
            dataSet.set(.init(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16])))
        }
        // Encapsulated syntax headers are Explicit VR Little Endian. The encoding that proves the dataset writable is
        // the one used (it was encoded twice, issue #3051).
        let perFrameTag = DicomTag.perFrameFunctionalGroupsSequence.rawValue
        let written = try DicomSingleFramePart10Writer.encodable(dataSet) { dataSet in
            (dataSet: dataSet,
             leading: try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: dataSet.elements.filter { $0.tag < perFrameTag })),
             trailing: try Self.encoded(dataSet.elements.filter { $0.tag > perFrameTag }, under: dataSet[.specificCharacterSet]))
        }
        leading = try Self.fileMeta(for: written.dataSet, transferSyntax: transferSyntax) + written.leading
        trailing = written.trailing
        characterSet = written.dataSet[.specificCharacterSet]
        self.frameCount = frameCount
        self.framesPerObject = framesPerObject
        self.forDecodingOnly = forDecodingOnly
    }

    /// The Part 10 codec input of `frames`, whose codestream is `rawFrame`: a standard empty Basic Offset Table and one
    /// fragment after the header.
    func part10Data(frames: Range<Int>, rawFrame: Data) throws -> Data {
        guard frames.lowerBound >= 0, frames.upperBound <= frameCount, frames.count == framesPerObject else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        var perFrame = Data()
        if let perFrameItems {
            var items = Array(perFrameItems[frames])
            if forDecodingOnly { items = items.map { DicomSequenceItem(dataSet: $0.dataSet.reducedForDecoding()) } }
            perFrame = try Self.encoded([Self.perFrameElement(items)], under: characterSet)
        }
        guard let length = UInt32(exactly: rawFrame.count + rawFrame.count % 2), length != UInt32.max else {
            throw DicomSourceFrameIndex.Failure.frameLimit
        }
        var data = Data(capacity: leading.count + perFrame.count + trailing.count + Int(length) + 36)
        data.append(leading)
        data.append(perFrame)
        data.append(trailing)
        data.append(contentsOf: [0xE0, 0x7F, 0x10, 0, 0x4F, 0x42, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
        data.append(contentsOf: [0xFE, 0xFF, 0, 0xE0, 0, 0, 0, 0])
        data.append(contentsOf: [0xFE, 0xFF, 0, 0xE0])
        withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
        data.append(rawFrame)
        if rawFrame.count % 2 != 0 { data.append(0) }
        data.append(contentsOf: [0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0])
        return data
    }

    private static func perFrameElement(_ items: [DicomSequenceItem]) -> DicomDataElement {
        DicomDataElement(tag: DicomTag.perFrameFunctionalGroupsSequence.rawValue, vr: .SQ, value: .sequence(items))
    }

    /// Elements that follow a header declaring `characterSet`, encoded under it without the declaration.
    private static func encoded(_ elements: [DicomDataElement], under characterSet: DicomDataElement?) throws -> Data {
        guard !elements.isEmpty else { return Data() }
        let declaration = DicomDataSet(elements: characterSet.map { [$0] } ?? [])
        let declarationLength = try DicomDataSetWriter.dataSetData(from: declaration).count
        return Data(try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: declaration.elements + elements))
            .dropFirst(declarationLength))
    }

    private static func fileMeta(for dataSet: DicomDataSet, transferSyntax: DicomTransferSyntax) throws -> Data {
        let placeholderUID = DicomSingleFramePart10Writer.placeholderUID
        let defaultSOPClass = DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID
        do {
            return try DicomDataSetWriter.part10Data(
                fromEncodedDataSet: Data(), transferSyntax: transferSyntax,
                mediaStorageSOPClassUID: dataSet.string(for: .sopClassUID) ?? defaultSOPClass,
                mediaStorageSOPInstanceUID: dataSet.string(for: .sopInstanceUID) ?? placeholderUID
            )
        } catch DicomDataSetWriterError.invalidUID {
            // A dataset UID the File Meta cannot carry (a 64-digit hexadecimal SOP Instance UID, issue #3043) only
            // names this in-memory codec input: the File Meta takes placeholders and the dataset keeps its value.
            return try DicomDataSetWriter.part10Data(
                fromEncodedDataSet: Data(), transferSyntax: transferSyntax,
                mediaStorageSOPClassUID: defaultSOPClass, mediaStorageSOPInstanceUID: placeholderUID
            )
        }
    }
}

extension DicomDataSet {
    /// The data set without what no frame is decoded or described with, whatever it holds: private elements, those of
    /// the items of its sequences included, and the elements after Pixel Data. Everything else stays, because the
    /// metadata of a frame is read from many attributes. The items of the Per-Frame Functional Groups Sequence are
    /// left as they are, to be reduced with the frame that uses them.
    func reducedForDecoding() -> DicomDataSet {
        DicomDataSet(elements: elements.compactMap { element in
            guard !element.isPrivate, element.tag <= DicomTag.pixelData.rawValue else { return nil }
            guard element.tag != DicomTag.perFrameFunctionalGroupsSequence.rawValue,
                  case .sequence(let items) = element.value else { return element }
            return DicomDataElement(
                tag: element.tag, vr: element.vr,
                value: .sequence(items.map { DicomSequenceItem(dataSet: $0.dataSet.reducedForDecoding()) }),
                name: element.name, verbatimText: element.verbatimText,
                hasUndefinedLengthFragments: element.hasUndefinedLengthFragments)
        })
    }
}
