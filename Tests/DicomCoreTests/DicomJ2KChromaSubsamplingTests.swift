//
//  DicomJ2KChromaSubsamplingTests.swift
//  DicomCoreTests
//
//  #3328: JPEG 2000 frames whose chroma is halved horizontally (4:2:2 in the SIZ marker) under Photometric
//  Interpretation YBR_FULL_422. The fixtures are codestreams written by OpenJPEG's opj_compress.
//

import Foundation
import XCTest
@testable import DicomCore

/// #3328: JPEG 2000 frames whose chroma is halved horizontally under Photometric Interpretation YBR_FULL_422.
final class DicomJ2KChromaSubsamplingTests: XCTestCase {
    private static let width = 16, height = 8

    // The source planes of the fixtures: Y at 16x8, then Cb and Cr at 8x8 (4:2:2) or 8x4 (4:2:0), written as raw
    // bytes and compressed losslessly by opj_compress of OpenJPEG 2.5.4:
    //   opj_compress -i ybr422.raw -o ybr422.j2k -F 16,8,3,8,u@1x1:2x1:2x1 -mct 0 -n 3
    //   opj_compress -i ybr420.raw -o ybr420.j2k -F 16,8,3,8,u@1x1:2x2:2x2 -mct 0 -n 3
    private static func luma(_ x: Int, _ row: Int) -> UInt8 { UInt8(16 + (x * 13 + row * 29) % 220) }
    private static func blueChroma(_ x: Int, _ row: Int) -> UInt8 { UInt8(64 + (x * 23 + row * 7) % 128) }
    private static func redChroma(_ x: Int, _ row: Int) -> UInt8 { UInt8(200 - (x * 17 + row * 11) % 128) }

    private static let codestream422 = Data(base64Encoded:
        "/0//UQAvAAAAAAAQAAAACAAAAAAAAAAAAAAAEAAAAAgAAAAAAAAAAAADBwEBBwIBBwIB/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/ZAAlAA" +
        "FDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAEVAAH/k8+0KAZK69qaB3Ffi0/PtBQHzuuEL8+0FAUhOFDbw+oIn4BU" +
        "fgFAFvDTdI13Sl8QnH18CtV511g6FvzgpjcUMVqsz8faCw+oEh9oKA5ES2dGCwaI0QtCCzGfx9oLD6gWPwBQD5bGWb8L/h4SjRB69mYvx9ovPw" +
        "Fo/ARAGcNpP6mlrIJI3RU25AmMD1Jom28Dyw8anwbUh28hzc6POduIZCBfsEg9K6JwNjFZC9HxMwwb/tkF1AGvSl/H2h0PqCofaDAc/Y+H3MHI" +
        "QK8Qz80Lfx5/x8cnyKQ+m5cdS45qdfjH2hcPqDY/AHAg4h6zftBarEj1Gx3MZ4r0GQdlZJtH3T8Z4V2EgLJx/9k="
    )!

    private static let codestream420 = Data(base64Encoded:
        "/0//UQAvAAAAAAAQAAAACAAAAAAAAAAAAAAAEAAAAAgAAAAAAAAAAAADBwEBBwICBwIC/1IADAAAAAEAAgQEAAH/XAAKQEBISFBISFD/ZAAlAA" +
        "FDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAADkAAH/k8+0KAZK69qaB3Ffi0/H1AYFYNfH1AYDg1/D6gifgFR+AUAW" +
        "8NN0jXdKXxCcfXwK1XnXWDoW/OCmNxQxWqzPx9oHB84KB84IDE53As8En8B8IUHzgoPqAwwjBdYLOcfH2i8/AWj8BEAZw2k/qaWsgkjdFTbkCY" +
        "wPUmibbwPLDxqfBtSHbyHNzo8524hkIF+wSD0ronA2MVkL0fEzDBv+2QXUAa9KX8faDQfOGh9oEBHmai4bYRGPHn2INxHmx9oNH2g8fgCAGFRf" +
        "a9R/GFP10jbsfxjPZA//2Q=="
    )!

    func test_ybrFull422Codestream_decodesToRGBAndIsMarkedLossy() async throws {
        let object = try Self.object(codestream: Self.codestream422, photometric: "YBR_FULL_422")
        let decoder = try DCMDecoder(data: object)
        let frame = try await DicomDecodedFrameReader(decoder: decoder).frame(at: 0)

        // Every pixel carries its own Y and the Cb and Cr of its horizontal pair.
        var triplets: [UInt8] = []
        var rgb: [UInt8] = []
        for row in 0..<Self.height {
            for x in 0..<Self.width {
                let sample = (Self.luma(x, row), Self.blueChroma(x / 2, row), Self.redChroma(x / 2, row))
                triplets += [sample.0, sample.1, sample.2]
                let colour = DCMDecoder.ybrToRgb(y: sample.0, cb: sample.1, cr: sample.2)
                rgb += [colour.0, colour.1, colour.2]
            }
        }
        guard case .rgb8(let samples) = frame.pixels else { return XCTFail("expected three 8-bit samples per pixel") }
        XCTAssertEqual(samples, triplets)
        XCTAssertEqual(try decoder.displayRGB8(decodedFrame: frame), Data(rgb))
        XCTAssertEqual(frame.metadata.photometricInterpretation, "YBR_FULL_422")
        XCTAssertTrue(frame.metadata.isLossy, "halved chroma is a loss, whatever the transfer syntax")

        let dataBacked = try await DicomDecodedFrameReader(decoder: decoder).dataBackedFrame(at: 0)
        XCTAssertEqual(dataBacked.pixels.data, Data(triplets))
        XCTAssertTrue(dataBacked.metadata.isLossy)
    }

