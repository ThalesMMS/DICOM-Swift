//
//  DicomPart10RewriterTests.swift
//  DicomCoreTests
//
//  Checks identity and native-pixel preservation across transfer-syntax rewrites and sliced input
//  buffers.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomPart10RewriterTests: XCTestCase {
    func test_metadataRewrite_preservesNativePixelBytesAndIdentityAcrossTransferSyntaxes() throws {
        let pixels = Data([1, 0, 2, 0, 3, 0, 4, 0])
        let sourceDataSet = Self.nativeDataSet(pixelBytes: pixels)
        let comment = "  linha 1\nRenée\\B"
        let commentTag = 0x0032_4000

        for transferSyntax in [
            DicomTransferSyntax.explicitVRLittleEndian,
            .implicitVRLittleEndian,
            .explicitVRBigEndian,
            .deflatedExplicitVRLittleEndian
        ] {
            let source = try Self.part10Data(from: sourceDataSet, transferSyntax: transferSyntax)
            let sourceDecoder = try DCMDecoder(data: source)
            let sourcePixelBytes = try XCTUnwrap(
                DicomPart10PixelDataPreserver.dataSet(from: sourceDecoder)
                    .element(for: .pixelData)?.bytesValue
            )

            let result = try DicomPart10Rewriter().rewrite(
                source,
                replacing: [DicomDataElement(tag: commentTag, vr: .LT, value: .strings([comment]))]
            )
            let reopened = try DCMDecoder(data: result.fileData)
            let reopenedPixelBytes = try XCTUnwrap(
                DicomPart10PixelDataPreserver.dataSet(from: reopened)
                    .element(for: .pixelData)?.bytesValue
            )

            XCTAssertEqual(result.transferSyntax, transferSyntax)
            XCTAssertEqual(reopened.info(for: .transferSyntaxUID), transferSyntax.rawValue)
            XCTAssertEqual(reopened.dataSet.string(for: .studyInstanceUID), "2.25.21120002")
            XCTAssertEqual(reopened.dataSet.string(for: .seriesInstanceUID), "2.25.21120003")
            XCTAssertEqual(reopened.dataSet.string(for: .sopInstanceUID), "2.25.21120001")
            XCTAssertEqual(reopened.dataSet.string(for: .sopClassUID), Self.sopClassUID)
            XCTAssertEqual(reopened.dataSet.element(for: commentTag)?.vr, .LT)
            XCTAssertEqual(reopened.dataSet.string(for: commentTag), comment)
            XCTAssertNil(reopened.dataSet.element(for: 0x0032_0000))
            XCTAssertEqual(reopenedPixelBytes, sourcePixelBytes)
        }
    }

    func test_dataSliceInput_preservesNativePixelBytes() throws {
        let pixels = Data([1, 0, 2, 0, 3, 0, 4, 0])
        let source = try Self.part10Data(
            from: Self.nativeDataSet(pixelBytes: pixels),
            transferSyntax: .explicitVRLittleEndian
        )
        var storage = Data([0xFF])
        storage.append(source)
        let slicedSource = storage.dropFirst()
        XCTAssertGreaterThan(slicedSource.startIndex, 0)

        let result = try DicomPart10Rewriter().rewrite(
            slicedSource,
            replacing: [DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["SLICE"]))]
        )
        let reopened = try DCMDecoder(data: result.fileData)

        XCTAssertEqual(reopened.dataSet.string(for: .patientID), "SLICE")
        XCTAssertEqual(
            try DicomPart10PixelDataPreserver.dataSet(from: reopened).element(for: .pixelData)?.bytesValue,
            pixels
        )
    }

    func test_UIDRewrite_replacesOnlyMappedValuesRecursivelyAndPreservesFileMeta() throws {
        let oldSOPUID = "2.25.21120001"
        let newSOPUID = "2.25.21129991"
        let externalUID = "2.25.21129992"
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(
            tag: 0x0008_1140,
            vr: .SQ,
            value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(
                    tag: DicomTag.referencedSOPInstanceUID.rawValue,
                    vr: .UI,
                    value: .strings([oldSOPUID, externalUID, oldSOPUID])
                )
            ]))])
        ))
        let source = try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: Self.sopClassUID,
                mediaStorageSOPInstanceUID: oldSOPUID,
                implementationClassUID: "2.25.2112000099",
                implementationVersionName: "PART10_TEST_1"
            )
        )

        let result = try DicomPart10Rewriter().rewrite(
            source,
            uidValueReplacements: [oldSOPUID: newSOPUID]
        )
        let reopened = try DCMDecoder(data: result.fileData)
        let nestedUIDs = try XCTUnwrap(
            reopened.dataSet.sequenceItems(for: 0x0008_1140).first?.dataSet
                .element(for: .referencedSOPInstanceUID)?.stringValues
        )

        XCTAssertEqual(reopened.dataSet.string(for: .sopInstanceUID), newSOPUID)
        XCTAssertEqual(nestedUIDs, [newSOPUID, externalUID, newSOPUID])
        XCTAssertEqual(reopened.dataSet.string(for: 0x0062_0021), "2.25.21120004")
        XCTAssertEqual(reopened.info(for: .sopClassUID), Self.sopClassUID)
        // PS3.10 7.1: the Implementation Class UID names the implementation that wrote this file (issue #3437).
        XCTAssertEqual(reopened.info(for: 0x0002_0012), DicomDataSetWriter.fileMetaImplementation.classUID)
        XCTAssertEqual(reopened.info(for: 0x0002_0013), DicomDataSetWriter.fileMetaImplementation.versionName)
    }

    // MARK: - File Meta Information of the source (IsiX issue #4370)

    /// A file whose header says more than the writer does: AE titles, private information and a preamble.
    private static func fileWithSourceFileMeta(preamble: Data) throws -> Data {
        var options = DicomPart10WriterOptions(mediaStorageSOPClassUID: sopClassUID,
                                               mediaStorageSOPInstanceUID: "2.25.21120001",
                                               implementationClassUID: "2.25.4370000099",
                                               implementationVersionName: "SOURCE_1")
        options.preamble = preamble
        options.additionalFileMetaElements = [
            DicomDataElement(tag: 0x0002_0016, vr: .AE, value: .strings(["WRITER"])),
            DicomDataElement(tag: 0x0002_0017, vr: .AE, value: .strings(["SENDER"])),
            DicomDataElement(tag: 0x0002_0018, vr: .AE, value: .strings(["RECEIVER"])),
            DicomDataElement(tag: 0x0002_0100, vr: .UI, value: .strings(["2.25.4370"])),
            DicomDataElement(tag: 0x0002_0102, vr: .OB, value: .bytes(privateInformation))
        ]
        return try DicomDataSetWriter.part10Data(from: nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])), options: options)
    }

    private static let privateInformation = Data([1, 0, 0xFE, 0xFF, 5, 6])

    func test_rewrites_keepThePrivateInformationAndTheNetworkAETitlesOfTheHeader() throws {
        let preamble = Data((0..<128).map { UInt8($0) })
        let source = try Self.fileWithSourceFileMeta(preamble: preamble)
        XCTAssertEqual(source.prefix(128), preamble)
        let outputs = [
            try DicomPart10Rewriter().rewrite(source, replacing: [
                DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["AFTER"]))
            ]).fileData,
            try DicomPart10Rewriter().rewrite(source, uidValueReplacements: ["2.25.21120001": "2.25.43700001"]).fileData
        ]
        for output in outputs {
            let decoder = try DCMDecoder(data: output)
            XCTAssertEqual(output.prefix(128), preamble)
            XCTAssertEqual(decoder.info(for: 0x0002_0100), "2.25.4370")
            XCTAssertEqual(decoder.valueBytes(for: 0x0002_0102), Self.privateInformation)
            XCTAssertEqual(decoder.info(for: 0x0002_0017), "SENDER")
            XCTAssertEqual(decoder.info(for: 0x0002_0018), "RECEIVER")
            XCTAssertEqual(decoder.info(for: 0x0002_0016), "", "The source's writer did not write this file")
            XCTAssertEqual(decoder.info(for: 0x0002_0012), DicomDataSetWriter.fileMetaImplementation.classUID)
            XCTAssertEqual(decoder.info(for: 0x0002_0013), DicomDataSetWriter.fileMetaImplementation.versionName)
        }
    }

    func test_rewrite_dropsATIFFPreambleAndPrivateInformationWithoutItsCreator() throws {
        let headers: [[UInt8]] = [[0x49, 0x49, 0x2A, 0], [0x4D, 0x4D, 0, 0x2A], [0x49, 0x49, 0x2B, 0], [0x4D, 0x4D, 0, 0x2B]]
        for header in headers {
            let source = try Self.fileWithSourceFileMeta(preamble: Data(header) + Data(repeating: 9, count: 124))
            XCTAssertEqual(try DicomPart10Rewriter().rewrite(source).fileData.prefix(128), Data(count: 128))
        }

        var options = DicomPart10WriterOptions(mediaStorageSOPClassUID: Self.sopClassUID)
        options.additionalFileMetaElements = [DicomDataElement(tag: 0x0002_0102, vr: .OB, value: .bytes(Self.privateInformation))]
        let source = try DicomDataSetWriter.part10Data(from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
                                                       options: options)
        let rewritten = try DCMDecoder(data: DicomPart10Rewriter().rewrite(source).fileData)
        XCTAssertNil(rewritten.valueBytes(for: 0x0002_0102))
    }

    func test_UIDRewrite_acceptsIdentityMappingsAndUIDSwaps() throws {
        let sopUID = "2.25.21120001"
        let studyUID = "2.25.21120002"
        let seriesUID = "2.25.21120003"
        let source = try Self.part10Data(
            from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
            transferSyntax: .explicitVRLittleEndian
        )

        let result = try DicomPart10Rewriter().rewrite(
            source,
            uidValueReplacements: [
                sopUID: studyUID,
                studyUID: sopUID,
                seriesUID: seriesUID
            ]
        )

        XCTAssertEqual(result.dataSet.string(for: .sopInstanceUID), studyUID)
        XCTAssertEqual(result.dataSet.string(for: .studyInstanceUID), sopUID)
        XCTAssertEqual(result.dataSet.string(for: .seriesInstanceUID), seriesUID)
    }

    /// A text that names objects by UID, as base64 in a structured report, changes with them; the others stay.
    func test_textValueReplacements_reachSequencesAndLeaveOtherTexts() throws {
        let textValue = 0x0040_A160
        func item(_ text: String) -> DicomSequenceItem {
            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: textValue, vr: .UT, value: .strings([text]))
            ]))
        }
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(tag: 0x0040_A730, vr: .SQ, value: .sequence([item("b2xkIFVJRA=="), item("Finding")])))
        let source = try Self.part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)

        let result = try DicomPart10Rewriter().rewrite(
            decoder: DCMDecoder(data: source, requiresImage: false),
            uidValueReplacements: ["2.25.21120001": "2.25.46520001"],
            textValueReplacements: ["b2xkIFVJRA==": "bmV3ZXIgVUlE"]
        )

        let reopened = try DCMDecoder(data: result.fileData)
        XCTAssertEqual(reopened.dataSet.string(for: .sopInstanceUID), "2.25.46520001")
        XCTAssertEqual(
            reopened.dataSet.sequenceItems(for: 0x0040_A730).map { $0.dataSet.string(for: textValue) },
            ["bmV3ZXIgVUlE", "Finding"]
        )
    }

    func test_metadataRewrite_preservesEntireUndefinedLengthPixelValueRegion() throws {
        let source = try EncapsulatedFixtureFactory.makeFile(
            transferSyntax: .jpegLosslessFirstOrder,
            fragments: [Data([1, 2, 3, 4]), Data([5, 6]), Data([7, 8, 9, 10])],
            declaredFrames: 2,
            extendedOffsetTableFrameStartFragmentIndexes: [0, 2]
        )
        let sourceDecoder = try DCMDecoder(data: source)
        let sourceRegion = try XCTUnwrap(
            DicomPart10PixelDataPreserver.rawEncapsulatedPixelDataRegion(from: sourceDecoder)
        )

        let result = try DicomPart10Rewriter().rewrite(
            source,
            replacing: [DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO,
                                         value: .strings(["REWRITTEN"]))]
        )
        let reopened = try DCMDecoder(data: result.fileData)
        let rewrittenRegion = try XCTUnwrap(
            DicomPart10PixelDataPreserver.rawEncapsulatedPixelDataRegion(from: reopened)
        )

        XCTAssertEqual(reopened.info(for: .transferSyntaxUID), DicomTransferSyntax.jpegLosslessFirstOrder.rawValue)
        XCTAssertEqual(rewrittenRegion, sourceRegion)
    }

    /// Issue #4367: the compressed image of an icon, or of a private sequence, is written back byte for byte.
    func test_rewrites_keepTheEncapsulatedPixelDataOfASequenceItem() throws {
        let fragments = DicomInstanceSplitter.encapsulate(Data([0xFF, 0xD8, 1, 2, 3, 4, 0xFF, 0xD9]))
        let image = DicomDataElement(tag: 0x0088_0200, vr: .SQ, value: .sequence([
            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([1])),
                DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([2])),
                DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(fragments),
                                 hasUndefinedLengthFragments: true)
            ]))
        ]))
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .jpegLosslessFirstOrder, fragments: [Data([1, 2, 3, 4])], declaredFrames: 1)
        dataSet.set(image)
        dataSet.set(DicomDataElement(tag: 0x0009_0010, vr: .LO, value: .strings(["ISIS TEST"])))
        dataSet.set(DicomDataElement(tag: 0x0009_1001, vr: .SQ, value: image.value))
        let source = try Self.part10Data(from: dataSet, transferSyntax: .jpegLosslessFirstOrder)

        let edited = try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["REWRITTEN"]))
        ])
        let sopInstanceUID = try XCTUnwrap(dataSet.string(for: .sopInstanceUID))
        let renamed = try DicomPart10Rewriter().rewrite(source, uidValueReplacements: [sopInstanceUID: "2.25.43670001"])

        for file in [edited.fileData, renamed.fileData] {
            let reopened = try DCMDecoder(data: file).dataSet
            for tag in [0x0088_0200, 0x0009_1001] {
                XCTAssertEqual(reopened[tag]?.sequenceItems.first?.dataSet[.pixelData]?.value, .bytes(fragments),
                               String(format: "%08X", tag))
            }
        }
    }

    /// Issue #4341: a sequence with an item longer than what is left of it keeps its bytes in an edit elsewhere, and
    /// refuses the replacement of the UIDs it may hold.
    func test_rewriteOfAFileWithADamagedSequence_keepsItsBytesAndRefusesNewUIDs() throws {
        let edit = DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian, .explicitVRBigEndian] {
            let whole = try Self.part10Data(from: Self.nativeDataSetWithReference(), transferSyntax: transferSyntax)
            let source = try Self.damagingFirstItem(of: whole, bigEndian: transferSyntax == .explicitVRBigEndian)
            let start = try XCTUnwrap(Self.firstItemOffset(in: source, bigEndian: transferSyntax == .explicitVRBigEndian))
            // Tag and header of the sequence, and its only item: a UI value of 14 bytes.
            let headerLength = transferSyntax == .implicitVRLittleEndian ? 8 : 12
            let sequence = Data(source[(start - headerLength)..<(start + 8 + 8 + 14)])
            XCTAssertEqual(try DCMDecoder(data: source).unreadableSequences.map(\.tag), [0x0008_1140])
            XCTAssertThrowsError(try DCMDecoder(data: source).characterSets(validForTextAmong: [.defaultCharacterSet]))

            let edited = try DicomPart10Rewriter().rewrite(source, replacing: [edit]).fileData
            XCTAssertNotNil(edited.range(of: sequence), "\(transferSyntax)")
            XCTAssertEqual(try DCMDecoder(data: edited).dataSet.string(for: 0x0032_4000), "comment")
            XCTAssertEqual(try DCMDecoder(data: edited).unreadableSequences.map(\.tag), [0x0008_1140])

            let sopInstanceUID = try XCTUnwrap(DCMDecoder(data: source).dataSet.string(for: .sopInstanceUID))
            XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source, uidValueReplacements: [sopInstanceUID: "2.25.43410009"])) {
                XCTAssertEqual($0 as? DicomPart10RewriteError, .unreadableSequence(tag: 0x0008_1140))
                XCTAssertTrue(($0 as? DicomPart10RewriteError)?.errorDescription?.contains("(0008,1140)") == true)
            }
            // The edit that removes it is allowed.
            let removed = try DicomPart10Rewriter().rewrite(source, removing: [0x0008_1140],
                                                            uidValueReplacements: [sopInstanceUID: "2.25.43410009"])
            XCTAssertFalse(removed.dataSet.contains(0x0008_1140))
        }
    }

    /// A sequence only renamed to UN, with its items in the Explicit VR of the file, is not an unreadable one.
    func test_rewriteOfASequenceRenamedToUN_keepsItsItemsAndReplacesItsUIDs() throws {
        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .explicitVRBigEndian] {
            let renamed = try Self.nativeDataSetWithReference()
                .givingSequencesAsUN([0x0008_1140], undefinedLength: false, itemSyntax: transferSyntax)
            let source = try Self.part10Data(from: renamed, transferSyntax: transferSyntax)

            let result = try DicomPart10Rewriter().rewrite(source, uidValueReplacements: ["2.25.434100011": "2.25.434100012"])
            XCTAssertEqual(result.dataSet[0x0008_1140]?.sequenceItems.first?[.referencedSOPInstanceUID]?.stringValue,
                           "2.25.434100012", "\(transferSyntax)")
        }
    }

    func test_rewriteOfAnEmptySequence_writesItEmpty() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(tag: 0x0008_1140, vr: .SQ, value: .sequence([])))
        let source = try Self.part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)
        let sopInstanceUID = try XCTUnwrap(dataSet.string(for: .sopInstanceUID))

        let result = try DicomPart10Rewriter().rewrite(source, uidValueReplacements: [sopInstanceUID: "2.25.43410009"])
        XCTAssertEqual(result.dataSet[0x0008_1140]?.value, .sequence([]))
    }

    /// A native image with a Referenced Image Sequence (0008,1140) of one item.
    static func nativeDataSetWithReference() -> DicomDataSet {
        var dataSet = nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(tag: 0x0008_1140, vr: .SQ, value: .sequence([
            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.referencedSOPInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.434100011"]))
            ]))
        ])))
        return dataSet
    }

    private static func firstItemOffset(in file: Data, bigEndian: Bool) -> Int? {
        file.range(of: bigEndian ? Data([0xFF, 0xFE, 0xE0, 0x00]) : Data([0xFE, 0xFF, 0x00, 0xE0]))?.lowerBound
    }

    /// `file` with the first sequence item in it declaring 100 bytes more than it has. The length of its sequence stays.
    static func damagingFirstItem(of file: Data, bigEndian: Bool = false) throws -> Data {
        var file = file
        let start = try XCTUnwrap(firstItemOffset(in: file, bigEndian: bigEndian))
        file[start + (bigEndian ? 7 : 4)] += 100
        return file
    }

    func test_metadataRewrite_rejectsMissingEncapsulatedSequenceDelimiter() throws {
        var source = try EncapsulatedFixtureFactory.makeFile(
            transferSyntax: .jpegLosslessFirstOrder,
            fragments: [Data([1, 2, 3, 4])],
            declaredFrames: 1
        )
        let decoder = try DCMDecoder(data: source)
        let region = try XCTUnwrap(
            DicomPart10PixelDataPreserver.rawEncapsulatedPixelDataRegion(from: decoder)
        )
        let delimiterOffset = decoder.offset + region.count - 8
        source[delimiterOffset] = 0

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source)) { error in
            XCTAssertEqual(error as? DicomPart10RewriteError, .pixelDataUnavailable)
        }
    }

    func test_metadataRewrite_supportsObjectsWithoutPixelData() throws {
        let source = try DicomEncapsulatedDocumentBuilder.part10Data(
            documentData: Data("%PDF-1.4\n".utf8),
            options: DicomEncapsulatedDocumentBuildOptions(
                kind: .pdf,
                sopInstanceUID: "2.25.21120001",
                studyInstanceUID: "2.25.21120002",
                seriesInstanceUID: "2.25.21120003",
                patientID: "BEFORE"
            )
        )

        let result = try DicomPart10Rewriter().rewrite(
            source,
            replacing: [DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO,
                                         value: .strings(["AFTER"]))]
        )

        XCTAssertEqual(result.dataSet.string(for: .patientID), "AFTER")
        XCTAssertNil(result.dataSet.element(for: .pixelData))
    }

    /// Issue #3438: the rewriter, the editor and the de-identifier take a Part 10 object that is not an image and
    /// that the image load refuses, here a Color Palette.
    func test_rewriters_acceptAnObjectTheImageLoadRefuses() throws {
        let source = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.39.1"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34383"])),
            DicomDataElement(tag: 0x00700080, vr: .CS, value: .strings(["HOT_IRON"])),
            DicomDataElement(tag: 0x00700081, vr: .LO, value: .strings(["Before"]))
        ]))
        XCTAssertThrowsError(try DCMDecoder(data: source))
        let label = DicomDataElement(tag: 0x00700081, vr: .LO, value: .strings(["After"]))

        let rewritten = try DicomPart10Rewriter().rewrite(source, replacing: [label])
        XCTAssertEqual(rewritten.dataSet.string(for: 0x00700081), "After")
        XCTAssertEqual(rewritten.dataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.39.1")
        XCTAssertEqual(try DicomPart10Rewriter().inspectUIDs(source).sopInstanceUID, "2.25.34383")

        let edited = try DicomDataSetEditor.apply(DicomDataSetEdit(operations: [.set(DicomTagPath(0x00700081), label)]),
                                                  toPart10: source)
        XCTAssertEqual(edited.result.dataSet.string(for: 0x00700081), "After")

        let deidentified = try DicomAnonymizer().rewrite(source)
        XCTAssertEqual(deidentified.dataSet.string(for: 0x00700080), "HOT_IRON")
        XCTAssertNotEqual(deidentified.dataSet.string(for: .sopInstanceUID), "2.25.34383")
    }

    /// Issue #3438: a DICOMDIR is rewritten with the identity of its File Meta, and the offsets of its records
    /// follow them to where the edit moved them.
    func test_rewriters_keepTheRecordTreeOfADICOMDIR() throws {
        func record(_ type: String, _ keys: [DicomDataElement]) -> DicomDirectoryRecordNode {
            DicomDirectoryRecordNode(recordType: type, keys: keys)
        }
        var patient = record("PATIENT", [
            DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["Doe^Jane"])),
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["P1"]))
        ])
        var study = record("STUDY", [
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34384"])),
            DicomDataElement(tag: DicomTag.studyID.rawValue, vr: .SH, value: .strings(["S1"]))
        ])
        study.children = [record("SERIES", [
            DicomDataElement(tag: DicomTag.seriesInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34385"])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["CT"]))
        ])]
        patient.children = [study]
        let other = record("PATIENT", [
            DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["Roe^Richard"])),
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["P2"]))
        ])
        let source = try DicomDirectoryWriter.part10Data(from: DicomDirectoryRecordTree(fileSetID: "BEFORE", roots: [patient, other]),
                                                         mediaStorageSOPInstanceUID: "2.25.34386")
        XCTAssertThrowsError(try DCMDecoder(data: source))
        let sourceTree = try DicomDirectoryReader.readRecordTree(data: source)
        XCTAssertEqual(sourceTree.diagnostics, [])

        // A longer File-set ID moves every record.
        let rewritten = try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: 0x00041130, vr: .CS, value: .strings(["AFTER_THE_EDIT"]))
        ])
        XCTAssertNotEqual(rewritten.fileData.count, source.count)
        let tree = try DicomDirectoryReader.readRecordTree(data: rewritten.fileData)
        XCTAssertEqual(tree.diagnostics, [])
        XCTAssertEqual(tree.tree.fileSetID, "AFTER_THE_EDIT")
        XCTAssertEqual(tree.tree.roots, sourceTree.tree.roots)
        let reopened = try DCMDecoder(data: rewritten.fileData, requiresImage: false)
        XCTAssertEqual(reopened.info(for: 0x0002_0002), DicomDirectoryWriter.mediaStorageDirectoryStorageSOPClassUID)
        XCTAssertEqual(reopened.info(for: 0x0002_0003), "2.25.34386")

        let deidentified = try DicomAnonymizer().rewrite(source)
        let deidentifiedTree = try DicomDirectoryReader.readRecordTree(data: deidentified.fileData)
        XCTAssertEqual(deidentifiedTree.diagnostics, [])
        XCTAssertEqual(deidentifiedTree.tree.roots.map(\.recordType), ["PATIENT", "PATIENT"])
        XCTAssertEqual(deidentifiedTree.tree.roots.first?.children.first?.children.first?.recordType, "SERIES")
        XCTAssertNotEqual(deidentifiedTree.tree.roots.first?.string(for: DicomTag.patientName.rawValue), "Doe^Jane")
    }

    func test_metadataRewrite_rejectsUnsafeStructuralEdits() throws {
        let source = try Self.part10Data(
            from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
            transferSyntax: .explicitVRLittleEndian
        )

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(
            source,
            replacing: [DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([1]))]
        )) { error in
            XCTAssertEqual(
                error as? DicomPart10RewriteError,
                .disallowedElement(tag: DicomTag.rows.rawValue)
            )
        }
    }

    func test_metadataRewrite_rejectsUnknownTransferSyntaxWithoutFallback() throws {
        var source = try Self.part10Data(
            from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
            transferSyntax: .explicitVRLittleEndian
        )
        let known = Data(DicomTransferSyntax.explicitVRLittleEndian.rawValue.utf8)
        let unknownUID = "9.9.999999999999999"
        let unknown = Data(unknownUID.utf8)
        let range = try XCTUnwrap(source.range(of: known))
        source.replaceSubrange(range, with: unknown)

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source)) { error in
            XCTAssertEqual(error as? DicomPart10RewriteError, .unsupportedTransferSyntax(unknownUID))
        }
    }

    func test_metadataRewrite_rejectsValueChangedByPaddingNormalization() throws {
        let source = try Self.part10Data(
            from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
            transferSyntax: .explicitVRLittleEndian
        )
        let tag = 0x0032_4000

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(
            source,
            replacing: [DicomDataElement(tag: tag, vr: .LT, value: .strings(["A "]))]
        )) { error in
            XCTAssertEqual(error as? DicomPart10RewriteError, .editRoundTripFailed(tag: tag))
        }
    }

    // MARK: - Elements after Pixel Data (issue #4338)

    func test_metadataRewrite_keepsTheElementsAfterNativePixelData() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in Self.movieGroup { dataSet.set(element) }
        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian, .explicitVRBigEndian] {
            let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax)
            let before = try Self.trailingElements(of: source, transferSyntax: transferSyntax)
            XCTAssertEqual(before.map(\.tag), Self.movieGroup.map(\.tag), "\(transferSyntax)")

            let commented = try DicomPart10Rewriter().rewrite(source, replacing: [
                DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
            ])
            XCTAssertEqual(try Self.trailingElements(of: commented.fileData, transferSyntax: transferSyntax), before,
                           "\(transferSyntax)")

            // The new UIDs reach them too.
            let renamed = try DicomPart10Rewriter().rewrite(source, uidValueReplacements: ["2.25.21120001": "2.25.43380001"])
            let after = try Self.trailingElements(of: renamed.fileData, transferSyntax: transferSyntax)
            XCTAssertEqual(after.map(\.tag), before.map(\.tag), "\(transferSyntax)")
            XCTAssertEqual(after.last?.sequenceItems.first?[0x7FE1_1060]?.bytesValue, Data((0..<64).map { UInt8($0) }))
            XCTAssertEqual(after.last?.sequenceItems.first?[.referencedSOPInstanceUID]?.stringValue, "2.25.43380001")
        }
    }

    func test_metadataRewrite_keepsTheElementsAfterEncapsulatedPixelData() throws {
        let transferSyntax = DicomTransferSyntax.jpegLosslessFirstOrder
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: transferSyntax, fragments: [Data([1, 2, 3, 4]), Data([5, 6])], declaredFrames: 2)
        for element in Self.movieGroup { dataSet.set(element) }
        let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax)

        let result = try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["REWRITTEN"]))
        ])

        let before = try Self.trailingElements(of: source, transferSyntax: transferSyntax)
        XCTAssertEqual(before.map(\.tag), Self.movieGroup.map(\.tag))
        XCTAssertEqual(try Self.trailingElements(of: result.fileData, transferSyntax: transferSyntax), before)
    }

    func test_metadataRewrite_acceptsPaddingAfterTheLastElement() throws {
        var withMovieGroup = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in Self.movieGroup { withMovieGroup.set(element) }
        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
            for dataSet in [Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])), withMovieGroup] {
                let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax)
                for padding in [Data(count: 1), Data(count: 512), Data("end of file\n".utf8)] {
                    let result = try DicomPart10Rewriter().rewrite(source + padding, replacing: [
                        DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
                    ])
                    XCTAssertEqual(try Self.trailingElements(of: result.fileData, transferSyntax: transferSyntax),
                                   try Self.trailingElements(of: source, transferSyntax: transferSyntax))
                }
            }
        }
    }

    func test_metadataRewrite_refusesAnUnreadableElementAfterPixelData() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in Self.movieGroup { dataSet.set(element) }
        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
            let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax).dropLast(8)
            XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(Data(source)), "\(transferSyntax)") { error in
                XCTAssertEqual(error as? DicomPart10RewriteError, .elementAfterPixelDataUnreadable)
            }
        }
    }

    /// Number of Frames declares more than the one frame Pixel Data has: 3 frames end inside the elements that follow it
    /// and 3000 after the end of the file.
    func test_metadataRewrite_refusesFramesThatRunOverTheElementsAfterPixelData() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in Self.movieGroup { dataSet.set(element) }
        for frames in ["3", "3000"] {
            dataSet.set(DicomDataElement(tag: DicomTag.numberOfFrames.rawValue, vr: .IS, value: .strings([frames])))
            for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
                let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax)
                XCTAssertThrowsError(try DCMDecoder(data: source).elementsAfterPixelData(), "\(transferSyntax), \(frames)") { error in
                    XCTAssertEqual(error as? DicomPart10RewriteError, .elementAfterPixelDataUnreadable)
                }
                XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source), "\(transferSyntax), \(frames)")
                XCTAssertThrowsError(try DicomAnonymizer().rewrite(source), "\(transferSyntax), \(frames)")
            }
        }
    }

    func test_anonymizer_removesTheElementsAfterPixelData() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in Self.movieGroup { dataSet.set(element) }
        dataSet.set(DicomDataElement(tag: 0xFFFA_FFFA, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0400_0115, vr: .OB, value: .bytes(Data("CN=DOE JANE ".utf8)))
        ]))])))
        dataSet.set(DicomDataElement(tag: 0xFFFC_FFFC, vr: .OB, value: .bytes(Data("DOE^JANE".utf8))))
        let source = try Self.part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)
        XCTAssertEqual(try Self.trailingElements(of: source, transferSyntax: .explicitVRLittleEndian).count, 4)

        let result = try DicomAnonymizer().rewrite(source)

        XCTAssertEqual(try Self.trailingElements(of: result.fileData, transferSyntax: .explicitVRLittleEndian), [])
        XCTAssertNil(result.fileData.range(of: Data("DOE".utf8)))
    }

    // MARK: - Values the rewrite was not asked to change (issue #4364)

    func test_metadataRewrite_keepsPaletteTablesOfEveryVRAndSize() throws {
        func table(entries: Int, bytesPerEntry: Int, seed: Int) -> Data {
            Data((0..<(entries * bytesPerEntry)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) })
        }
        func paletteFile(entries: Int, bits: UInt, tags: [Int], transferSyntax: DicomTransferSyntax,
                         element: (Int, Data) -> DicomDataElement) throws -> (file: Data, tables: [Int: Data]) {
            var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
            dataSet.set(DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS, value: .strings(["PALETTE COLOR"])))
            var tables: [Int: Data] = [:]
            for (index, tag) in tags.enumerated() {
                dataSet.set(DicomDataElement(tag: 0x0028_1101 + index, vr: .US, value: .unsignedIntegers([UInt(entries % 65_536), 0, bits])))
                tables[tag] = table(entries: entries, bytesPerEntry: bits > 8 ? 2 : 1, seed: index)
                dataSet.set(element(tag, tables[tag]!))
            }
            return (try Self.part10Data(from: dataSet, transferSyntax: transferSyntax), tables)
        }
        let plain = [0x0028_1201, 0x0028_1202, 0x0028_1203], segmented = [0x0028_1221, 0x0028_1222, 0x0028_1223]
        func ow(_ tag: Int, _ bytes: Data) -> DicomDataElement { DicomDataElement(tag: tag, vr: .OW, value: .bytes(bytes)) }
        func un(_ tag: Int, _ bytes: Data) -> DicomDataElement { DicomDataElement(tag: tag, vr: .UN, value: .bytes(bytes)) }
        func us(_ tag: Int, _ bytes: Data) -> DicomDataElement {
            DicomDataElement(tag: tag, vr: .US, value: .unsignedIntegers(stride(from: 0, to: bytes.count, by: 2).map {
                UInt(bytes[$0]) | UInt(bytes[$0 + 1]) << 8
            }))
        }
        let cases: [(String, Int, DicomTransferSyntax, (Int, Data) -> DicomDataElement)] = [
            ("implicit", 256, .implicitVRLittleEndian, ow),
            ("implicit, 65,536 entries", 65_536, .implicitVRLittleEndian, ow),
            ("explicit OW", 256, .explicitVRLittleEndian, ow),
            ("explicit US", 256, .explicitVRLittleEndian, us),
            ("explicit UN", 256, .explicitVRLittleEndian, un),
            ("explicit UN, 65,536 entries", 65_536, .explicitVRLittleEndian, un)
        ]
        for tags in [plain, segmented] {
            for bits: UInt in [8, 16] {
                for (label, entries, transferSyntax, element) in cases {
                    let label = "\(label), \(bits) bits, \(String(tags[0], radix: 16))"
                    let (file, tables) = try paletteFile(entries: entries, bits: bits, tags: tags,
                                                         transferSyntax: transferSyntax, element: element)
                    let outputs = [
                        ("comment", try DicomPart10Rewriter().rewrite(file, replacing: [
                            DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
                        ]).fileData),
                        ("new UIDs", try DicomPart10Rewriter().rewrite(
                            file, uidValueReplacements: ["2.25.21120001": "2.25.43640001"]).fileData),
                        ("anonymized", try DicomAnonymizer().rewrite(file).fileData)
                    ]
                    for (operation, output) in outputs {
                        for (tag, bytes) in tables {
                            let element = try Self.header(of: tag, in: file) + bytes
                            XCTAssertNotNil(output.range(of: element), "\(label), \(operation)")
                        }
                    }
                }
            }
        }
    }

    /// Issue #4365: the private elements of a block keep their creator when it is longer than 44 bytes.
    func test_rewriteOfAnImplicitVRFile_keepsLongPrivateCreators() throws {
        let geCreator = "http://www.gemedicalsystems.com/it_solutions/rad_pacs/"
        let creators = [
            0x0011_0010: String(repeating: "A", count: 44), 0x0013_0010: "Applicare/Centricity Radiology Web/Version 1.0",
            0x0015_0010: String(repeating: "Z", count: 64), 0x3115_0010: geCreator
        ]
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for (tag, creator) in creators { dataSet.set(DicomDataElement(tag: tag, vr: .LO, value: .strings([creator]))) }
        dataSet.set(DicomDataElement(tag: 0x3115_1003, vr: .CS, value: .strings(["YES"]))) // Pacs examnotes flag
        let source = try Self.part10Data(from: dataSet, transferSyntax: .implicitVRLittleEndian)

        let outputs: [(Data, DicomTransferSyntax)] = [
            (try DicomPart10Rewriter().rewrite(source, replacing: [
                DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
            ]).fileData, .implicitVRLittleEndian),
            (try DicomPart10Rewriter().rewrite(source, uidValueReplacements: ["2.25.21120001": "2.25.43650001"]).fileData,
             .implicitVRLittleEndian),
            (try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian), .explicitVRLittleEndian)
        ]
        for (output, transferSyntax) in outputs {
            let reread = try DicomDataSetParser.dataSet(from: output, startingAt: DicomPart10FileMetaParser.parse(output).dataSetOffset,
                                                        transferSyntax: transferSyntax)
            for (tag, creator) in creators { XCTAssertEqual(reread[tag]?.value, .strings([creator]), "\(transferSyntax)") }
            // Known by its creator again.
            XCTAssertEqual(reread[0x3115_1003]?.vr, .CS, "\(transferSyntax)")
            XCTAssertEqual(reread[0x3115_1003]?.value, .strings(["YES"]), "\(transferSyntax)")
        }
    }

    /// The encoded header (tag, VR when explicit, length) of the element `tag` in `file`.
    private static func header(of tag: Int, in file: Data) throws -> Data {
        let start = Data([UInt8(tag >> 16 & 0xFF), UInt8(tag >> 24 & 0xFF), UInt8(tag & 0xFF), UInt8(tag >> 8 & 0xFF)])
        let range = try XCTUnwrap(file.range(of: start))
        let vr = Data(file[range.upperBound..<(range.upperBound + 2)])
        let length = vr == Data("OW".utf8) || vr == Data("UN".utf8) ? 12 : 8
        return Data(file[range.lowerBound..<(range.lowerBound + length)])
    }

    func test_metadataRewrite_acceptsAnotherCharacterSetAndOddLengths() throws {
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS, value: .strings(["ISO_IR 100"])))
        dataSet.set(DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["Gon\u{E7}alves^Jos\u{E9}"])))
        dataSet.set(DicomDataElement(tag: 0x0008_1032, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0008_0104, vr: .LO, value: .strings(["T\u{F3}rax"]))
        ]))])))
        var source = try Self.part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)
        // A private value of three bytes, which the writer pads.
        source.append(contentsOf: [0xE1, 0x7F, 0x10, 0x00, 0x4C, 0x4F, 4, 0, 0x54, 0x45, 0x53, 0x54]) // LO "TEST"
        source.append(contentsOf: [0xE1, 0x7F, 0x01, 0x10, 0x4F, 0x42, 0, 0, 3, 0, 0, 0, 7, 8, 9]) // OB

        let result = try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS, value: .strings(["ISO_IR 192"]))
        ])

        XCTAssertEqual(result.dataSet.string(for: .patientName), "Gon\u{E7}alves^Jos\u{E9}")
        XCTAssertEqual(result.dataSet.sequenceItems(for: 0x0008_1032).first?[0x0008_0104]?.stringValue, "T\u{F3}rax")
        XCTAssertNotNil(result.fileData.range(of: Data("T\u{F3}rax".utf8)))
        XCTAssertEqual(try Self.trailingElements(of: result.fileData, transferSyntax: .explicitVRLittleEndian).last?.value,
                       .bytes(Data([7, 8, 9, 0])))
    }

    func test_metadataRewrite_keepsAValueWhoseVRIsUnknown() throws {
        let source = try Self.fileWithPatchedVR("XZ")

        let result = try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["AFTER"]))
        ])

        let element = try XCTUnwrap(result.dataSet[0x0009_1011])
        XCTAssertEqual(element.vr, .UN)
        XCTAssertEqual(element.value, .bytes(Data("ABCDEF".utf8)))
    }

    /// Issue #4366: a public text attribute and a Private Creator whose VR field names no known VR.
    func test_metadataRewrite_keepsTextWhoseVRIsUnknown() throws {
        let texts: [(tag: Int, vr: DicomVR, value: String)] = [
            (0x0008_0094, .SH, "555-0101"), (0x0010_1000, .LO, "OTHER ID"), (0x0009_0010, .LO, "SOME CREATOR")
        ]
        for code in ["??", "XZ"] {
            var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
            for text in texts { dataSet.set(DicomDataElement(tag: text.tag, vr: text.vr, value: .strings([text.value]))) }
            var source = try Self.part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)
            for text in texts {
                let tag = Data([UInt8(text.tag >> 16 & 0xFF), UInt8(text.tag >> 24 & 0xFF), UInt8(text.tag & 0xFF), UInt8(text.tag >> 8 & 0xFF)])
                let header = try XCTUnwrap(source.range(of: tag + Data(text.vr.code.utf8)))
                source.replaceSubrange((header.upperBound - 2)..<header.upperBound, with: Data(code.utf8))
            }

            let result = try DicomPart10Rewriter().rewrite(source, replacing: [
                DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["AFTER"]))
            ])

            let read = try DCMDecoder(data: source).dataSet
            for text in texts {
                for element in [read[text.tag], result.dataSet[text.tag]] {
                    XCTAssertEqual(element?.vr, text.vr, code)
                    XCTAssertEqual(element?.value, .strings([text.value]), code)
                }
            }
        }
    }

    /// Issue #4573: a Private Creator is in the default repertoire, and one that is not keeps its bytes.
    func test_rewriters_keepTheBytesOfAPrivateCreatorOutsideTheDefaultRepertoire() throws {
        let creator = Data("KLINIK K".utf8) + Data([0xD6]) + Data("LN".utf8)
        let text = DicomDataValue.strings(["KLINIK K\u{D6}LN"])
        let block = [
            DicomDataElement(tag: 0x0029_0010, vr: .LO, value: text, verbatimText: DicomVerbatimText(bytes: creator, value: text)),
            DicomDataElement(tag: 0x0029_1001, vr: .LO, value: .strings(["kept"]))
        ]
        var dataSet = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        for element in block { dataSet.set(element) }
        dataSet.set(DicomDataElement(tag: 0x0008_1140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: block))])))
        let written = creator + Data([0x20])

        for transferSyntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
            let source = try Self.part10Data(from: dataSet, transferSyntax: transferSyntax)
            let outputs = [
                try DicomPart10Rewriter().rewrite(source, replacing: [
                    DicomDataElement(tag: 0x0032_4000, vr: .LT, value: .strings(["comment"]))
                ]).fileData,
                try DicomPart10Rewriter().rewrite(source, uidValueReplacements: ["2.25.21120001": "2.25.45730001"]).fileData,
                try DicomAnonymizer(policy: DicomRewritePolicy(actions: [:], removePrivateTags: false)).rewrite(source).fileData
            ]
            for output in outputs {
                let first = try XCTUnwrap(output.range(of: written))
                XCTAssertNotNil(output.range(of: written, in: first.upperBound..<output.endIndex), "\(transferSyntax)")
            }
        }
    }

    func test_metadataRewrite_refusesToLoseAValueItWasNotAskedToChange() throws {
        // Six bytes are no whole number of 32-bit floats: the decoded data set has no value to write.
        let source = try Self.fileWithPatchedVR("FL")

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source, replacing: [
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["AFTER"]))
        ])) { error in
            XCTAssertEqual(error as? DicomPart10RewriteError, .preservationFailed([.element(tag: 0x0009_1011)]))
        }
        // The same element is no obstacle when it is the one that is removed.
        XCTAssertNoThrow(try DicomPart10Rewriter().rewrite(source, removing: [0x0009_1011]))
    }

    // MARK: - Files read only in part (IsiX issue #4368)

    /// A byte damaged before Pixel Data ends the header parse: writing back what was read would lose the image.
    func test_rewriters_refuseAFileWhoseParseStoppedBeforePixelData() throws {
        let intact = try Self.part10Data(from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
                                         transferSyntax: .explicitVRLittleEndian)
        let header = try XCTUnwrap(intact.range(of: Data([0x28, 0, 0x04, 0]) + Data("CS".utf8)))
        var damaged = intact
        damaged[header.upperBound - 1] = UInt8(ascii: "?")
        XCTAssertFalse(try DCMDecoder(data: damaged, requiresImage: false).readsWholeDataSet)

        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(damaged, uidValueReplacements: ["2.25.1": "2.25.2"])) {
            XCTAssertEqual($0 as? DicomPart10RewriteError, .dataSetNotReadWhole)
        }
        for policy in [DicomRewritePolicy.defaultAnonymization, DicomRewritePolicy(actions: [:], removePrivateTags: false)] {
            XCTAssertThrowsError(try DicomAnonymizer(policy: policy).rewrite(damaged)) {
                XCTAssertEqual($0 as? DicomPart10RewriteError, .dataSetNotReadWhole)
            }
            XCTAssertNoThrow(try DicomAnonymizer(policy: policy).rewrite(intact))
        }
    }

    /// The tag of Pixel Data becomes a private one, which the policy removes, and nothing is left of the image.
    func test_anonymizer_refusesAnImageWhosePixelDataHasAnotherTag() throws {
        var source = try Self.part10Data(from: Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0])),
                                         transferSyntax: .explicitVRLittleEndian)
        let header = try XCTUnwrap(source.range(of: Data([0xE0, 0x7F, 0x10, 0]) + Data("OW".utf8)))
        source[header.lowerBound] = 0xE1

        XCTAssertThrowsError(try DicomAnonymizer().rewrite(source)) {
            XCTAssertEqual($0 as? DicomPart10RewriteError, .pixelDataUnavailable)
        }
    }

    /// The image is there, and only the length of its value says more than the file has. The copy without identity
    /// takes the image; the rewrites that promise every other value unchanged refuse the file.
    func test_rewritersOfAnImageReadWithAnElementTooLong_keepItsPixelsOrRefuse() throws {
        let pixels = Data([1, 0, 2, 0, 3, 0, 4, 0])
        var source = try Self.part10Data(from: Self.nativeDataSet(pixelBytes: pixels), transferSyntax: .explicitVRLittleEndian)
        let header = try XCTUnwrap(source.range(of: Data([0xE0, 0x7F, 0x10, 0]) + Data("OW".utf8)))
        source[header.upperBound + 2] = 9
        XCTAssertFalse(try DCMDecoder(data: source).readsWholeDataSet)

        let copy = try DicomAnonymizer().rewrite(source)
        XCTAssertEqual(copy.dataSet[.pixelData]?.bytesValue, pixels)
        XCTAssertThrowsError(try DicomPart10Rewriter().rewrite(source))
    }

    func test_anonymizer_acceptsRawDataWithoutPixels() throws {
        let source = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.66"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.43681"])),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16]))
        ]))
        for file in [source, source + Data(count: 6)] {
            XCTAssertEqual(try DicomAnonymizer().rewrite(file).dataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.1.1.66")
        }
    }

    /// A file whose private element (0009,1011) holds "ABCDEF" under the VR code `vr`, which has a 16-bit length.
    private static func fileWithPatchedVR(_ vr: String) throws -> Data {
        var dataSet = nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        dataSet.set(DicomDataElement(tag: 0x0009_0010, vr: .LO, value: .strings(["UNREGISTERED CREATOR"])))
        dataSet.set(DicomDataElement(tag: 0x0009_1011, vr: .LT, value: .strings(["ABCDEF"])))
        var file = try part10Data(from: dataSet, transferSyntax: .explicitVRLittleEndian)
        let header = try XCTUnwrap(file.range(of: Data([0x09, 0x00, 0x11, 0x10]) + Data("LT".utf8)))
        file.replaceSubrange((header.upperBound - 2)..<header.upperBound, with: Data(vr.utf8))
        return file
    }

    /// Private elements such as those an ultrasound system writes after Pixel Data.
    private static let movieGroup: [DicomDataElement] = [
        DicomDataElement(tag: 0x7FE1_0010, vr: .LO, value: .strings(["GEMS_Ultrasound_MovieGroup_001"])),
        DicomDataElement(tag: 0x7FE1_1001, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.referencedSOPInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.21120001"])),
            DicomDataElement(tag: 0x7FE1_0010, vr: .LO, value: .strings(["GEMS_Ultrasound_MovieGroup_001"])),
            DicomDataElement(tag: 0x7FE1_1052, vr: .FD, value: .floats([1.5, -2])),
            DicomDataElement(tag: 0x7FE1_1060, vr: .OB, value: .bytes(Data((0..<64).map { UInt8($0) })))
        ]))]))
    ]

    /// IsiX issue #4122: ISO 8859-5 bytes in a file that declares Latin-1, at the root and in an item.
    func test_rewrite_ofAFileReadInAnotherSet_keepsTheBytesOfItsText() throws {
        let bytes = Data([0xB8, 0xB2, 0xB0, 0xBD, 0xBE, 0xB2]) // ИВАНОВ
        func name(_ tag: Int, _ vr: DicomVR) -> DicomDataElement {
            let value = DicomDataValue.strings(["ИВАНОВ"])
            return DicomDataElement(tag: tag, vr: vr, value: value, verbatimText: DicomVerbatimText(bytes: bytes, value: value))
        }
        var source = Self.nativeDataSet(pixelBytes: Data([1, 0, 2, 0, 3, 0, 4, 0]))
        source.set(DicomDataElement(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS, value: .strings(["ISO_IR 100"])))
        source.set(name(0x0010_0010, .PN))
        source.set(DicomDataElement(tag: 0x0040_0275, vr: .SQ, value: .sequence([
            DicomSequenceItem(dataSet: DicomDataSet(elements: [name(0x0032_1060, .LO)]))
        ])))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dcm")
        try Self.part10Data(from: source, transferSyntax: .explicitVRLittleEndian).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try DCMDecoder(contentsOf: url).dataSet.string(for: 0x0010_0010), "¸²°½¾²")

        let cyrillic = DicomSpecificCharacterSet("ISO_IR 144")
        let decoder = try DCMDecoder(contentsOf: url, requiresImage: true, readingTextIn: cyrillic)
        XCTAssertEqual(decoder.dataSet.string(for: 0x0010_0010), "ИВАНОВ")
        XCTAssertEqual(decoder.dataSet.sequenceItems(for: 0x0040_0275).first?.dataSet.string(for: 0x0032_1060), "ИВАНОВ")
        XCTAssertEqual(decoder.dataSet.string(for: .specificCharacterSet), "ISO_IR 100", "The declaration is the file's")
        let unicode = DicomSpecificCharacterSet("ISO_IR 192")
        XCTAssertEqual(try decoder.characterSets(validForTextAmong: [unicode, cyrillic]), [cyrillic])

        let rewritten = try DicomPart10Rewriter().rewrite(decoder: decoder, replacing: [
            DicomDataElement(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS, value: .strings(["ISO_IR 144"]))
        ])
        XCTAssertEqual(rewritten.dataSet.string(for: 0x0010_0010), "ИВАНОВ")
        XCTAssertNotNil(rewritten.fileData.range(of: bytes))
        XCTAssertTrue(try DCMDecoder(data: rewritten.fileData).textIsValid(in: cyrillic))
    }

    /// The elements after Pixel Data, read by the parser that does not stop there.
    private static func trailingElements(of file: Data, transferSyntax: DicomTransferSyntax) throws -> [DicomDataElement] {
        try DicomDataSetParser.dataSet(from: file, startingAt: DicomPart10FileMetaParser.parse(file).dataSetOffset,
                                       transferSyntax: transferSyntax)
            .elements.filter { $0.tag > DicomTag.pixelData.rawValue }
    }

    private static let sopClassUID = DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID

    private static func nativeDataSet(pixelBytes: Data) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([sopClassUID])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI,
                             value: .strings(["2.25.21120001"])),
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI,
                             value: .strings(["2.25.21120002"])),
            DicomDataElement(tag: DicomTag.seriesInstanceUID.rawValue, vr: .UI,
                             value: .strings(["2.25.21120003"])),
            DicomDataElement(tag: 0x0062_0021, vr: .UI, value: .strings(["2.25.21120004"])),
            DicomDataElement(tag: 0x0032_0000, vr: .UL, value: .unsignedIntegers([4])),
            DicomDataElement(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS,
                             value: .strings(["ISO_IR 192"])),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS,
                             value: .strings(["MONOCHROME2"])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16])),
            DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([16])),
            DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([15])),
            DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US,
                             value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(pixelBytes))
        ])
    }

    private static func part10Data(
        from dataSet: DicomDataSet,
        transferSyntax: DicomTransferSyntax
    ) throws -> Data {
        try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: transferSyntax,
                mediaStorageSOPClassUID: sopClassUID,
                mediaStorageSOPInstanceUID: dataSet.string(for: .sopInstanceUID)
            )
        )
    }
}
