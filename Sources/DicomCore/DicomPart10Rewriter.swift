//
//  DicomPart10Rewriter.swift
//  DicomCore
//
//  Safely edits Part 10 metadata while preserving transfer syntax, UID identity, SOP Class, and
//  Pixel Data. Every result is reopened and validated before return.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

/// Safely edits Part 10 metadata while preserving transfer syntax, UID identity,
/// SOP Class, and Pixel Data. Every result is reopened and validated before return.
public struct DicomPart10Rewriter: Sendable {
    /// Creates a safe Part 10 metadata rewriter.
    public init() {}

    /// Inspects UID identity and reference values in a Part 10 file.
    public func inspectUIDs(contentsOf url: URL) throws -> DicomPart10UIDInspection {
        try inspectUIDs(in: DCMDecoder(contentsOf: url, requiresImage: false).dataSetForWriting())
    }

    /// Inspects UID identity and reference values in in-memory Part 10 bytes.
    public func inspectUIDs(_ data: Data) throws -> DicomPart10UIDInspection {
        try inspectUIDs(in: DCMDecoder(data: data, requiresImage: false).dataSetForWriting())
    }

    /// Inspects UID identity and reference values in a decoded dataset.
    public func inspectUIDs(in dataSet: DicomDataSet) -> DicomPart10UIDInspection {
        var allUIDValues = Set<String>()
        Self.collectUIDValues(in: dataSet, into: &allUIDValues)
        return DicomPart10UIDInspection(
            studyInstanceUID: dataSet.string(for: .studyInstanceUID),
            seriesInstanceUID: dataSet.string(for: .seriesInstanceUID),
            sopInstanceUID: dataSet.string(for: .sopInstanceUID),
            frameOfReferenceUIDs: Set(dataSet.element(for: .frameOfReferenceUID)?.stringValues ?? []),
            allUIDValues: allUIDValues
        )
    }

    /// Rewrites a Part 10 file, applying top-level elements and recursive exact UID replacements.
    public func rewrite(
        contentsOf url: URL,
        replacing elements: [DicomDataElement] = [],
        removing removedTags: Set<Int> = [],
        uidValueReplacements: [String: String] = [:]
    ) throws -> DicomPart10RewriteResult {
        try rewrite(
            decoder: DCMDecoder(contentsOf: url, requiresImage: false),
            replacing: elements,
            removing: removedTags,
            uidValueReplacements: uidValueReplacements
        )
    }

    /// Rewrites in-memory Part 10 bytes, applying top-level elements and recursive exact UID replacements.
    public func rewrite(
        _ data: Data,
        replacing elements: [DicomDataElement] = [],
        removing removedTags: Set<Int> = [],
        uidValueReplacements: [String: String] = [:]
    ) throws -> DicomPart10RewriteResult {
        try rewrite(
            decoder: DCMDecoder(data: data, requiresImage: false),
            replacing: elements,
            removing: removedTags,
            uidValueReplacements: uidValueReplacements
        )
    }