    /// Issue #3846: a native file written from JPEG 2000 frames under a YBR label takes the label of the decoded samples:
    /// YBR_FULL when the codestream applies no colour transform, RGB when it does.
    func test_decompression_labelsTheSamplesAsTheCodestreamLeavesThem() async throws {
        let plain = try Self.object(codestream: Self.codestream422, photometric: "YBR_FULL_422")
        let descriptor = DicomCompressedFrameDescriptor(
            transferSyntaxUID: DicomTransferSyntax.jpeg2000Lossless.rawValue, rows: Self.height, columns: Self.width,
            bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0, samplesPerPixel: 3,
            photometricInterpretation: "RGB", planarConfiguration: 0)
        let rgb = Data((0..<(Self.width * Self.height * 3)).map { UInt8($0 * 7 % 251) })
        let transformed = try await DicomJ2KSwiftBackend().encode(DicomFrameEncodeRequest(
            frame: DicomCodecDecodedFrame(buffer: .owned(rgb), width: Self.width, height: Self.height, bitsPerSample: 8, componentCount: 3),
            descriptor: descriptor, targetTransferSyntaxUID: DicomTransferSyntax.jpeg2000Lossless.rawValue, intent: .reversible))
        let mislabelled = try Self.object(codestream: transformed, photometric: "YBR_FULL")

        for (source, expected) in [(plain, "YBR_FULL"), (mislabelled, "RGB")] {
            let stored = try await DicomDecodedFrameReader(decoder: DCMDecoder(data: source)).frame(at: 0).storedSampleData()
            let output = try DCMDecoder(data: try await DicomTranscoder().transcode(
                source, to: .explicitVRLittleEndian, intent: .reversible))
            XCTAssertEqual(output.photometricInterpretation, expected)
            let written = try await DicomDecodedFrameReader(decoder: output).frame(at: 0).storedSampleData()
            XCTAssertEqual(written, stored)
        }
    }

    func test_otherSubsamplingShapes_keepTheirRefusal() async throws {
        let cases: [(String, Data, String, String)] = [
            ("4:2:0", Self.codestream420, "YBR_FULL_422", "component 1 is subsampled 2x2"),
            ("4:2:2 under RGB", Self.codestream422, "RGB", "component 1 is subsampled 2x1"),
            ("4:2:2 under YBR_FULL", Self.codestream422, "YBR_FULL", "component 1 is subsampled 2x1")
        ]
        for (label, codestream, photometric, expected) in cases {
            let request = DicomFrameDecodeRequest(
                frameData: codestream,
                descriptor: DicomCompressedFrameDescriptor(
                    transferSyntaxUID: DicomTransferSyntax.jpeg2000Lossless.rawValue, rows: Self.height, columns: Self.width,
                    bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0, samplesPerPixel: 3,
                    photometricInterpretation: photometric, planarConfiguration: 0),
                frameIndex: 0)
            do {
                _ = try await DicomJ2KSwiftBackend().decode(request)
                XCTFail("\(label) decoded")
            } catch {
                XCTAssertTrue("\(error)".contains(expected + "; frames hold full-resolution samples only"), "\(label): \(error)")
            }
        }
    }

    func test_isLossy_followsTheSyntaxAndThePhotometricInterpretation() throws {
        let native = try DCMDecoder(data: Self.object(codestream: nil, photometric: "RGB"))
        XCTAssertFalse(try DicomDecodedFrameReader(decoder: native).frame(at: 0).metadata.isLossy)
    }

    // MARK: - Fixtures

    /// A 16x8 colour object: JPEG 2000 Lossless around `codestream`, or native RGB when it is nil.
    private static func object(codestream: Data?, photometric: String) throws -> Data {
        func str(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value])) }
        func num(_ tag: DicomTag, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value])) }
        var dataSet = DicomDataSet(elements: [
            str(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.7"), str(.sopInstanceUID, .UI, "2.25.33280001"),
            str(.studyInstanceUID, .UI, "2.25.33280002"), str(.seriesInstanceUID, .UI, "2.25.33280003"), str(.modality, .CS, "OT"),
            num(.samplesPerPixel, 3), str(.photometricInterpretation, .CS, photometric), num(.planarConfiguration, 0),
            num(.rows, UInt(height)), num(.columns, UInt(width)), num(.bitsAllocated, 8), num(.bitsStored, 8), num(.highBit, 7),
            num(.pixelRepresentation, 0)
        ])
        guard let codestream else {
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data(count: width * height * 3))))
            return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .explicitVRLittleEndian))
        }
        let fragment = codestream.count.isMultiple(of: 2) ? codestream : codestream + Data([0])
        DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: try DicomTranscoder.encapsulate(fragments: [fragment]))
        return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .jpeg2000Lossless))
    }
}
