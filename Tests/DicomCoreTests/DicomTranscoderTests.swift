//
//  DicomTranscoderTests.swift
//  DicomCoreTests
//
//  Executable transcoding routes (issue #1237): native-to-native rewrite, compressed pass-through,
//  compressed-to-native decompression with stored-value fidelity, the explicitly chosen JPEG-LS
//  lossless encoder route, and typed failures for every unsupported route before any output is
//  produced.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import CoreGraphics
import Foundation
import ImageIO
import XCTest
import DicomTestSupport
@testable import DicomCore

final class DicomTranscoderTests: XCTestCase {
    @MainActor
    func test_oddJPEGExtendedTable_roundTripsCanonicalAndLegacyLengths() async throws {
        var odd = try Self.makeBaselineJPEG()
        if odd.count.isMultiple(of: 2) {
            // A one-byte JPEG comment changes parity without changing image samples.
            odd.insert(contentsOf: [0xFF, 0xFE, 0, 3, 0x41], at: 2)
        }
        var even = odd
        even.insert(contentsOf: [0xFF, 0xFE, 0, 3, 0x42], at: 2)
        let frames = [odd, even]
        let encapsulation = try DicomTranscoder.encapsulate(fragments: frames, forceExtendedOffsets: true)
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .jpegBaseline, fragments: frames, declaredFrames: 2,
            rows: 2, columns: 2, bitsAllocated: 8, bitsStored: 8, highBit: 7,
            photometricInterpretation: "MONOCHROME2", pixelRepresentation: 0
        )
        DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: encapsulation)
        let reference = try Self.open(Self.makeJPEGBaselineFile())
        let referencePixels = try XCTUnwrap(reference.getPixels8())
        XCTAssertEqual(referencePixels.count, 4)
        for legacy in [false, true] {
            if legacy {
                var lengths = Data()
                for frame in frames {
                    let stored = UInt64(frame.count + frame.count % 2)
                    withUnsafeBytes(of: stored.littleEndian) { lengths.append(contentsOf: $0) }
                }
                dataSet.set(.init(tag: DicomTag.extendedOffsetTableLengths.rawValue, vr: .OV, value: .bytes(lengths)))
            }
            let part10 = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .jpegBaseline))
            let decoder = try Self.open(part10)
            let descriptor = try XCTUnwrap(decoder.encapsulatedPixelDataDescriptor)
            XCTAssertTrue(descriptor.diagnostics.isEmpty)
            XCTAssertEqual(descriptor.extendedOffsetTable?.lengths,
                           frames.map { UInt64($0.count + (legacy ? $0.count % 2 : 0)) })
            XCTAssertEqual(try XCTUnwrap(decoder.getPixels8()), referencePixels)
            let report = try DicomInstanceValidator.validate(part10)
            XCTAssertEqual(report[.structure], .passed)
            XCTAssertFalse(report.diagnostics.contains { $0.code == .pixelDataLengthMismatch })
            let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: part10))
            for index in frames.indices {
                let bytes = try await session.frameData(at: index)
                XCTAssertEqual(bytes, frames[index] + (legacy && index == 0 ? Data([0]) : Data()))
            }
            await session.close()
            if let folder = ProcessInfo.processInfo.environment["DICOM_EOT_WRITER_CORPUS_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try part10.write(to: directory.appendingPathComponent(legacy ? "legacy.dcm" : "canonical.dcm"))
                for index in frames.indices {
                    try frames[index].write(to: directory.appendingPathComponent("frame\(index).jpg"))
                }
            }
        }
    }

    func test_explicitLossForTheSameGeneralUID_recompressesAndReportsTheActualRoute() async throws {
        let environment = ["DICOM_J2KSWIFT_MODE": "preferred", "DICOM_JXLSWIFT_MODE": "experimental"]
        let native = try Self.makeNativeFile(storedValues: [-1000, -500, 0, 250])
        let engine = DicomCodecWorkflowEngine()
        for syntax in [DicomTransferSyntax.jpeg2000, .htj2k, .jpegXL] {
            let reversible = try await engine.transcode(native, to: syntax, environment: environment)
            let source = try Self.open(reversible.data)
            let result = try await engine.transcode(reversible.data, to: syntax,
                                                    intent: .irreversible(quality: 0.8), environment: environment)
            let output = try Self.open(result.data)
            XCTAssertEqual(result.report.transcodeRoute, "recompress", syntax.rawValue)
            XCTAssertEqual(output.info(for: .lossyImageCompression), "01", syntax.rawValue)
            XCTAssertNotEqual(output.info(for: .sopInstanceUID), source.info(for: .sopInstanceUID), syntax.rawValue)
        }
    }

    func test_lossyIntentForNativeOutput_isRejectedByPreflightAndExecution() async throws {
        let native = try Self.makeNativeFile(storedValues: [1, 2, 3, 4])
        let preflight = try DicomTranscoder().preflight(native, to: .explicitVRLittleEndian,
                                                       intent: .irreversible(quality: 0.8))
        XCTAssertFalse(preflight.canExecute)
        do {
            _ = try await DicomTranscoder().transcode(native, to: .explicitVRLittleEndian,
                                                      intent: .irreversible(quality: 0.8))
            XCTFail("Native output cannot fulfill lossy intent")
        } catch is DicomTranscoder.TranscodeError {
            // Typed refusal agrees with preflight.
        }
    }

    // MARK: - Native-to-native rewrite and compressed pass-through

    func testNativeToNativeRewritePreservesMetadataAndPixels() throws {
        let source = try Self.makeNativeFile(storedValues: [-1000, -500, 0, 250])
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)

        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRLittleEndian.rawValue)
        XCTAssertEqual(decoder.info(for: .patientName), "PARITY^TRANSCODE")
        XCTAssertEqual(decoder.intValue(for: .bitsStored), 16)
        XCTAssertEqual(Self.storedInt16Pixels(decoder), [-1000, -500, 0, 250],
                       "stored pixel values must survive the rewrite")
    }

    func test_byteOrderRewrite_swapsNativeSamplesBothWays() throws {
        let values = [-1000, -500, 3, 250]
        let source = try Self.makeNativeFile(storedValues: values)
        let bigEndian = try DicomTranscoder().transcode(source, to: .explicitVRBigEndian)
        let bigDecoder = try Self.open(bigEndian)
        XCTAssertEqual(bigDecoder.info(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRBigEndian.rawValue)
        XCTAssertEqual(Self.storedInt16Pixels(bigDecoder), values, "Big Endian output must keep the sample values")
        let littleEndian = try DicomTranscoder().transcode(bigEndian, to: .explicitVRLittleEndian)
        XCTAssertEqual(Self.storedInt16Pixels(try Self.open(littleEndian)), values,
                       "a Big Endian source must not come back with its sample bytes swapped (3 read as 768)")
    }

    /// Binary values wider than a byte besides Pixel Data change byte order with the transfer syntax too, inside
    /// sequences as well (PS3.5 7.3, issue #3012): a Palette Color LUT and a VOI LUT in OW, and an OV value.
    func test_byteOrderRewrite_swapsOtherWordValuesBothWays() throws {
        let source = try Self.makeNativeFile(storedValues: [-1000, -500, 3, 250], extraElements: [
            DicomDataElement(tag: 0x0028_1201, vr: .OW, value: .unsignedIntegers([0x0102, 0x0304])),
            DicomDataElement(tag: 0x0028_3010, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0028_3002, vr: .US, value: .unsignedIntegers([2, 0, 16])),
                DicomDataElement(tag: 0x0028_3006, vr: .OW, value: .unsignedIntegers([0x0A0B, 0x0C0D])),
            ]))])),
            DicomDataElement(tag: 0x0009_1010, vr: .OV, value: .unsignedIntegers([0x0102_0304_0506_0708])),
        ])
        func words(_ data: Data) throws -> (palette: Data?, lut: Data?, ov: Data?) {
            let dataSet = try Self.open(data).dataSet
            let lutItem: DicomDataSet?
            if case .sequence(let items) = dataSet[0x0028_3010]?.value { lutItem = items.first?.dataSet } else { lutItem = nil }
            func bytes(_ element: DicomDataElement?) -> Data? {
                if case .bytes(let value) = element?.value { return value }
                return nil
            }
            return (bytes(dataSet[0x0028_1201]), bytes(lutItem?[0x0028_3006]), bytes(dataSet[0x0009_1010]))
        }

        let bigEndian = try DicomTranscoder().transcode(source, to: .explicitVRBigEndian)
        let big = try words(bigEndian)
        XCTAssertEqual(big.palette, Data([0x01, 0x02, 0x03, 0x04]), "Palette Color LUT Data in Big Endian order")
        XCTAssertEqual(big.lut, Data([0x0A, 0x0B, 0x0C, 0x0D]), "LUT Data inside a sequence in Big Endian order")
        XCTAssertEqual(big.ov, Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]), "OV in Big Endian order")

        let little = try words(try DicomTranscoder().transcode(bigEndian, to: .explicitVRLittleEndian))
        XCTAssertEqual(little.palette, Data([0x02, 0x01, 0x04, 0x03]))
        XCTAssertEqual(little.lut, Data([0x0B, 0x0A, 0x0D, 0x0C]))
        XCTAssertEqual(little.ov, Data([0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01]))
    }

    /// Issue #4387: the compressed file of a Big Endian source has its tables, its overlay and the LUT of a sequence
    /// in little-endian order, whether it is streamed or built in memory. Those of a Little Endian one are unchanged.
    func test_compressionOfABigEndianSource_putsTheWordValuesInLittleEndianOrder() async throws {
        let transcoder = DicomTranscoder()
        let little = try Self.makeNativeFile(storedValues: [-1000, -500, 3, 250], extraElements: [
            DicomDataElement(tag: 0x0028_1201, vr: .OW, value: .unsignedIntegers([0x0102, 0x0304])),
            DicomDataElement(tag: 0x0028_3010, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0028_3002, vr: .US, value: .unsignedIntegers([2, 0, 16])),
                DicomDataElement(tag: 0x0028_3006, vr: .OW, value: .unsignedIntegers([0x0A0B, 0x0C0D]))
            ]))])),
            DicomDataElement(tag: 0x6000_0010, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: 0x6000_0011, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: 0x6000_0040, vr: .CS, value: .strings(["G"])),
            DicomDataElement(tag: 0x6000_0050, vr: .SS, value: .signedIntegers([1, 1])),
            DicomDataElement(tag: 0x6000_0100, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: 0x6000_0102, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: 0x6000_3000, vr: .OW, value: .bytes(Data([0b0000_0101, 0])))
        ])
        let expected = try Self.open(little)
        for source in [try transcoder.transcode(little, to: .explicitVRBigEndian), little] {
            for destination in [DicomTransferSyntax.rleLossless, .jpegLSLossless, .jpeg2000Lossless] {
                let streamed = try await transcoder.execute(try transcoder.plan(source, to: destination), source: source)
                let inMemory = try await transcoder.transcode(source, to: destination, intent: .reversible)
                for output in [try XCTUnwrap(streamed.data), inMemory] {
                    let decoder = try Self.open(output)
                    for tag in [0x0028_1201, 0x0028_3010, 0x6000_3000] {
                        XCTAssertEqual(decoder.dataSet[tag]?.value, expected.dataSet[tag]?.value,
                                       "\(destination) " + String(format: "%08X", tag))
                    }
                    XCTAssertEqual(decoder.overlayPlanes(forFrame: 0).map(\.mask), [Data([1, 0, 1, 0])], "\(destination)")
                }
            }
        }
    }

    /// Issue #4387: the words of a private OW element that a Big Endian file writes as UN are little endian already
    /// (PS3.5 6.2.2), at the root and inside a sequence: no copy of the file has them swapped.
    func test_privateWordsWrittenAsUNInABigEndianFile_keepTheirValues() throws {
        let words = Data([0x02, 0x01, 0x04, 0x03])
        let creator = DicomDataElement(tag: 0x0017_0010, vr: .LO, value: .strings(["SIEMENS_FLCOMPACT_VA01A_PROC"]))
        let opaque = DicomDataElement(tag: 0x0017_105A, vr: .UN, value: .bytes(words))
        let bigEndian = try DicomTranscoder().transcode(
            Self.makeNativeFile(storedValues: [-1000, -500, 3, 250]), to: .explicitVRBigEndian)
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: Self.open(bigEndian))
        dataSet.set(creator)
        dataSet.set(opaque)
        dataSet.set(DicomDataElement(tag: 0x0040_0275, vr: .SQ, value: .sequence([
            DicomSequenceItem(dataSet: DicomDataSet(elements: [creator, opaque]))
        ])))
        let source = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .explicitVRBigEndian))

        func assertWords(_ file: Data, _ expected: Data, _ message: String) throws {
            let root = try Self.open(file).dataSet
            let nested = try XCTUnwrap(root[0x0040_0275]?.sequenceItems.first?.dataSet)
            for element in [root[0x0017_105A], nested[0x0017_105A]] {
                XCTAssertEqual(element?.vr, .OW, message)
                XCTAssertEqual(element?.value, .bytes(expected), message)
            }
        }
        let fileOrder = Data([0x01, 0x02, 0x03, 0x04])
        try assertWords(source, fileOrder, "source")
        for destination in [DicomTransferSyntax.rleLossless, .explicitVRLittleEndian] {
            try assertWords(DicomTranscoder().transcode(source, to: destination), words, "\(destination)")
        }
        let edit = DicomDataElement(tag: 0x0010_4000, vr: .LT, value: .strings(["comment"]))
        try assertWords(DicomPart10Rewriter().rewrite(source, replacing: [edit]).fileData, fileOrder, "edited")
    }

    /// Issue #4387: the palette is applied after decoding, so no comparison of stored samples shows a swapped one.
    func test_compressionOfABigEndianPaletteImage_keepsItsColours() throws {
        func number(_ tag: Int, _ values: [UInt]) -> DicomDataElement {
            DicomDataElement(tag: tag, vr: .US, value: .unsignedIntegers(values))
        }
        let words: [[UInt]] = [[0x1002, 0x2003, 0x3004, 0x4005], [0x5006, 0x6007, 0x7008, 0x8009], [0x900A, 0xA00B, 0xB00C, 0xC00D]]
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .explicitVRLittleEndian, fragments: [], declaredFrames: nil, photometricInterpretation: "PALETTE COLOR")
        for (index, table) in words.enumerated() {
            dataSet.set(number(0x0028_1101 + index, [4, 0, 16]))
            dataSet.set(DicomDataElement(tag: 0x0028_1201 + index, vr: .OW, value: .unsignedIntegers(table)))
        }
        dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data([0, 1, 2, 3]))))
        let little = try DicomDataSetWriter.part10Data(from: dataSet)
        let colours = try Self.open(little).displayRGBPixelBuffer(frame: 0).rgbData

        let bigEndian = try DicomTranscoder().transcode(little, to: .explicitVRBigEndian)
        let compressed = try DicomTranscoder().transcode(bigEndian, to: .rleLossless)
        let restored = try DicomTranscoder().transcode(compressed, to: .explicitVRLittleEndian)

        XCTAssertEqual(try Self.open(restored).displayRGBPixelBuffer(frame: 0).rgbData, colours)
    }

    /// InlineBinary of DICOM JSON and of the Native DICOM Model is little endian (issue #3349): a Big Endian source
    /// gives the bytes of the same file transcoded to Little Endian first.
    func test_bigEndianSource_inlineBinaryInJSONAndXML_matchesTheLittleEndianTranscode() throws {
        let source = try Self.makeNativeFile(storedValues: [-1000, -500, 3, 250], extraElements: [
            DicomDataElement(tag: 0x0028_3010, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0028_3002, vr: .US, value: .unsignedIntegers([2, 0, 16])),
                DicomDataElement(tag: 0x0028_3006, vr: .OW, value: .unsignedIntegers([0x0A0B, 0x0C0D])),
            ]))])),
            DicomDataElement(tag: 0x6000_3000, vr: .OW, value: .unsignedIntegers([0x0102, 0x0304])),
        ])
        let bigEndian = try DicomTranscoder().transcode(source, to: .explicitVRBigEndian)
        let littleEndian = try DicomTranscoder().transcode(bigEndian, to: .explicitVRLittleEndian)
        func inlineBinary(_ file: Data) throws -> (json: [String], xml: [String]) {
            let dataSet = try DicomPart10PixelDataPreserver.dataSet(from: Self.open(file))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: DicomJSONCodec.encode(dataSet)) as? [String: Any])
            let lut = ((object["00283010"] as? [String: Any])?["Value"] as? [[String: Any]])?.first?["00283006"]
            let json = try [object["7FE00010"], lut, object["60003000"]].map {
                try XCTUnwrap(($0 as? [String: Any])?["InlineBinary"] as? String)
            }
            let xml = try XCTUnwrap(String(data: DicomNativeXMLCodec.encode(dataSet), encoding: .utf8))
            let expression = try NSRegularExpression(pattern: "<InlineBinary>([^<]*)</InlineBinary>")
            let matches = expression.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
            return (json, matches.compactMap { Range($0.range(at: 1), in: xml).map { String(xml[$0]) } })
        }
        let big = try inlineBinary(bigEndian)
        let little = try inlineBinary(littleEndian)
        XCTAssertEqual(big.json, little.json)
        XCTAssertEqual(big.xml, little.xml)
        XCTAssertGreaterThanOrEqual(big.xml.count, 3, "Pixel Data, LUT Data and Overlay Data")
        XCTAssertEqual(big.json[1], Data([0x0B, 0x0A, 0x0D, 0x0C]).base64EncodedString())
        XCTAssertEqual(big.json[2], Data([0x02, 0x01, 0x04, 0x03]).base64EncodedString())
    }

    /// Issue #3362: the way back. A document that declares Explicit VR Big Endian decodes to a data set whose raw
    /// binary values are in that order again, as a data set read from the file has them, so writing it to JSON or
    /// XML once more gives the same document.
    func test_bigEndianDocument_decodedFromJSONAndXML_restoresTheSourceByteOrder() throws {
        let source = try Self.makeNativeFile(storedValues: [-1000, -500, 3, 250], extraElements: [
            DicomDataElement(tag: 0x0028_3010, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0028_3002, vr: .US, value: .unsignedIntegers([2, 0, 16])),
                DicomDataElement(tag: 0x0028_3006, vr: .OW, value: .unsignedIntegers([0x0A0B, 0x0C0D])),
            ]))])),
            DicomDataElement(tag: 0x6000_3000, vr: .OW, value: .unsignedIntegers([0x0102, 0x0304])),
        ])
        let bigEndian = try DicomTranscoder().transcode(source, to: .explicitVRBigEndian)
        let original = try DicomPart10PixelDataPreserver.dataSet(from: Self.open(bigEndian))
        XCTAssertEqual(original.string(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRBigEndian.rawValue)
        func binary(_ dataSet: DicomDataSet) -> [Data?] {
            let lutItem: DicomDataSet?
            if case .sequence(let items) = dataSet[0x0028_3010]?.value { lutItem = items.first?.dataSet } else { lutItem = nil }
            return [dataSet[DicomTag.pixelData], lutItem?[0x0028_3006], dataSet[0x6000_3000]].map {
                if case .bytes(let value) = $0?.value { return value }
                return nil
            }
        }
        XCTAssertEqual(binary(original)[1], Data([0x0A, 0x0B, 0x0C, 0x0D]), "the file's own big-endian order")

        let json = try DicomJSONCodec.encode(original)
        let fromJSON = try XCTUnwrap(DicomJSONCodec.decode(json).first).dataSet
        XCTAssertEqual(binary(fromJSON), binary(original))
        XCTAssertEqual(try DicomJSONCodec.encode(fromJSON), json)

        let xml = try DicomNativeXMLCodec.encode(original)
        let fromXML = try DicomNativeXMLCodec.decode(xml).dataSet
        XCTAssertEqual(binary(fromXML), binary(original))
        XCTAssertEqual(try DicomNativeXMLCodec.encode(fromXML), xml)
    }

    func testNativeRewriteDoesNotInventPixelDataForStructuredReport() throws {
        let sopClassUID = "1.2.840.10008.5.1.4.1.1.88.11"
        let sopInstanceUID = "2.25.1869"
        let source = try DicomDataSetWriter.part10Data(
            from: DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([sopClassUID])),
                DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([sopInstanceUID])),
                DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["SR"]))
            ]),
            options: DicomPart10WriterOptions(
                transferSyntax: .implicitVRLittleEndian,
                mediaStorageSOPClassUID: sopClassUID,
                mediaStorageSOPInstanceUID: sopInstanceUID
            )
        )

        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)
        let sourceDecoder = try Self.open(source)
        let outputDecoder = try Self.open(output)

        XCTAssertFalse(sourceDecoder.dataSet.contains(.pixelData))
        XCTAssertFalse(outputDecoder.dataSet.contains(.pixelData))
        XCTAssertEqual(outputDecoder.info(for: .modality), "SR")
        XCTAssertEqual(outputDecoder.info(for: .sopInstanceUID), sopInstanceUID)
    }

    func testImplicitUnknownElementPreservesRawBytesDuringExplicitRewrite() throws {
        let sopClassUID = "1.2.840.10008.5.1.4.1.1.88.11"
        let sopInstanceUID = "2.25.18690001"
        let privateTag = 0x0011_1010
        let rawValue = Data([0x00, 0x01, 0xFF, 0x20])
        let source = try DicomDataSetWriter.part10Data(
            from: DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([sopClassUID])),
                DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([sopInstanceUID])),
                DicomDataElement(tag: privateTag, vr: .OB, value: .bytes(rawValue))
            ]),
            options: DicomPart10WriterOptions(
                transferSyntax: .implicitVRLittleEndian,
                mediaStorageSOPClassUID: sopClassUID,
                mediaStorageSOPInstanceUID: sopInstanceUID
            )
        )

        let sourceElement = try XCTUnwrap(Self.open(source).dataSet.element(for: privateTag))
        XCTAssertEqual(sourceElement.vr, .implicitRaw)
        XCTAssertEqual(sourceElement.bytesValue, rawValue)

        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)
        let outputElement = try XCTUnwrap(Self.open(output).dataSet.element(for: privateTag))
        XCTAssertEqual(outputElement.vr, .UN)
        XCTAssertEqual(outputElement.bytesValue, rawValue)
    }

    func testCompressedPassThroughPreservesEncapsulatedBytes() throws {
        let source = try Self.makeJPEGLosslessFile(storedValues: [100, 200, 300, 400])
        let output = try DicomTranscoder().transcode(source, to: .jpegLosslessFirstOrder)

        let sourceReader = try Self.open(source).makeEncapsulatedPixelFrameReader()
        let outputDecoder = try Self.open(output)
        XCTAssertEqual(outputDecoder.info(for: .transferSyntaxUID),
                       DicomTransferSyntax.jpegLosslessFirstOrder.rawValue)
        let outputReader = try outputDecoder.makeEncapsulatedPixelFrameReader()
        XCTAssertEqual(try outputReader.frameData(at: 0), try sourceReader.frameData(at: 0),
                       "compressed pass-through must preserve the frame payload byte-for-byte")
    }

    // MARK: - Compressed-to-native decompression

    func testCompressedToNativeDecompressionPreservesStoredValuesAndMetadata() throws {
        let stored = [100, 200, 300, 400]
        let source = try Self.makeJPEGLosslessFile(storedValues: stored)
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)

        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRLittleEndian.rawValue)
        XCTAssertFalse(decoder.compressedImage)
        XCTAssertEqual(decoder.info(for: .patientName), "PARITY^TRANSCODE")
        XCTAssertEqual(decoder.intValue(for: .bitsAllocated), 16)
        XCTAssertEqual(decoder.intValue(for: .bitsStored), 16)
        XCTAssertEqual(try XCTUnwrap(decoder.getPixels16()).map(Int.init), stored,
                       "decompressed stored values must match the compressed source")
    }

    func testSignedCompressedSourceDecompressesWithStoredValueFidelity() throws {
        let stored: [Int16] = [-1000, -500, 0, 250]
        let patterns = stored.map { Int(UInt16(bitPattern: $0)) }
        let codestream = makeJPEGLosslessStream(planes: [patterns], width: 2, height: 2, precision: 16)
        let source = try Self.makeEncapsulatedFile(
            codestream: codestream, pixelRepresentation: 1
        )
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)

        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.pixelRepresentationTagValue, 1)
        XCTAssertEqual(Self.storedInt16Pixels(decoder), stored.map(Int.init),
                       "signed stored values must survive decompression")
    }

    // MARK: - MONOCHROME1 decompression

    func testMonochrome1CompressedSourceDecompressesWithStoredValueFidelity() throws {
        let stored = [100, 200, 300, 400]
        let source = try Self.makeJPEGLosslessFile(storedValues: stored, photometricInterpretation: "MONOCHROME1")
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)

        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRLittleEndian.rawValue)
        XCTAssertEqual(decoder.photometricInterpretation, "MONOCHROME1",
                       "the photometric interpretation must survive decompression")
        XCTAssertEqual(try XCTUnwrap(decoder.getPixels16()).map(Int.init), stored.map { 65535 - $0 },
                       "native MONOCHROME1 display buffers re-invert, so stored values must round-trip exactly")
    }

    func testSignedMonochrome1CompressedSourceDecompressesWithStoredValueFidelity() throws {
        let stored: [Int16] = [-1000, -500, 0, 250]
        let patterns = stored.map { Int(UInt16(bitPattern: $0)) }
        let codestream = makeJPEGLosslessStream(planes: [patterns], width: 2, height: 2, precision: 16)
        let source = try Self.makeEncapsulatedFile(
            codestream: codestream, pixelRepresentation: 1, photometricInterpretation: "MONOCHROME1"
        )
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)

        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.pixelRepresentationTagValue, 1)
        XCTAssertEqual(decoder.photometricInterpretation, "MONOCHROME1")
        XCTAssertEqual(try XCTUnwrap(decoder.getPixels16()).map(Int.init),
                       stored.map { 65535 - (Int($0) + 32768) },
                       "signed stored values must survive decompression of display-inverted sources")
    }

    func testCompressRouteStillRejectsMonochrome1WithUnsupportedPixelShape() throws {
        try DicomTestRuntimePreflight.require(.charLS)
        let native = try Self.makeNativeFile(storedValues: [1, 2, 3, 4], photometricInterpretation: "MONOCHROME1")
        XCTAssertThrowsError(try DicomTranscoder().transcode(native, to: .jpegLSLossless)) { error in
            guard case DicomTranscoder.TranscodeError.unsupportedPixelShape = error else {
                return XCTFail("expected unsupportedPixelShape, got \(error)")
            }
        }
    }

    // MARK: - JPEG-LS lossless encoder route (CharLS-gated)

    func testNativeToJPEGLSLosslessRoundTripsThroughCharLS() throws {
        try DicomTestRuntimePreflight.require(.charLS)
        let stored = [-1000, -500, 0, 250]
        let source = try Self.makeNativeFile(storedValues: stored)

        let compressed = try DicomTranscoder().transcode(source, to: .jpegLSLossless)
        let compressedDecoder = try Self.open(compressed)
        XCTAssertEqual(compressedDecoder.info(for: .transferSyntaxUID),
                       DicomTransferSyntax.jpegLSLossless.rawValue)
        XCTAssertNotNil(try compressedDecoder.makeEncapsulatedPixelFrameReader(),
                        "the encoded output must be properly encapsulated")

        // Round trip back to native: stored values must be identical.
        let roundTrip = try DicomTranscoder().transcode(compressed, to: .explicitVRLittleEndian)
        let decoder = try Self.open(roundTrip)
        XCTAssertEqual(Self.storedInt16Pixels(decoder), stored,
                       "JPEG-LS lossless round trip must preserve stored values exactly")
    }

    func testAsyncJLSwiftLosslessRouteEncapsulatesEveryFrame() async throws {
        let environment = [DicomJLSwiftRolloutMode.environmentKey: "forced-for-tests"]
        let source = try Self.makeNative8BitFile(framePixels: [
            [1, 2, 3, 4],
            [250, 100, 50, 0]
        ])

        let compressed = try await DicomTranscoder().transcode(
            source,
            to: .jpegLSLossless,
            intent: .reversible,
            environment: environment
        )
        let decoder = try Self.open(compressed)
        XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.jpegLSLossless.rawValue)
        XCTAssertEqual(try decoder.makeEncapsulatedPixelFrameReader().frameCount, 2)

        let reader = DicomDecodedFrameReader(decoder: decoder)
        let expectedFrames: [[UInt8]] = [[1, 2, 3, 4], [250, 100, 50, 0]]
        for (index, expected) in expectedFrames.enumerated() {
            let frame = try await reader.frameExecution(at: index, environment: environment).frame
            guard case .gray8(let pixels) = frame.pixels else {
                return XCTFail("Expected gray8 output for frame \(index)")
            }
            XCTAssertEqual(pixels, expected)
        }
    }

    func testAsyncJLSwiftNearLosslessRoutePreservesBoundAndLossyMetadata() async throws {
        let environment = [DicomJLSwiftRolloutMode.environmentKey: "forced-for-tests"]
        let near = 2
        let sourcePixels: [UInt8] = [10, 12, 50, 52]
        let source = try Self.makeNative8BitFile(framePixels: [sourcePixels])
        let sourceSOPInstanceUID = try Self.open(source).info(for: .sopInstanceUID)

        let compressed = try await DicomTranscoder().transcode(
            source,
            to: .jpegLSNearLossless,
            intent: .jpegLSNearLossless(near: near),
            environment: environment
        )
        let decoder = try Self.open(compressed)
        XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.jpegLSNearLossless.rawValue)
        XCTAssertEqual(decoder.info(for: .lossyImageCompression), "01")
        XCTAssertTrue(decoder.info(for: .lossyImageCompressionMethod).contains("ISO_14495_1"))
        XCTAssertNotEqual(decoder.info(for: .sopInstanceUID), sourceSOPInstanceUID)

        let frame = try await DicomDecodedFrameReader(decoder: decoder)
            .frameExecution(at: 0, environment: environment)
            .frame
        guard case .gray8(let pixels) = frame.pixels else {
            return XCTFail("Expected gray8 near-lossless output")
        }
        for (expected, actual) in zip(sourcePixels, pixels) {
            XCTAssertLessThanOrEqual(abs(Int(expected) - Int(actual)), near)
        }
    }

    func testAsyncJLSwiftNearLosslessRequiresExplicitNearIntent() async throws {
        let source = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4]])

        do {
            _ = try await DicomTranscoder().transcode(
                source,
                to: .jpegLSNearLossless,
                intent: .irreversible(quality: 0.8)
            )
            XCTFail("Expected the ambiguous quality intent to be rejected")
        } catch let error as DicomTranscoder.TranscodeError {
            guard case .encodeFailed(_, _, let reason) = error else {
                return XCTFail("Expected encodeFailed, got \(error)")
            }
            XCTAssertTrue(reason.contains("explicit JPEG-LS NEAR"))
        }
    }

    // MARK: - Experimental JPEG XL routes

    func testAsyncJPEGXLLosslessRouteEncapsulatesEveryFrameAndRoundTrips() async throws {
        try await withJXLSwiftExperimentalMode {
            let expectedFrames: [[UInt8]] = [
                [1, 2, 3, 4],
                [250, 100, 50, 0]
            ]
            let source = try Self.makeNative8BitFile(framePixels: expectedFrames)
            let compressed = try await DicomTranscoder().transcode(
                source,
                to: .jpegXLLossless,
                intent: .reversible
            )
            let compressedDecoder = try Self.open(compressed)
            XCTAssertEqual(
                compressedDecoder.info(for: .transferSyntaxUID),
                DicomTransferSyntax.jpegXLLossless.rawValue
            )
            XCTAssertEqual(try compressedDecoder.makeEncapsulatedPixelFrameReader().frameCount, 2)

            let reader = DicomDecodedFrameReader(decoder: compressedDecoder)
            for (index, expected) in expectedFrames.enumerated() {
                let frame = try await reader.frame(at: index)
                guard case .gray8(let pixels) = frame.pixels else {
                    return XCTFail("Expected gray8 output for frame \(index)")
                }
                XCTAssertEqual(pixels, expected)
            }

            let native = try await DicomTranscoder().transcode(
                compressed,
                to: .explicitVRLittleEndian,
                intent: .reversible
            )
            let nativeReader = DicomDecodedFrameReader(decoder: try Self.open(native))
            for (index, expected) in expectedFrames.enumerated() {
                guard case .gray8(let pixels) = try await nativeReader.frame(at: index).pixels else {
                    return XCTFail("Expected native gray8 output for frame \(index)")
                }
                XCTAssertEqual(pixels, expected)
            }
        }
    }

    func testAsyncJPEGXLLosslessSigned16RoundTripPreservesStoredValues() async throws {
        try await withJXLSwiftExperimentalMode {
            let stored = [-1_000, -500, 0, 250]
            let source = try Self.makeNativeFile(storedValues: stored)
            let compressed = try await DicomTranscoder().transcode(
                source,
                to: .jpegXLLossless,
                intent: .reversible
            )
            let native = try await DicomTranscoder().transcode(
                compressed,
                to: .explicitVRLittleEndian,
                intent: .reversible
            )

            XCTAssertEqual(Self.storedInt16Pixels(try Self.open(native)), stored)
        }
    }

    func testAsyncGeneralJPEGXLLossyRouteUpdatesDerivedMetadata() async throws {
        try await withJXLSwiftExperimentalMode {
            let source = try Self.makeNative8BitFile(framePixels: [[
                0, 64, 128, 255
            ]])
            let sourceSOPInstanceUID = try Self.open(source).info(for: .sopInstanceUID)

            let compressed = try await DicomTranscoder().transcode(
                source,
                to: .jpegXL,
                intent: .irreversible(quality: 0.9)
            )
            let decoder = try Self.open(compressed)

            XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.jpegXL.rawValue)
            XCTAssertEqual(decoder.info(for: .lossyImageCompression), "01")
            XCTAssertTrue(decoder.info(for: .lossyImageCompressionMethod).contains("ISO_18181_1"))
            XCTAssertNotEqual(decoder.info(for: .sopInstanceUID), sourceSOPInstanceUID)
            XCTAssertEqual(try decoder.makeEncapsulatedPixelFrameReader().frameCount, 1)
        }
    }

    func testAsyncJPEGRecompressionPreservesJPEGBytesAndExistingLossyMetadata() async throws {
        try await withJXLSwiftExperimentalMode {
            let source = try Self.makeJPEGBaselineFile()
            let sourceDecoder = try Self.open(source)
            let sourceJPEG = try sourceDecoder.makeEncapsulatedPixelFrameReader().frameData(at: 0)
            let sourceSOPInstanceUID = sourceDecoder.info(for: .sopInstanceUID)

            let compressed = try await DicomTranscoder().transcode(
                source,
                to: .jpegXLJPEGRecompression,
                intent: .reversible
            )
            let decoder = try Self.open(compressed)
            let jxl = try decoder.makeEncapsulatedPixelFrameReader().frameData(at: 0)
            let reconstructed = try await DicomJXLSwiftBackend().reconstructJPEG(jxl)

            XCTAssertEqual(reconstructed, Self.jpegStreamThroughEOI(sourceJPEG))
            XCTAssertEqual(decoder.info(for: .lossyImageCompression), "01")
            XCTAssertTrue(decoder.info(for: .lossyImageCompressionMethod).contains("ISO_10918_1"))
            XCTAssertEqual(decoder.info(for: .sopInstanceUID), sourceSOPInstanceUID)
            XCTAssertEqual(try decoder.makeEncapsulatedPixelFrameReader().frameCount, 1)
        }
    }

    /// Issue #3245: the qualified codec is preferred by default; `disabled` is the rollback and refuses typed.
    func testAsyncJPEGXLRouteIsPreferredByDefault_andDisabledOnlyOnRollback() async throws {
        let source = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4]])
        try await withJXLSwiftMode(nil) {
            let output = try await DicomTranscoder().transcode(source, to: .jpegXLLossless, intent: .reversible)
            XCTAssertEqual(try DCMDecoder(data: output).transferSyntaxUID, DicomTransferSyntax.jpegXLLossless.rawValue)
        }
        try await withJXLSwiftMode("disabled") {
            do {
                _ = try await DicomTranscoder().transcode(
                    source,
                    to: .jpegXLLossless,
                    intent: .reversible
                )
                XCTFail("Expected the JPEG XL rollback to refuse")
            } catch let error as DicomTranscoder.TranscodeError {
                guard case .routeUnsupported(_, _, let diagnostics) = error else {
                    return XCTFail("Expected routeUnsupported, got \(error)")
                }
                XCTAssertTrue(diagnostics.joined().contains("DICOM_JXLSWIFT_MODE=disabled"))
            }
        }
    }

    // MARK: - Unsupported routes stay typed

    func test_unsupportedCompressionDiagnostic_namesExecutableCodecFamilies() throws {
        let native = try Self.makeNativeFile(storedValues: [1, 2, 3, 4])
        let decoder = try DCMDecoder(data: native)
        XCTAssertThrowsError(try DicomTranscoder().resolveExecutionRoute(
            decoder: decoder, source: .explicitVRLittleEndian, destination: .mpeg2MainProfileMainLevel,
            intent: .reversible, environment: [:]
        )) { error in
            guard case DicomTranscoder.TranscodeError.routeUnsupported(_, _, let diagnostics) = error else {
                return XCTFail("Expected an unsupported encoder route, got \(error)")
            }
            let message = diagnostics.joined(separator: " ")
            for family in ["JPEG,", "JPEG-LS", "JPEG 2000/HTJ2K", "JPEG 2000 Part 2", "RLE", "JPEG XL"] {
                XCTAssertTrue(message.contains(family))
            }
            XCTAssertFalse(message.contains("only executable lossless"))
        }
    }

    func testUnsupportedEncoderRoutesFailTypedBeforeOutput() throws {
        let native = try Self.makeNativeFile(storedValues: [1, 2, 3, 4])
        XCTAssertThrowsError(try DicomTranscoder().transcode(native, to: .jpeg2000Lossless)) { error in
            guard case DicomTranscoder.TranscodeError.routeUnsupported(_, let destination, _) = error else {
                return XCTFail("expected routeUnsupported, got \(error)")
            }
            XCTAssertEqual(destination, DicomTransferSyntax.jpeg2000Lossless.rawValue)
        }

        let compressed = try Self.makeJPEGLosslessFile(storedValues: [1, 2, 3, 4])
        XCTAssertThrowsError(try DicomTranscoder().transcode(compressed, to: .rleLossless)) { error in
            guard case DicomTranscoder.TranscodeError.routeUnsupported = error else {
                return XCTFail("expected routeUnsupported for compressed-to-compressed, got \(error)")
            }
        }
    }

    func testDecompressionToNonNativeTargetFailsTyped() throws {
        let compressed = try Self.makeJPEGLosslessFile(storedValues: [1, 2, 3, 4])
        XCTAssertThrowsError(try DicomTranscoder().transcode(compressed, to: .explicitVRBigEndian)) { error in
            guard case DicomTranscoder.TranscodeError.routeUnsupported(_, _, let diagnostics) = error else {
                return XCTFail("expected routeUnsupported, got \(error)")
            }
            XCTAssertTrue(diagnostics.joined().contains("native little-endian"))
        }
    }

    func test_preflightAndExecution_shareRouteAndIntentRejections() async throws {
        let native = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4]])
        let jpeg = try Self.makeJPEGBaselineFile()
        let cases: [(Data, DicomTransferSyntax, DicomEncodingIntent, [String: String])] = [
            (native, .jpegXLLossless, .reversible, ["DICOM_JXLSWIFT_MODE": "disabled"]),
            (jpeg, .explicitVRBigEndian, .reversible, [:]),
            (native, .jpegLSNearLossless, .irreversible(quality: 0.8), [:]),
            (native, .jpeg2000Lossless, .jpegLSNearLossless(near: 2), [:]),
            (jpeg, .jpegXLJPEGRecompression, .irreversible(quality: 0.8),
             ["DICOM_JXLSWIFT_MODE": "experimental"])
        ]
        for (source, destination, intent, environment) in cases {
            let preflight = try DicomTranscoder().preflight(
                source, to: destination, intent: intent, environment: environment, verifyDecodedPixels: false
            )
            XCTAssertFalse(preflight.canExecute, destination.rawValue)
            do {
                _ = try await DicomTranscoder().transcode(
                    source, to: destination, intent: intent, environment: environment
                )
                XCTFail("Expected rejection for \(destination.rawValue)")
            } catch {
                XCTAssertEqual(preflight.unavailableReason, error.localizedDescription, destination.rawValue)
            }
        }
    }

    func test_preferredHTJ2KWithoutOpenJPEG_usesTheOwnDecoder() async throws {
        // #2330: the own HT decoder is qualified, so the absent OpenJPEG runtime no longer blocks HTJ2K decompression.
        let native = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4]])
        let environment = [
            "DICOM_J2KSWIFT_MODE": "preferred",
            "DICOM_DECODER_OPENJPEG_LIBRARY_PATH": "/nonexistent/isis-2317-openjpeg.dylib"
        ]
        for syntax in [DicomTransferSyntax.htj2kLossless, .htj2kLosslessRPCL, .htj2k] {
            let compressed = try await DicomTranscoder().transcode(
                native, to: syntax, intent: .reversible, environment: environment
            )
            let preflight = try DicomTranscoder().preflight(
                compressed, to: .explicitVRLittleEndian, environment: environment,
                verifyDecodedPixels: false
            )
            XCTAssertTrue(preflight.canExecute, "\(syntax.rawValue): \(preflight.unavailableReason ?? "")")
            let decompressed = try await DicomTranscoder().transcode(
                compressed, to: .explicitVRLittleEndian, intent: .reversible, environment: environment
            )
            XCTAssertEqual(try Self.open(decompressed).getAllFrames()?.first?.data, Data([1, 2, 3, 4]), syntax.rawValue)
        }
    }

    func test_preflightAllowsExplicitNearIntent_supportedByAsyncExecution() async throws {
        let source = try Self.makeNative8BitFile(framePixels: [[10, 12, 50, 52]])
        let environment = ["DICOM_JLSWIFT_MODE": "preferred"]
        let intent = DicomEncodingIntent.jpegLSNearLossless(near: 2)
        XCTAssertTrue(try DicomTranscoder().preflight(
            source, to: .jpegLSNearLossless, intent: intent, environment: environment
        ).canExecute)
        let output = try await DicomTranscoder().transcode(
            source, to: .jpegLSNearLossless, intent: intent, environment: environment
        )
        let decoder = try Self.open(output)
        XCTAssertEqual(decoder.info(for: .lossyImageCompression), "01")
        XCTAssertNotEqual(decoder.info(for: .sopInstanceUID), try Self.open(source).info(for: .sopInstanceUID))
        let frame = try await DicomDecodedFrameReader(decoder: decoder).frameExecution(
            at: 0, environment: environment
        ).frame
        guard case .gray8(let pixels) = frame.pixels else { return XCTFail("Expected grayscale pixels") }
        for (actual, expected) in zip(pixels, [10, 12, 50, 52]) {
            XCTAssertLessThanOrEqual(abs(Int(actual) - expected), 2)
        }
    }

    func test_preflightWithoutOutputVerification_requiresTheSourceDecoderForRecompression() async throws {
        let native = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4]])
        let source = try await DicomTranscoder().transcode(
            native, to: .jpegXLLossless, intent: .reversible,
            environment: ["DICOM_JXLSWIFT_MODE": "experimental"]
        )
        let disabled = ["DICOM_JXLSWIFT_MODE": "disabled", "DICOM_JLSWIFT_MODE": "preferred"]
        let preflight = try DicomTranscoder().preflight(
            source, to: .jpegLSLossless, environment: disabled, verifyDecodedPixels: false
        )
        XCTAssertFalse(preflight.canExecute)
        do {
            _ = try await DicomTranscoder().transcode(
                source, to: .jpegLSLossless, intent: .reversible, environment: disabled
            )
            XCTFail("The disabled JPEG XL source decoder must prevent recompression")
        } catch {
            XCTAssertNotNil(error as? DicomTranscoder.TranscodeError)
        }
        let passThrough = try DicomTranscoder().preflight(
            source, to: .jpegXLLossless, environment: disabled, verifyDecodedPixels: false
        )
        XCTAssertTrue(passThrough.canExecute, "Byte preservation does not require decoding")
        let carried = try await DicomTranscoder().transcode(
            source, to: .jpegXLLossless, intent: .reversible, environment: disabled
        )
        XCTAssertEqual(try Self.open(carried).makeEncapsulatedPixelFrameReader().frameData(at: 0),
                       try Self.open(source).makeEncapsulatedPixelFrameReader().frameData(at: 0))
    }

    func test_preflightQualifiedLosslessFamilies_preservePixelsAndMetadata() async throws {
        let source = try Self.makeNative8BitFile(framePixels: [[1, 2, 3, 4], [250, 100, 50, 0]])
        let environment = [
            "DICOM_JLSWIFT_MODE": "preferred", "DICOM_J2KSWIFT_MODE": "forced-for-tests",
            "DICOM_JXLSWIFT_MODE": "experimental"
        ]
        let original = try Self.open(source)
        for destination in [DicomTransferSyntax.jpegLSLossless, .jpeg2000Lossless, .jpegXLLossless] {
            XCTAssertTrue(try DicomTranscoder().preflight(
                source, to: destination, environment: environment
            ).canExecute, destination.rawValue)
            let encoded = try await DicomTranscoder().transcode(
                source, to: destination, intent: .reversible, environment: environment
            )
            let decoded = try Self.open(try await DicomTranscoder().transcode(
                encoded, to: .explicitVRLittleEndian, intent: .reversible, environment: environment
            ))
            XCTAssertEqual(decoded.info(for: .sopInstanceUID), original.info(for: .sopInstanceUID))
            XCTAssertEqual(decoded.intValue(for: .numberOfFrames), 2)
            XCTAssertEqual(decoded.dataSet[.pixelData]?.bytesValue, original.dataSet[.pixelData]?.bytesValue)
        }
    }

    func test_syncAndAsyncNativeRoutes_preserveTheSamePixelsAndMetadata() async throws {
        let native = try Self.makeNativeFile(storedValues: [-1000, -500, 0, 250])
        let compressed = try Self.makeJPEGLosslessFile(storedValues: [100, 200, 300, 400])
        for source in [native, compressed] {
            let synchronous = try Self.open(DicomTranscoder().transcode(source, to: .explicitVRLittleEndian))
            let asynchronous = try Self.open(try await DicomTranscoder().transcode(
                source, to: .explicitVRLittleEndian, intent: .reversible, environment: [:]
            ))
            XCTAssertEqual(synchronous.dataSet[.pixelData]?.bytesValue, asynchronous.dataSet[.pixelData]?.bytesValue)
            XCTAssertEqual(synchronous.info(for: .sopInstanceUID), asynchronous.info(for: .sopInstanceUID))
            XCTAssertEqual(synchronous.info(for: .patientName), asynchronous.info(for: .patientName))
        }
    }

    func test_syncAndAsyncDecompression_removeEncapsulatedOffsetTables() async throws {
        let stored = [100, 200, 300, 400]
        let decoder = try Self.open(Self.makeJPEGLosslessFile(storedValues: stored))
        let frame = try decoder.makeEncapsulatedPixelFrameReader().frameData(at: 0)
        let encapsulation = try DicomTranscoder.encapsulate(fragments: [frame], forceExtendedOffsets: true)
        var dataSet = decoder.dataSet
        dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB,
                                     value: .bytes(encapsulation.pixelData)))
        dataSet.set(DicomDataElement(tag: DicomTag.extendedOffsetTable.rawValue, vr: .OV,
                                     value: .bytes(try XCTUnwrap(encapsulation.extendedOffsetTable))))
        dataSet.set(DicomDataElement(tag: DicomTag.extendedOffsetTableLengths.rawValue, vr: .OV,
                                     value: .bytes(try XCTUnwrap(encapsulation.extendedOffsetTableLengths))))
        let source = try DicomDataSetWriter.part10Data(
            from: dataSet, options: .init(transferSyntax: .jpegLosslessFirstOrder)
        )
        let synchronous = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)
        let asynchronous = try await DicomTranscoder().transcode(
            source, to: .explicitVRLittleEndian, intent: .reversible, environment: [:]
        )
        for (name, output) in [("sync", synchronous), ("async", asynchronous)] {
            let result = try Self.open(output)
            XCTAssertFalse(result.dataSet.contains(.extendedOffsetTable), name)
            XCTAssertFalse(result.dataSet.contains(.extendedOffsetTableLengths), name)
            XCTAssertEqual(try XCTUnwrap(result.getPixels16()).map(Int.init), stored, name)
        }
    }

    func test_preflightAndDecompression_agreeAcrossJPEGLSRolloutModes() async throws {
        let pixels: [UInt8] = [1, 2, 3, 4]
        let native = try Self.makeNative8BitFile(framePixels: [pixels])
        let source = try await DicomTranscoder().transcode(
            native, to: .jpegLSLossless, intent: .reversible, environment: ["DICOM_JLSWIFT_MODE": "preferred"]
        )
        for mode in ["disabled", "shadow", "preferred", "forced-for-tests"] {
            let environment = [
                "DICOM_JLSWIFT_MODE": mode,
                "DICOM_DECODER_CHARLS_LIBRARY_PATH": "/nonexistent/libcharls.dylib"
            ]
            let expected = mode == "preferred" || mode == "forced-for-tests"
            let preflight = try DicomTranscoder().preflight(
                source, to: .explicitVRLittleEndian, environment: environment, verifyDecodedPixels: false
            )
            XCTAssertEqual(preflight.canExecute, expected, mode)
            do {
                let output = try await DicomTranscoder().transcode(
                    source, to: .explicitVRLittleEndian, intent: .reversible, environment: environment
                )
                XCTAssertTrue(expected, mode)
                XCTAssertEqual(try Self.open(output).getPixels8(), pixels, mode)
            } catch {
                XCTAssertFalse(expected, mode)
                XCTAssertNotNil(error as? DicomTranscoder.TranscodeError)
            }
        }
    }

    func test_syncAndAsyncColorDecompression_writeRGBMetadataForDecodedPixels() async throws {
        let pixels = Data([UInt8(255), 0, 0, 0, 255, 0, 0, 0, 255, 100, 150, 200])
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let image = try XCTUnwrap(CGImage(
            width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 6,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let jpeg = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .jpegBaseline, fragments: [jpeg as Data], declaredFrames: 1,
            rows: 2, columns: 2, bitsAllocated: 8, bitsStored: 8, highBit: 7,
            samplesPerPixel: 3, photometricInterpretation: "YBR_FULL_422", pixelRepresentation: 0
        )
        let source = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .jpegBaseline))
        let decoder = try Self.open(source)
        let frame = try await DicomDecodedFrameReader(decoder: decoder).frame(at: 0)
        guard case .rgb8(let expected) = frame.pixels else { return XCTFail("Expected decoded RGB") }
        let synchronous = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)
        let asynchronous = try await DicomTranscoder().transcode(
            source, to: .explicitVRLittleEndian, intent: .reversible, environment: [:]
        )
        for (name, output) in [("sync", synchronous), ("async", asynchronous)] {
            let result = try Self.open(output)
            XCTAssertEqual(result.photometricInterpretation, "RGB", name)
            XCTAssertEqual(result.intValue(for: .planarConfiguration), 0, name)
            XCTAssertEqual(try result.displayRGBPixelBuffer(frame: 0).rgbData, Data(expected), name)
        }
    }

    /// Issue #3846: RLE and lossless JPEG deliver Y, Cb and Cr as coded, so a file written from them says so, on every
    /// route, and shows the colours of the source.
    func test_losslessYBRSources_keepTheirColoursOnEveryRoute() async throws {
        let transcoder = DicomTranscoder()
        let sources: [(label: String, syntax: DicomTransferSyntax, photometric: String)] = [
            ("RLE", .rleLossless, "YBR_FULL"), ("lossless JPEG", .jpegLosslessFirstOrder, "YBR_FULL"),
            ("lossless JPEG 4:2:2", .jpegLosslessFirstOrder, "YBR_FULL_422")
        ]
        let encodersOfRGB: [(DicomTransferSyntax, DicomEncodingIntent)] = [
            (.jpegXLLossless, .reversible), (.jpegBaseline, .irreversible(quality: 0.9))
        ]
        for (label, syntax, photometric) in sources {
            let source = try await Self.makeYBRFile(syntax: syntax, photometric: photometric)
            let expected = try await Self.displayedFrames(source)
            XCTAssertEqual(expected.count, 2, label)
            let explicit = DicomTransferSyntax.explicitVRLittleEndian
            let streamed = try await transcoder.execute(try transcoder.plan(source, to: explicit), source: source).data
            var outputs: [(String, Data)] = [
                ("native, sync", try transcoder.transcode(source, to: explicit)),
                ("native, async", try await transcoder.transcode(source, to: explicit, intent: .reversible)),
                ("native, streamed", try XCTUnwrap(streamed))
            ]
            for destination in [DicomTransferSyntax.rleLossless, .deflatedImageFrameCompression] where destination != syntax {
                outputs.append((destination.rawValue, try await transcoder.transcode(source, to: destination, intent: .reversible)))
                let file = try await transcoder.execute(try transcoder.plan(source, to: destination), source: source).data
                outputs.append((destination.rawValue + ", streamed", try XCTUnwrap(file)))
            }
            for (route, output) in outputs {
                let decoder = try Self.open(output)
                XCTAssertEqual(decoder.photometricInterpretation, "YBR_FULL", "\(label), \(route)")
                XCTAssertEqual(decoder.intValue(for: .planarConfiguration), 0, "\(label), \(route)")
                let displayed = try await Self.displayedFrames(output)
                XCTAssertEqual(displayed, expected, "\(label), \(route)")
            }
            // These encoders take RGB samples only.
            for (destination, intent) in encodersOfRGB {
                do {
                    _ = try await transcoder.transcode(source, to: destination, intent: intent)
                    XCTFail("\(label): \(destination.rawValue) took YBR samples")
                } catch {
                    XCTAssertNotNil(error as? DicomTranscoder.TranscodeError, "\(label): \(error)")
                }
            }
        }
    }

    /// Issue #3851: a native image of Y, Cb and Cr is compressed as Y, Cb and Cr, which its check compares, and is not
    /// offered to a lossless encoder of RGB.
    func test_nativeYBRSources_compressToRLEWithoutLoss() async throws {
        let transcoder = DicomTranscoder(), engine = DicomCodecWorkflowEngine()
        // Two 4 x 2 frames; each pair of pixels shares its chroma, as 4:2:2 has it.
        func triplet(_ frame: Int, _ pixel: Int) -> [UInt8] {
            [UInt8(20 + pixel * 25 + frame * 5), UInt8(90 + pixel / 2 * 20), UInt8(200 - pixel / 2 * 30)]
        }
        let interleaved: [UInt8] = (0..<2).flatMap { frame in (0..<8).flatMap { triplet(frame, $0) } }
        let planes: [UInt8] = (0..<2).flatMap { frame in (0..<3).flatMap { sample in (0..<8).map { triplet(frame, $0)[sample] } } }
        var packed: [UInt8] = []
        for frame in 0..<2 {
            for pixel in stride(from: 0, to: 8, by: 2) {
                let first = triplet(frame, pixel), second = triplet(frame, pixel + 1)
                packed += [first[0], second[0], first[1], first[2]]
            }
        }
        let sources: [(photometric: String, planar: UInt, pixels: [UInt8])] = [
            ("YBR_FULL", 0, interleaved), ("YBR_FULL", 1, planes), ("YBR_FULL_422", 0, packed)
        ]
        for (photometric, planar, pixels) in sources {
            let label = "\(photometric), Planar Configuration \(planar)"
            var dataSet = EncapsulatedFixtureFactory.makeDataSet(
                transferSyntax: .explicitVRLittleEndian, fragments: [], declaredFrames: 2, rows: 2, columns: 4,
                samplesPerPixel: 3, photometricInterpretation: photometric)
            dataSet.set(.init(tag: DicomTag.planarConfiguration.rawValue, vr: .US, value: .unsignedIntegers([planar])))
            dataSet.set(.init(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data(pixels))))
            let source = try DicomDataSetWriter.part10Data(from: dataSet)
            let expected = try await Self.displayedFrames(source)
            let streamed = try await transcoder.execute(try transcoder.plan(source, to: .rleLossless), source: source).data
            let outputs = [
                try transcoder.transcode(source, to: .rleLossless),
                try await transcoder.transcode(source, to: .rleLossless, intent: .reversible),
                try XCTUnwrap(streamed)
            ]
            for output in outputs {
                let decoder = try Self.open(output)
                XCTAssertEqual(decoder.photometricInterpretation, "YBR_FULL", label)
                XCTAssertEqual(decoder.intValue(for: .planarConfiguration), 0, label)
                let displayed = try await Self.displayedFrames(output)
                XCTAssertEqual(displayed, expected, label)
                let isLossless = try await engine.decodesToTheSameSamples(source, output, environment: [:])
                XCTAssertTrue(isLossless, label)
            }
            for destination in [DicomTransferSyntax.jpegXLLossless, .jpegLosslessFirstOrder] {
                XCTAssertFalse(try transcoder.preflight(source, to: destination, environment: [:]).canExecute, "\(label) to \(destination)")
            }
            let lossy = try await transcoder.transcode(source, to: .jpegBaseline, intent: .irreversible(quality: 0.9))
            XCTAssertEqual(try Self.open(lossy).photometricInterpretation, "YBR_FULL_422", label)
        }
    }

    func test_nativePartialRangeYBR_isNotOfferedForLosslessCompression() throws {
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .explicitVRLittleEndian, fragments: [], declaredFrames: 1, rows: 2, columns: 4,
            samplesPerPixel: 3, photometricInterpretation: "YBR_PARTIAL_422")
        dataSet.set(.init(tag: DicomTag.planarConfiguration.rawValue, vr: .US, value: .unsignedIntegers([0])))
        dataSet.set(.init(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data(repeating: 128, count: 24))))
        let source = try DicomDataSetWriter.part10Data(from: dataSet)
        for destination in [DicomTransferSyntax.rleLossless, .jpegLosslessFirstOrder] {
            XCTAssertFalse(try DicomTranscoder().preflight(source, to: destination, environment: [:]).canExecute, "\(destination)")
        }
    }

    /// Issue #3846: the comparison of a lossless transcode tells the same bytes under another label apart.
    func test_losslessComparison_rejectsTheSameBytesUnderAnotherLabel() async throws {
        let source = try await Self.makeYBRFile(syntax: .rleLossless, photometric: "YBR_FULL")
        let output = try DicomTranscoder().transcode(source, to: .explicitVRLittleEndian)
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: Self.open(output))
        XCTAssertEqual(dataSet[.pixelData]?.bytesValue?.count, 48)
        dataSet.set(.init(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS, value: .strings(["RGB"])))
        let mislabelled = try DicomDataSetWriter.part10Data(from: dataSet)

        let engine = DicomCodecWorkflowEngine()
        let accepted = try await engine.decodesToTheSameSamples(source, output, environment: [:])
        let rejected = try await engine.decodesToTheSameSamples(source, mislabelled, environment: [:])
        XCTAssertTrue(accepted)
        XCTAssertFalse(rejected)
    }

    // MARK: - Builders

    /// Two 4 x 2 frames of Y Cb Cr triplets, coded as they are under `syntax`.
    private static func makeYBRFile(syntax: DicomTransferSyntax, photometric: String) async throws -> Data {
        let rows = 2, columns = 4
        var fragments: [Data] = []
        for frame in 0..<2 {
            var triplets = Data()
            for pixel in 0..<(rows * columns) {
                // Each pair of pixels shares its chroma, as 4:2:2 has it.
                triplets.append(UInt8(20 + pixel * 25 + frame * 5))
                triplets.append(UInt8(90 + pixel / 2 * 20))
                triplets.append(UInt8(200 - pixel / 2 * 30))
            }
            if syntax == .rleLossless {
                fragments.append(try DicomRLECodec.encodeFrame(triplets, width: columns, height: rows, samplesPerPixel: 3, bytesPerSample: 1))
            } else {
                let descriptor = DicomCompressedFrameDescriptor(
                    transferSyntaxUID: syntax.rawValue, rows: rows, columns: columns, bitsAllocated: 8, bitsStored: 8, highBit: 7,
                    pixelRepresentation: 0, samplesPerPixel: 3, photometricInterpretation: "RGB", planarConfiguration: 0)
                let request = DicomFrameEncodeRequest(
                    frame: DicomCodecDecodedFrame(buffer: .owned(triplets), width: columns, height: rows, bitsPerSample: 8, componentCount: 3),
                    descriptor: descriptor, targetTransferSyntaxUID: syntax.rawValue, intent: .reversible)
                fragments.append(try await DicomJPEGSwiftBackend().encode(request))
            }
        }
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: syntax, fragments: [], declaredFrames: 2, rows: rows, columns: columns,
            samplesPerPixel: 3, photometricInterpretation: photometric)
        dataSet.set(.init(tag: DicomTag.planarConfiguration.rawValue, vr: .US, value: .unsignedIntegers([0])))
        DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: try DicomTranscoder.encapsulate(fragments: fragments))
        return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
    }

    /// The RGB8 samples each frame is shown with.
    private static func displayedFrames(_ data: Data) async throws -> [Data] {
        let decoder = try open(data)
        let reader = DicomDecodedFrameReader(decoder: decoder)
        var frames: [Data] = []
        for index in 0..<reader.frameCount {
            frames.append(try decoder.displayRGB8(decodedFrame: try await reader.frame(at: index)))
        }
        return frames
    }

    private static func makeNativeFile(
        storedValues: [Int],
        photometricInterpretation: String = "MONOCHROME2",
        extraElements: [DicomDataElement] = []
    ) throws -> Data {
        var pixelData = Data()
        for value in storedValues {
            let pattern = UInt16(bitPattern: Int16(value))
            pixelData.append(UInt8(pattern & 0xFF))
            pixelData.append(UInt8(pattern >> 8))
        }
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .explicitVRLittleEndian,
            fragments: [],
            declaredFrames: 1,
            rows: 2,
            columns: 2,
            bitsAllocated: 16,
            bitsStored: 16,
            highBit: 15,
            photometricInterpretation: photometricInterpretation,
            pixelRepresentation: 1
        )
        dataSet.set(DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["PARITY^TRANSCODE"])))
        dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(pixelData)))
        extraElements.forEach { dataSet.set($0) }
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.12370001"
            )
        )
    }

    private static func makeJPEGLosslessFile(
        storedValues: [Int],
        photometricInterpretation: String = "MONOCHROME2"
    ) throws -> Data {
        let codestream = makeJPEGLosslessStream(planes: [storedValues], width: 2, height: 2, precision: 16)
        return try makeEncapsulatedFile(
            codestream: codestream,
            pixelRepresentation: 0,
            photometricInterpretation: photometricInterpretation
        )
    }

    private static func makeNative8BitFile(framePixels: [[UInt8]]) throws -> Data {
        var pixels = Data(framePixels.flatMap { $0 })
        if !pixels.count.isMultiple(of: 2) {
            pixels.append(0x00)
        }
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .explicitVRLittleEndian,
            fragments: [],
            declaredFrames: framePixels.count,
            rows: 2,
            columns: 2,
            bitsAllocated: 8,
            bitsStored: 8,
            highBit: 7,
            photometricInterpretation: "MONOCHROME2",
            pixelRepresentation: 0
        )
        dataSet.set(DicomDataElement(
            tag: DicomTag.pixelData.rawValue,
            vr: .OB,
            value: .bytes(pixels)
        ))
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.14320001"
            )
        )
    }

    private static func makeJPEGBaselineFile() throws -> Data {
        let jpeg = try makeBaselineJPEG()
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .jpegBaseline,
            fragments: [jpeg],
            declaredFrames: 1,
            rows: 2,
            columns: 2,
            bitsAllocated: 8,
            bitsStored: 8,
            highBit: 7,
            photometricInterpretation: "MONOCHROME2",
            pixelRepresentation: 0
        )
        dataSet.set(DicomDataElement(
            tag: DicomTag.lossyImageCompression.rawValue,
            vr: .CS,
            value: .strings(["01"])
        ))
        dataSet.set(DicomDataElement(
            tag: DicomTag.lossyImageCompressionMethod.rawValue,
            vr: .CS,
            value: .strings(["ISO_10918_1"])
        ))
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .jpegBaseline,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.14330001"
            )
        )
    }

    private static func makeBaselineJPEG() throws -> Data {
        let pixels: [UInt8] = [0, 64, 128, 255]
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: 2,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            throw DicomTranscoder.TranscodeError.unsupportedPixelShape(
                reason: "ImageIO could not create the JPEG Baseline test image."
            )
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            "public.jpeg" as CFString,
            1,
            nil
        ) else {
            throw DicomTranscoder.TranscodeError.unsupportedPixelShape(
                reason: "ImageIO could not create the JPEG Baseline destination."
            )
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DicomTranscoder.TranscodeError.unsupportedPixelShape(
                reason: "ImageIO could not finalize the JPEG Baseline fixture."
            )
        }
        return data as Data
    }

    private static func jpegStreamThroughEOI(_ data: Data) -> Data {
        guard data.count >= 2 else { return data }
        for index in stride(from: data.count - 2, through: 0, by: -1) where
            data[index] == 0xFF && data[index + 1] == 0xD9 {
            return data.prefix(index + 2)
        }
        return data
    }

    private static func makeEncapsulatedFile(
        codestream: Data,
        pixelRepresentation: Int,
        photometricInterpretation: String = "MONOCHROME2"
    ) throws -> Data {
        var dataSet = EncapsulatedFixtureFactory.makeDataSet(
            transferSyntax: .jpegLosslessFirstOrder,
            fragments: [codestream],
            declaredFrames: 1,
            rows: 2,
            columns: 2,
            bitsAllocated: 16,
            bitsStored: 16,
            highBit: 15,
            photometricInterpretation: photometricInterpretation,
            pixelRepresentation: pixelRepresentation
        )
        dataSet.set(DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["PARITY^TRANSCODE"])))
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .jpegLosslessFirstOrder,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.12370001"
            )
        )
    }

    private static func storedInt16Pixels(_ decoder: DCMDecoder) -> [Int] {
        guard let normalized = decoder.getPixels16() else { return [] }
        if decoder.pixelRepresentationTagValue == 1 {
            return normalized.map { Int(Int16(truncatingIfNeeded: Int32($0) + Int32(Int16.min))) }
        }
        return normalized.map(Int.init)
    }

    private static func open(_ data: Data) throws -> DCMDecoder {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcoder_test_\(UUID().uuidString).dcm")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DCMDecoder(contentsOf: url)
    }

    private func withJXLSwiftExperimentalMode<T>(
        _ operation: () async throws -> T
    ) async throws -> T {
        try await withJXLSwiftMode("experimental", operation)
    }

    private func withJXLSwiftMode<T>(
        _ value: String?,
        _ operation: () async throws -> T
    ) async throws -> T {
        let key = DicomJXLSwiftRolloutMode.environmentKey
        let previous = getenv(key).map { String(cString: $0) }
        if let value {
            setenv(key, value, 1)
        } else {
            unsetenv(key)
        }
        defer {
            if let previous {
                setenv(key, previous, 1)
            } else {
                unsetenv(key)
            }
        }
        return try await operation()
    }
}