    /// Rewrites an already loaded decoder without parsing the source a second time. `textValueReplacements` gives every
    /// Unlimited Text (UT) value equal to a key the value of that key, inside sequences too.
    public func rewrite(
        decoder: DCMDecoder,
        replacing elements: [DicomDataElement] = [],
        removing removedTags: Set<Int> = [],
        uidValueReplacements: [String: String] = [:],
        textValueReplacements: [String: String] = [:]
    ) throws -> DicomPart10RewriteResult {
        for element in elements where Self.disallowedEditTags.contains(element.tag)
            || element.group == 0x0002 || element.element == 0 {
            throw DicomPart10RewriteError.disallowedElement(tag: element.tag)
        }
        for tag in removedTags where Self.disallowedEditTags.contains(tag) || Self.disallowedRemovalTags.contains(tag)
            || tag >> 16 == 0x0002 || tag & 0xFFFF == 0 {
            throw DicomPart10RewriteError.disallowedElement(tag: tag)
        }
        let sourceTransferSyntaxUID = decoder.info(for: .transferSyntaxUID)
        guard let transferSyntax = DicomTransferSyntax(uid: sourceTransferSyntaxUID) else {
            throw DicomPart10RewriteError.unsupportedTransferSyntax(sourceTransferSyntaxUID)
        }

        try decoder.requireWholeDataSet()
        let replacedTags = removedTags.union(elements.map(\.tag))
        // Its UIDs cannot be replaced; an edit elsewhere keeps its bytes.
        if uidValueReplacements.contains(where: { $0.key != $0.value }),
           let unreadable = decoder.unreadableSequences.first(where: { !replacedTags.contains($0.tag) }) {
            throw DicomPart10RewriteError.unreadableSequence(tag: unreadable.tag)
        }
        let source = try decoder.restoringUnreadableSequences(
            in: DicomPart10PixelDataPreserver.dataSet(from: decoder), except: replacedTags)
        let sourcePixelBytes = source.element(for: .pixelData)?.bytesValue
        var rewritten = Self.rewriteUIDs(
            in: source,
            replacements: uidValueReplacements,
            textReplacements: textValueReplacements
        )
        for element in elements {
            rewritten.set(element)
        }
        for tag in removedTags where !elements.contains(where: { $0.tag == tag }) {
            rewritten.remove(tag)
        }

        // An object without SOP Common, such as a DICOMDIR, keeps the identity its File Meta gives (issue #3438).
        func fileMeta(_ tag: Int) -> String? {
            let value = decoder.info(for: tag)
            return value.isEmpty ? nil : value
        }
        let mediaStorageSOPClassUID = rewritten.string(for: .sopClassUID) ?? fileMeta(0x0002_0002)
        let mediaStorageSOPInstanceUID = rewritten.string(for: .sopInstanceUID) ?? fileMeta(0x0002_0003)
        var options = DicomPart10WriterOptions(
            transferSyntax: transferSyntax,
            mediaStorageSOPClassUID: mediaStorageSOPClassUID,
            mediaStorageSOPInstanceUID: mediaStorageSOPInstanceUID
        )
        options.preamble = Self.preservedPreamble(of: decoder)
        options.additionalFileMetaElements = Self.preservedFileMetaElements(of: decoder)
        var fileData = try DicomDataSetWriter.part10Data(from: rewritten, options: options)
        if mediaStorageSOPClassUID == DicomDirectoryWriter.mediaStorageDirectoryStorageSOPClassUID {
            // The offsets of a DICOMDIR are byte positions: they follow the records to where the rewrite put them.
            fileData = try DicomDirectoryWriter.relinkingRecordOffsets(in: fileData, from: decoder.dicomDataSnapshot())
        }

        let reopened = try DCMDecoder(data: fileData, requiresImage: false)
        try Self.validate(
            original: decoder,
            source: source,
            intended: rewritten,
            mediaStorageSOPClassUID: mediaStorageSOPClassUID,
            mediaStorageSOPInstanceUID: mediaStorageSOPInstanceUID,
            reopened: reopened,
            sourceTransferSyntaxUID: sourceTransferSyntaxUID,
            sourcePixelBytes: sourcePixelBytes,
            edits: elements,
            removedTags: removedTags,
            uidValueReplacements: uidValueReplacements,
            textValueReplacements: textValueReplacements
        )
        return DicomPart10RewriteResult(
            fileData: fileData,
            dataSet: reopened.dataSet,
            transferSyntax: transferSyntax
        )
    }

    /// The preamble of the source, nil for the header of a TIFF file: its offsets are byte positions of the source,
    /// and the rewritten file is DICOM only (issue #4370).
    private static func preservedPreamble(of decoder: DCMDecoder) -> Data? {
        let preamble = Data(decoder.dicomDataSnapshot().prefix(128))
        let tiffHeaders: [[UInt8]] = [[0x49, 0x49, 0x2A, 0], [0x4D, 0x4D, 0, 0x2A], [0x49, 0x49, 0x2B, 0], [0x4D, 0x4D, 0, 0x2B]]
        return tiffHeaders.contains { preamble.starts(with: $0) } ? nil : preamble
    }

