//
//  DicomTranscoder+DataSet.swift
//  DicomCore
//
//  The data set of a source as every transcoding route writes it to the destination syntax.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

extension DicomTranscoder {
    /// The data set of `decoder`, the elements after Pixel Data included, with what depends on the transfer syntax put
    /// in the form of `destination`. Every route writes this one, and a check of the result compares with it. The root
    /// Pixel Data and the attributes a codec changes are left to the route.
    ///
    /// Tables, overlays and the other binary values kept as raw bytes are put in the byte order of `destination`
    /// (issue #4387).
    ///
    /// An overlay in spare bits of Pixel Data is given as Overlay Data (60xx,3000) for a destination that takes the
    /// samples without them, or refuses it when it cannot be read out (issues #3849, #4491).
    ///
    /// A sequence whose items cannot be parsed keeps its bytes in the same syntax and refuses another (issue #4341).
    ///
    /// An image inside a Sequence Item whose Pixel Data is encapsulated has its fragments in the source's syntax. For
    /// another codec it is written decoded, as PS3.5 A.4 allows; an Icon Image Sequence (0088,0200), which is optional,
    /// is left out when its image cannot be decoded, and any other sequence refuses the conversion (issue #4367).
    ///
    /// Group Length (gggg,0000), which only the File Meta Information still has, is left out here and in the items: its
    /// value is the size of the group in the source's encoding (issue #4422).
    public static func dataSet(of decoder: DCMDecoder, for destination: DicomTransferSyntax) throws -> DicomDataSet {
        try extractingOverlaysOfDecodedFrames(
            in: converting(decoder.dataSetForWriting(), of: decoder, to: destination), of: decoder, to: destination)
    }

    /// `dataSet` with the overlays in the words of RLE or lossless JPEG frames, or in those of a fragment with native
    /// frame bytes, as Overlay Data: decoding these frames for another syntax keeps the stored bits only (issue #4491).
    /// The fragments written to a native destination take their whole words with them.
    static func extractingOverlaysOfDecodedFrames(in dataSet: DicomDataSet, of decoder: DCMDecoder,
                                                  to destination: DicomTransferSyntax) throws -> DicomDataSet {
        guard decoder.compressedImage, let source = DicomTransferSyntax(uid: decoder.info(for: .transferSyntaxUID)), source != destination,
              source == .rleLossless || DicomJPEGSwiftBackend.losslessTransferSyntaxes.contains(source.rawValue)
                || DicomNativeFrameFragmentCodec.handles(source) && destination.registryEntry.isEncapsulated else {
            return dataSet
        }
        return try decoder.extractingEmbeddedOverlays(in: dataSet)
    }

    /// `dataSet`, read from `decoder`, in the form of `destination`.
    static func converting(_ dataSet: DicomDataSet, of decoder: DCMDecoder, to destination: DicomTransferSyntax) throws -> DicomDataSet {
        let source = DicomTransferSyntax(uid: decoder.info(for: .transferSyntaxUID)) ?? .explicitVRLittleEndian
        var dataSet = DicomPart10PixelDataPreserver.describingPixelWords(of: decoder, in: dataSet)
        if source == destination {
            dataSet = try decoder.restoringUnreadableSequences(in: dataSet)
        } else if let unreadable = decoder.unreadableSequences.first {
            throw DicomPart10RewriteError.unreadableSequence(tag: unreadable.tag)
        }
        if source != destination, !rewrapAllowed(from: source, to: destination),
           source.registryEntry.isEncapsulated || destination.registryEntry.isEncapsulated {
            dataSet = try decodingNestedPixelData(in: dataSet, source: source)
        }
        if (source == .explicitVRBigEndian) != (destination == .explicitVRBigEndian) {
            dataSet = dataSet.swappingWordValueByteOrder()
        }
        if !decoder.compressedImage, destination.registryEntry.isEncapsulated {
            dataSet = try decoder.extractingEmbeddedOverlays(in: dataSet)
        }
        return removingGroupLengths(from: dataSet)
    }

