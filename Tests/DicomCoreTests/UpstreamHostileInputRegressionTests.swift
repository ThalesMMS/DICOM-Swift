//
//  UpstreamHostileInputRegressionTests.swift
//  DicomCoreTests
//
//  #3332: inputs taken from hostile-input fixes in DCMTK and GDCM (commits since 2026-05-25). Each case names the
//  upstream commit; the empty last PDV case lives in DicomStorageSCPTests, next to the association helpers.
//

import DicomJPEGLS
import Foundation
import XCTest
@testable import DicomCore

/// #3332: inputs taken from hostile-input fixes in DCMTK and GDCM.
final class UpstreamHostileInputRegressionTests: XCTestCase {
    // MARK: - GDCM ff5886ee9 (CVE-2026-3650): Value Length 0x40000000 over 10 bytes

    func test_valueLengthOfOneGigabyteOverTenBytes_isRefusedTypedWithoutAllocating() throws {
        let length = Data([0x00, 0x00, 0x00, 0x40]), tenBytes = Data(count: 10)
        let explicit = Data([0x08, 0x00, 0x60, 0x00]) + Data("OB".utf8) + Data([0, 0]) + length + tenBytes
        let implicit = Data([0x08, 0x00, 0x60, 0x00]) + length + tenBytes
        let fragment = Data([0xE0, 0x7F, 0x10, 0x00]) + Data("OB".utf8) + Data([0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
            + Data([0xFE, 0xFF, 0x00, 0xE0, 0, 0, 0, 0])
            + Data([0xFE, 0xFF, 0x00, 0xE0]) + length + tenBytes
        let cases: [(String, Data, DicomTransferSyntax, Int)] = [
            ("explicit OB", explicit, .explicitVRLittleEndian, 0x0008_0060), ("implicit", implicit, .implicitVRLittleEndian, 0x0008_0060),
            ("fragment", fragment, .jpegLossless, 0xFFFE_E000)
        ]
        for (label, body, syntax, tag) in cases {
            XCTAssertThrowsError(try DicomDataSetParser.dataSet(from: body, transferSyntax: syntax), label) { error in
                XCTAssertEqual(error as? DicomSequenceValueParserError, .elementExceedsBounds(tag), label)
            }
        }
        // The legacy file decoder refuses the same elements at the end of a Part 10 object.
        for (label, body, syntax) in [("explicit OB", explicit, DicomTransferSyntax.explicitVRLittleEndian), ("implicit", implicit, .implicitVRLittleEndian)] {
            XCTAssertThrowsError(try DCMDecoder(data: Self.part10(body: body, transferSyntax: syntax)), label) { error in
                XCTAssertTrue(error is DICOMError, "\(label): \(error)")
            }
        }
        var encapsulated = DicomDataSet(elements: [])
        DicomTranscoder.replaceEncapsulatedPixelData(in: &encapsulated, with: try DicomTranscoder.encapsulate(fragments: [tenBytes]))
        var file = try DicomDataSetWriter.part10Data(from: encapsulated, options: .init(
            transferSyntax: .jpegLossless, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.7", mediaStorageSOPInstanceUID: "2.25.33320001"))
        let item = try XCTUnwrap(file.lastRange(of: Data([0xFE, 0xFF, 0x00, 0xE0])))
        file.replaceSubrange(item.upperBound..<item.upperBound + 4, with: length)
        file.removeSubrange(item.upperBound + 4 + 10..<file.endIndex)
        XCTAssertThrowsError(try DCMDecoder(data: file).makeEncapsulatedPixelFrameReader().frameData(at: 0), "fragment")
    }

    // MARK: - DCMTK d1db622e0: wildcard matching with many asterisks

    func test_wildcardWithManyAsterisks_isAnsweredInBoundedTime() throws {
        let value = DicomDataSet(elements: [DicomDataElement(tag: 0x0010_0020, vr: .LO, value: .strings([String(repeating: "a", count: 64)]))])
        let pattern = DicomDataSet(elements: [DicomDataElement(tag: 0x0010_0020, vr: .LO, value: .strings(["*a*a*a*a*a*a*a*b"]))])
        let matching = DicomDataSet(elements: [DicomDataElement(tag: 0x0010_0020, vr: .LO, value: .strings(["*a*a*a*a*a*a*a*a"]))])
        let start = Date()
        for _ in 0..<50 {
            XCTAssertFalse(try DicomQueryMatcher().matches(value, identifier: pattern))
            XCTAssertTrue(try DicomQueryMatcher().matches(value, identifier: matching))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "the matcher is bounded by the product of both lengths")
    }

    // MARK: - GDCM 9ced0f9ae: odd frame dimensions through RLE and JPEG

    func test_oddDimensionFrame_transcodesThroughRLEAndJPEG() async throws {
        let pixels = Data([10, 20, 30, 40, 50, 60, 70, 80, 90])
        let source = try Self.nativeObject(rows: 3, columns: 3, frames: 1, bitsAllocated: 8, pixels: pixels)
        let transcoder = DicomTranscoder()
        let rle = try transcoder.transcode(source, to: .rleLossless)
        XCTAssertEqual(try Self.frameBytes(rle), pixels)
        let lossless = try await transcoder.transcode(source, to: .jpegLosslessFirstOrder, intent: .reversible)
        XCTAssertEqual(try Self.frameBytes(lossless), pixels)
        let baseline = try await transcoder.transcode(source, to: .jpegBaseline, intent: .irreversible(quality: 0.95))
        let decoded = try Self.frameBytes(baseline)
        XCTAssertEqual(decoded.count, pixels.count)
        for (lossy, exact) in zip(decoded, pixels) { XCTAssertLessThanOrEqual(abs(Int(lossy) - Int(exact)), 16) }
        for encoded in [rle, lossless, baseline] {
            let back = try await transcoder.transcode(encoded, to: .explicitVRLittleEndian, intent: .reversible)
            XCTAssertEqual(try Self.frameBytes(back).count, pixels.count)
        }
    }

    // MARK: - DCMTK JPEG-LS fixes b6691c7a0, b818c1972, 345572c45, 4c84db470, 4ac1337ea, 4086f6516

    func test_jpegLS_hostileSegmentsAndStatistics_failTypedOrKeepTheShape() throws {
        let width = 8, height = 6
        let descriptor = DicomCompressedFrameDescriptor(
            transferSyntaxUID: DicomTransferSyntax.jpegLSLossless.rawValue, rows: height, columns: width, bitsAllocated: 8, bitsStored: 8,
            highBit: 7, pixelRepresentation: 0, samplesPerPixel: 1, photometricInterpretation: "MONOCHROME2", planarConfiguration: nil)
        let rows = (0..<height).map { y in (0..<width).map { x in (x * 31 + y * 17) % 256 } }
        let stream = try JPEGLSEncoder().encode(try MultiComponentImageData.grayscale(pixels: rows, bitsPerSample: 8),
                                                configuration: JPEGLSEncoder.Configuration(near: 0, interleaveMode: .none))
        let exact = Data(rows.flatMap { $0.map(UInt8.init) })
        XCTAssertEqual(try DicomJLSwiftBackend.decodeSynchronously(stream, descriptor: descriptor).buffer.data, exact)
        let sos = try XCTUnwrap(stream.firstRange(of: Data([0xFF, 0xDA])))

        // SOS length beyond the remaining bytes.
        var longScanHeader = stream
        longScanHeader[sos.upperBound] = 0x7F
        longScanHeader[sos.upperBound + 1] = 0xFF
        XCTAssertThrowsError(try DicomJLSwiftBackend.decodeSynchronously(longScanHeader, descriptor: descriptor))

        // RESET above 255 in an LSE preset parameters segment.
        func presetParameters(maxValue: UInt16, t1: UInt16, t2: UInt16, t3: UInt16, reset: UInt16) -> Data {
            Data([0xFF, 0xF8, 0x00, 0x0D, 0x01]) + [maxValue, t1, t2, t3, reset].reduce(into: Data()) { $0.append(contentsOf: [UInt8($1 >> 8), UInt8($1 & 0xFF)]) }
        }
        var largeReset = stream
        largeReset.insert(contentsOf: presetParameters(maxValue: 255, t1: 3, t2: 7, t3: 21, reset: 300), at: sos.lowerBound)
        XCTAssertThrowsError(try DicomJLSwiftBackend.decodeSynchronously(largeReset, descriptor: descriptor)) { error in
            XCTAssertTrue("\(error)".contains("RESET"), "\(error)")
        }

        // Golomb k of 16 or more: statistics no valid stream produces keep k at 16, and a 16-bit code is read whole.
        var context = try JPEGLSContextModel(parameters: try JPEGLSPresetParameters.defaultParameters(bitsPerSample: 16))
        for _ in 0..<8 { context.updateContext(contextIndex: 0, predictionError: 1 << 40, sign: 1) }
        XCTAssertEqual(context.computeGolombParameter(contextIndex: 0), 16)
        let regular = try JPEGLSRegularModeDecoder(parameters: try JPEGLSPresetParameters.defaultParameters(bitsPerSample: 8))
        XCTAssertEqual(regular.golombDecode(unaryCount: 1, remainder: 0xFFFF, k: 16), 0x1FFFF)

        // A gradient equal to RANGE (and beyond) quantises to the outer region instead of indexing past the table.
        for gradient in [256, 257, 65536, -256, -257, -65536] {
            XCTAssertEqual(regular.quantizeGradient(gradient), gradient > 0 ? 4 : -4)
        }
        // A MAXVAL below the coded precision shrinks RANGE under the gradients of the scan.
        var smallRange = stream
        smallRange.insert(contentsOf: presetParameters(maxValue: 3, t1: 1, t2: 2, t3: 3, reset: 64), at: sos.lowerBound)
        if let decoded = try? DicomJLSwiftBackend.decodeSynchronously(smallRange, descriptor: descriptor) {
            XCTAssertEqual(decoded.buffer.data.count, width * height)
        }

        // Read past EOI: a scan cut short, with and without its EOI, is never completed with zeros.
        let eoi = Data([0xFF, 0xD9])
        XCTAssertThrowsError(try DicomJLSwiftBackend.decodeSynchronously(stream.dropLast(2), descriptor: descriptor))
        XCTAssertThrowsError(try DicomJLSwiftBackend.decodeSynchronously(stream.dropLast(8) + eoi, descriptor: descriptor))
        XCTAssertThrowsError(try DicomJLSwiftBackend.decodeSynchronously(stream.prefix(sos.upperBound + 10) + eoi, descriptor: descriptor))
    }

    // MARK: - DCMTK dc8d667e0, 18379d5b8: bit-packed frames shorter than declared

    func test_bitPackedMultiframePixelDataShorterThanDeclared_isRefusedTyped() throws {
        // 9 frames of 3x3 single-bit pixels take 81 bits (11 bytes); the object carries 4.
        let short = try Self.nativeObject(rows: 3, columns: 3, frames: 9, bitsAllocated: 1, pixels: Data([0xFF, 0x00, 0xFF, 0x00]))
        let decoder = try DCMDecoder(data: short)
        XCTAssertNil(decoder.pixelDataDescriptor)
        let reader = DicomDecodedFrameReader(decoder: decoder)
        for index in [0, 3, 8] { XCTAssertThrowsError(try reader.frame(at: index), "frame \(index)") }
        XCTAssertThrowsError(try DicomTranscoder().transcode(short, to: .deflatedImageFrameCompression))
        // The complete object reads every frame.
        let complete = try Self.nativeObject(rows: 3, columns: 3, frames: 9, bitsAllocated: 1, pixels: Data(repeating: 0xA5, count: 11))
        let completeReader = DicomDecodedFrameReader(decoder: try DCMDecoder(data: complete))
        for index in 0..<9 { XCTAssertNoThrow(try completeReader.frame(at: index), "frame \(index)") }
    }

    // MARK: - Fixtures

    private static func part10(body: Data, transferSyntax: DicomTransferSyntax) throws -> Data {
        let meta = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: []), options: .init(
            transferSyntax: transferSyntax, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.7", mediaStorageSOPInstanceUID: "2.25.33320001"))
        return meta + body
    }

    private static func nativeObject(rows: UInt, columns: UInt, frames: Int, bitsAllocated: UInt, pixels: Data) throws -> Data {
        func str(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value])) }
        func num(_ tag: DicomTag, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value])) }
        return try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            str(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.7"), str(.sopInstanceUID, .UI, "2.25.33320002"),
            str(.studyInstanceUID, .UI, "2.25.33320003"), str(.seriesInstanceUID, .UI, "2.25.33320004"), str(.modality, .CS, "OT"),
            str(.numberOfFrames, .IS, String(frames)), num(.samplesPerPixel, 1), str(.photometricInterpretation, .CS, "MONOCHROME2"),
            num(.rows, rows), num(.columns, columns), num(.bitsAllocated, bitsAllocated), num(.bitsStored, bitsAllocated),
            num(.highBit, bitsAllocated - 1), num(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(pixels.count.isMultiple(of: 2) ? pixels : pixels + Data([0])))
        ]), options: .init(transferSyntax: .explicitVRLittleEndian))
    }

    private static func frameBytes(_ data: Data) throws -> Data {
        guard case .gray8(let values) = try DicomDecodedFrameReader(decoder: try DCMDecoder(data: data)).frame(at: 0).pixels else {
            throw XCTSkip("the frame is not 8-bit grey")
        }
        return Data(values)
    }
}