    /// The File Meta elements of the source that stay true of the rewritten file: the AEs that sent and received its
    /// content (0002,0017) and (0002,0018), and the private information (0002,0102) with its creator (0002,0100), one
    /// never without the other. Source Application Entity Title (0002,0016) names the AE that wrote or last updated
    /// the content (PS3.10 7.1), which the one of the source did not do here (issue #4370).
    private static func preservedFileMetaElements(of decoder: DCMDecoder) -> [DicomDataElement] {
        func text(_ tag: Int, _ vr: DicomVR) -> DicomDataElement? {
            let values = decoder.info(for: tag).dicomMultiValues
            guard !values.isEmpty, let bytes = decoder.valueBytes(for: tag) else { return nil }
            let value = DicomDataValue.strings(values)
            return DicomDataElement(tag: tag, vr: vr, value: value, verbatimText: DicomVerbatimText(bytes: bytes, value: value))
        }
        var elements = [text(0x0002_0017, .AE), text(0x0002_0018, .AE)].compactMap { $0 }
        if let creator = text(0x0002_0100, .UI), let information = decoder.valueBytes(for: 0x0002_0102), !information.isEmpty {
            elements += [creator, DicomDataElement(tag: 0x0002_0102, vr: .OB, value: .bytes(information))]
        }
        return elements
    }

    /// Identity elements a rewrite may replace but never drop.
    private static let disallowedRemovalTags: Set<Int> = [
        DicomTag.sopInstanceUID.rawValue,
        DicomTag.studyInstanceUID.rawValue,
        DicomTag.seriesInstanceUID.rawValue,
        DicomTag.transferSyntaxUID.rawValue
    ]

    private static let disallowedEditTags: Set<Int> = [
        DicomTag.sopClassUID.rawValue,
        DicomTag.rows.rawValue,
        DicomTag.columns.rawValue,
        DicomTag.bitsAllocated.rawValue,
        DicomTag.bitsStored.rawValue,
        DicomTag.highBit.rawValue,
        DicomTag.pixelRepresentation.rawValue,
        DicomTag.samplesPerPixel.rawValue,
        DicomTag.photometricInterpretation.rawValue,
        DicomTag.numberOfFrames.rawValue,
        DicomTag.pixelData.rawValue
    ]

    private static func rewriteUIDs(
        in dataSet: DicomDataSet,
        replacements: [String: String],
        textReplacements: [String: String]
    ) -> DicomDataSet {
        var result = DicomDataSet()
        for element in dataSet.elements {
            if element.group == 0x0002 || element.element == 0 {
                continue
            }
            if case .sequence(let items) = element.value {
                result.set(DicomDataElement(
                    tag: element.tag,
                    vr: element.vr,
                    value: .sequence(items.map {
                        DicomSequenceItem(dataSet: rewriteUIDs(
                            in: $0.dataSet, replacements: replacements, textReplacements: textReplacements
                        ))
                    }),
                    name: element.name
                ))
            } else if element.vr == .UI {
                result.set(DicomDataElement(
                    tag: element.tag,
                    vr: element.vr,
                    value: .strings(element.stringValues.map { replacements[$0] ?? $0 }),
                    name: element.name
                ))
            } else if element.vr == .UT, let text = element.stringValues.first, let replacement = textReplacements[text] {
                result.set(DicomDataElement(
                    tag: element.tag,
                    vr: element.vr,
                    value: .strings([replacement]),
                    name: element.name
                ))
            } else {
                result.set(element)
            }
        }
        return result
    }