    private static func removingGroupLengths(from dataSet: DicomDataSet) -> DicomDataSet {
        DicomDataSet(elements: dataSet.elements.compactMap { element -> DicomDataElement? in
            if element.element == 0 { return nil }
            guard case .sequence(let items) = element.value else { return element }
            return DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(items.map {
                DicomSequenceItem(dataSet: removingGroupLengths(from: $0.dataSet))
            }), name: element.name)
        })
    }

    private static func decodingNestedPixelData(in dataSet: DicomDataSet, source: DicomTransferSyntax) throws -> DicomDataSet {
        var result = dataSet
        for element in dataSet.elements {
            guard case .sequence(let items) = element.value, items.contains(where: { hasNestedFragments($0.dataSet) }) else { continue }
            do {
                let decoded = try items.map { item -> DicomSequenceItem in
                    var content = try decodingNestedPixelData(in: item.dataSet, source: source)
                    if item[.pixelData]?.hasUndefinedLengthFragments == true {
                        for native in try nativePixelElements(of: item.dataSet, in: element.tag, source: source) { content.set(native) }
                    }
                    return DicomSequenceItem(dataSet: content)
                }
                result.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(decoded), name: element.name))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard element.tag == DicomTag.iconImageSequence.rawValue else { throw error }
                result.remove(element.tag)
            }
        }
        return result
    }

    private static func hasNestedFragments(_ item: DicomDataSet) -> Bool {
        item[.pixelData]?.hasUndefinedLengthFragments == true || item.elements.contains { element in
            element.sequenceItems.contains { hasNestedFragments($0.dataSet) }
        }
    }

    /// The elements that replace the encapsulated Pixel Data of an item, and those that describe its samples, decoded through a file of its own.
    private static func nativePixelElements(of item: DicomDataSet, in sequence: Int,
                                            source: DicomTransferSyntax) throws -> [DicomDataElement] {
        do {
            guard source.registryEntry.isEncapsulated else {
                throw TranscodeError.unsupportedPixelShape(reason: "The file does not say how it is compressed.")
            }
            guard let fragments = item[.pixelData]?.value, (item.int(for: .rows) ?? 0) > 0, (item.int(for: .columns) ?? 0) > 0 else {
                throw TranscodeError.unsupportedPixelShape(reason: "The item has no Rows or Columns.")
            }
            var image = DicomDataSet(elements: item.elements.filter { $0.group == 0x0028 })
            image.set(DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI,
                                       value: .strings([DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID])))
            image.set(DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([DicomDataSetWriter.makeUID()])))
            image.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: fragments))
            let file = try DicomDataSetWriter.part10Data(from: image, options: DicomPart10WriterOptions(transferSyntax: source))
            let native = try DCMDecoder(data: DicomTranscoder().transcode(file, to: .explicitVRLittleEndian))
            let pixelData = try DicomPart10PixelDataPreserver.pixelDataElement(from: native)
            var bytes = pixelData.bytesValue ?? Data()
            if !bytes.count.isMultiple(of: 2) { bytes.append(0) }
            var elements = [DicomDataElement(tag: pixelData.tag, vr: pixelData.vr, value: .bytes(bytes))]
            // The decoded words have their own size and alignment (issue #4492).
            elements += [DicomTag.bitsAllocated, .highBit].compactMap { native.dataSet[$0] }
            if native.samplesPerPixel == 3 {
                elements.append(DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS,
                                                 value: .strings([native.photometricInterpretation])))
                elements.append(DicomDataElement(tag: DicomTag.planarConfiguration.rawValue, vr: .US, value: .unsignedIntegers([0])))
            }
            return elements
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscodeError.unsupportedPixelShape(
                reason: String(format: "The compressed image inside the sequence (%04X,%04X) cannot be decoded for another "
                    + "transfer syntax: ", sequence >> 16, sequence & 0xFFFF)
                    + ((error as? LocalizedError)?.errorDescription ?? "\(error)"))
        }
    }
}