    private static func validate(
        original: DCMDecoder,
        source: DicomDataSet,
        intended: DicomDataSet,
        mediaStorageSOPClassUID: String?,
        mediaStorageSOPInstanceUID: String?,
        reopened: DCMDecoder,
        sourceTransferSyntaxUID: String,
        sourcePixelBytes: Data?,
        edits: [DicomDataElement],
        removedTags: Set<Int>,
        uidValueReplacements: [String: String],
        textValueReplacements: [String: String]
    ) throws {
        var preservationFailures = [DicomPart10PreservationFailure]()
        let reopenedDataSet = try DicomPart10PixelDataPreserver.dataSet(from: reopened)
        if reopened.info(for: .transferSyntaxUID) != sourceTransferSyntaxUID {
            preservationFailures.append(.transferSyntax)
        }
        let editedTags = Set(edits.map(\.tag))
        if !editedTags.contains(DicomTag.sopClassUID.rawValue),
           reopenedDataSet.string(for: .sopClassUID) != source.string(for: .sopClassUID) {
            preservationFailures.append(.sopClassUID)
        }
        if let mediaStorageSOPClassUID, reopened.info(for: 0x0002_0002) != mediaStorageSOPClassUID {
            preservationFailures.append(.mediaStorageSOPClassUID)
        }
        if let mediaStorageSOPInstanceUID, reopened.info(for: 0x0002_0003) != mediaStorageSOPInstanceUID {
            preservationFailures.append(.mediaStorageSOPInstanceUID)
        }
        let reopenedPixels = reopenedDataSet.element(for: .pixelData)?.bytesValue
        if reopenedPixels != sourcePixelBytes {
            preservationFailures.append(.pixelData(
                beforeByteCount: sourcePixelBytes?.count,
                afterByteCount: reopenedPixels?.count
            ))
        }
        guard preservationFailures.isEmpty else {
            throw DicomPart10RewriteError.preservationFailed(preservationFailures)
        }

        guard uidValuesByPath(in: reopenedDataSet) == uidValuesByPath(in: intended) else {
            throw DicomPart10RewriteError.uidRoundTripFailed
        }
        let reopenedUIDValues = collectUIDValueSet(in: reopenedDataSet)
        let replacementUIDValues = Set(uidValueReplacements.values)
        for (original, replacement) in uidValueReplacements where
            replacement != original
            && !replacementUIDValues.contains(original)
            && reopenedUIDValues.contains(original) {
            throw DicomPart10RewriteError.replacedUIDRemains
        }
        for edit in edits {
            guard let actual = reopenedDataSet.element(for: edit.tag),
                  actual.vr == edit.vr, actual.value == edit.value else {
                throw DicomPart10RewriteError.editRoundTripFailed(tag: edit.tag)
            }
        }
        for tag in removedTags where !editedTags.contains(tag) && reopenedDataSet.contains(tag) {
            throw DicomPart10RewriteError.editRoundTripFailed(tag: tag)
        }

        let originalValues: DicomDataSet
        let reopenedValues: DicomDataSet
        do {
            originalValues = try original.sourceValues()
            reopenedValues = try reopened.sourceValues()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DicomPart10RewriteError.preservationFailed([.unreadableDataSet])
        }
        let comparison = DicomPart10ValueComparison(
            uidValueReplacements: uidValueReplacements,
            ignoresDirectoryOffsets: mediaStorageSOPClassUID == DicomDirectoryWriter.mediaStorageDirectoryStorageSOPClassUID,
            assumedSourceCharacterSet: original.assumedCharacterSet,
            textValueReplacements: textValueReplacements
        )
        var changedTags = editedTags.union(removedTags)
        // It describes the words the pixels were read as (issue #4516).
        if DicomPart10PixelDataPreserver.readsTwelveBitAllocationAsWords(original) { changedTags.insert(DicomTag.bitsAllocated.rawValue) }
        if let tag = comparison.firstChangedTag(from: originalValues, to: reopenedValues, ignoring: changedTags) {
            throw DicomPart10RewriteError.preservationFailed([.element(tag: tag)])
        }
    }

    private static func uidValuesByPath(in dataSet: DicomDataSet, path: String = "") -> [String: [String]] {
        var values = [String: [String]]()
        for element in dataSet.elements where element.group != 0x0002 {
            let elementPath = path + String(format: "/%08X", element.tag)
            if element.vr == .UI {
                values[elementPath] = element.stringValues
            }
            if case .sequence(let items) = element.value {
                for (index, item) in items.enumerated() {
                    values.merge(uidValuesByPath(in: item.dataSet, path: "\(elementPath)[\(index)]")) {
                        _, new in new
                    }
                }
            }
        }
        return values
    }

    private static func collectUIDValueSet(in dataSet: DicomDataSet) -> Set<String> {
        var values = Set<String>()
        collectUIDValues(in: dataSet, into: &values)
        return values
    }

    private static func collectUIDValues(in dataSet: DicomDataSet, into values: inout Set<String>) {
        for element in dataSet.elements {
            if element.vr == .UI {
                values.formUnion(element.stringValues)
            }
            if case .sequence(let items) = element.value {
                for item in items {
                    collectUIDValues(in: item.dataSet, into: &values)
                }
            }
        }
    }
}
