//
//  DicomEncapsulatedUncompressedTests.swift
//  DicomCoreTests
//
//  #3348: Encapsulated Uncompressed Explicit VR Little Endian (`1.2.840.10008.1.2.1.98`): the registry entry,
//  the decode against the native twin and the transcoder routes to and from native.
//

import Foundation
import XCTest
@testable import DicomCore

/// #3348: Encapsulated Uncompressed Explicit VR Little Endian (`1.2.840.10008.1.2.1.98`).
final class DicomEncapsulatedUncompressedTests: XCTestCase {
    private static let syntax = DicomTransferSyntax.encapsulatedUncompressedExplicitVRLittleEndian

    func test_registry_describesExplicitLittleEndianWithEncapsulatedUncompressedPixelData() throws {
        XCTAssertEqual(DicomTransferSyntax(uid: "1.2.840.10008.1.2.1.98"), Self.syntax)
        XCTAssertTrue(Self.syntax.isExplicitVR)
        XCTAssertFalse(Self.syntax.isBigEndian)
        XCTAssertFalse(Self.syntax.isCompressed)
        XCTAssertFalse(Self.syntax.usesDataSetDeflate)
        let entry = try XCTUnwrap(DicomTransferSyntaxRegistry.standard.entry(for: Self.syntax))
        XCTAssertEqual(entry.compression, .none)
        XCTAssertFalse(entry.isCompressed)
        XCTAssertTrue(entry.isEncapsulated)
        XCTAssertEqual(entry.fragmentation, .encapsulatedFragments)
        XCTAssertEqual(entry.decoderSupport, .supported)
        XCTAssertEqual(entry.encoderSupport, .supported)
    }

    func test_frameCodec_padsOddFramesAndRefusesAFragmentOfAnotherLength() throws {
        let odd = Data([1, 2, 3])
        let fragment = DicomEncapsulatedUncompressedFrameCodec.encodeFrame(odd)
        XCTAssertEqual(fragment, Data([1, 2, 3, 0]))
        XCTAssertEqual(try DicomEncapsulatedUncompressedFrameCodec.decodeFrame(fragment, expectedByteCount: 3), odd)
        XCTAssertEqual(DicomEncapsulatedUncompressedFrameCodec.encodeFrame(Data([1, 2])), Data([1, 2]))
        XCTAssertThrowsError(try DicomEncapsulatedUncompressedFrameCodec.decodeFrame(Data([1, 2]), expectedByteCount: 3)) { error in
            XCTAssertEqual(error as? DicomEncapsulatedUncompressedFrameError, .fragmentLengthMismatch(expected: 4, actual: 2))
        }
        XCTAssertThrowsError(try DicomEncapsulatedUncompressedFrameCodec.decodeFrame(Data(count: 6), expectedByteCount: 4))
    }

    func test_encapsulatedObject_decodesToTheSamplesOfItsNativeTwin() throws {
        let cases: [(String, Fixture)] = [
            ("gray16-signed", try fixture(frames: 3)),
            ("gray8-odd-frame-bytes", try fixture(rows: 3, columns: 5, frames: 3, bits: 8, signed: false)),
            ("gray8-single-odd-frame", try fixture(rows: 3, columns: 3, frames: 1, bits: 8, signed: false)),
            ("rgb8", try fixture(frames: 2, samples: 3, bits: 8, signed: false, photometric: "RGB", planar: 0)),
            ("rgb8-planar1", try fixture(frames: 2, samples: 3, bits: 8, signed: false, photometric: "RGB", planar: 1))
        ]
        for (label, fixture) in cases {
            let encapsulated = try encapsulatedObject(fragments: (0..<fixture.frames).map { index in
                let frame = fixture.frame(index)
                return frame.count.isMultiple(of: 2) ? frame : frame + Data([0])
            }, template: fixture.object)
            let decoder = try DCMDecoder(data: encapsulated)
            XCTAssertEqual(decoder.info(for: .transferSyntaxUID), Self.syntax.rawValue, label)
            XCTAssertEqual(try decodedFrames(encapsulated), try decodedFrames(fixture.object), "\(label): same samples as the native twin")
            let reader = DicomDecodedFrameReader(decoder: decoder), twin = DicomDecodedFrameReader(decoder: try DCMDecoder(data: fixture.object))
            for index in 0..<fixture.frames {
                let frame = try reader.dataBackedFrame(at: index).pixels, expected = try twin.dataBackedFrame(at: index).pixels
                XCTAssertEqual(frame.data, expected.data, "\(label): Data-backed frame \(index)")
                XCTAssertEqual(frame.format, expected.format, "\(label): frame \(index) layout")
            }
        }
    }

    func test_transcoder_convertsToAndFromNative() async throws {
        let transcoder = DicomTranscoder()
        let cases: [(String, Fixture)] = [
            ("gray16-signed", try fixture(frames: 3)),
            ("gray8-odd-frame-bytes", try fixture(rows: 3, columns: 5, frames: 3, bits: 8, signed: false)),
            ("rgb8-planar1", try fixture(frames: 2, samples: 3, bits: 8, signed: false, photometric: "RGB", planar: 1))
        ]
        for (label, fixture) in cases {
            let out = try transcoder.transcode(fixture.object, to: Self.syntax)
            let decoder = try DCMDecoder(data: out)
            XCTAssertEqual(decoder.info(for: .transferSyntaxUID), Self.syntax.rawValue, label)
            XCTAssertEqual(decoder.info(for: .sopInstanceUID), "2.25.33480001", "\(label): reversible keeps identity")
            XCTAssertEqual(decoder.info(for: .photometricInterpretation), fixture.photometric, label)
            XCTAssertEqual(decoder.intValue(for: .planarConfiguration), fixture.planar, label)
            let reader = try decoder.makeEncapsulatedPixelFrameReader()
            XCTAssertEqual(reader.frameCount, fixture.frames, label)
            for index in 0..<fixture.frames {
                let fragment = try reader.frameData(at: index)
                XCTAssertTrue(fragment.count.isMultiple(of: 2), "\(label): fragment \(index) is even")
                XCTAssertEqual(fragment.prefix(fixture.frame(index).count), fixture.frame(index), "\(label): fragment \(index) is the native frame")
            }
            XCTAssertEqual(try decodedFrames(out), try decodedFrames(fixture.object), label)
            let asyncOut = try await transcoder.transcode(fixture.object, to: Self.syntax, intent: .reversible)
            XCTAssertEqual(asyncOut, out, "\(label): async and sync produce the same object")
            for destination in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
                let back = try await transcoder.transcode(out, to: destination, intent: .reversible)
                XCTAssertEqual(back, try transcoder.transcode(out, to: destination), "\(label) → \(destination): sync equals async")
                XCTAssertEqual(try DCMDecoder(data: back).info(for: .transferSyntaxUID), destination.rawValue, label)
                XCTAssertEqual(try nativePixelBytes(back), fixture.pixels, "\(label) → \(destination): exact native bytes")
            }
        }
    }

    /// Issue #3362: the DICOMweb frame retrieval serves the frames of an encapsulated uncompressed object as the
    /// uncompressed bulk data its native twin gives: the same bytes under Explicit VR Little Endian, without the pad.
    func test_webFrameRetrieval_servesTheNativeFrameBytesOfItsNativeTwin() throws {
        let cases: [(String, Fixture)] = [
            ("gray16-signed", try fixture(frames: 3)),
            ("gray8-odd-frame-bytes", try fixture(rows: 3, columns: 5, frames: 3, bits: 8, signed: false))
        ]
        let accept = "multipart/related; type=\"application/octet-stream\"; transfer-syntax=*"
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1/dicom-web/studies/2.25.33480002/series/2.25.33480003/instances/2.25.33480001/frames/1,3"))
        let frames = try DicomWebFrameList(pathComponent: "1,3", maximumLength: 64, maximumCount: 8)
        for (label, fixture) in cases {
            let encapsulated = try DicomTranscoder().transcode(fixture.object, to: Self.syntax)
            func retrieve(_ object: Data, _ syntax: DicomTransferSyntax) throws -> DicomWebHTTPResponse {
                try DicomWebFrameRetrievalService(maximumResponseBytes: 1 << 20).retrieve(
                    instance: DicomWebStoredInstance(dataSet: try DCMDecoder(data: object).dataSet, part10Data: object,
                                                     studyInstanceUID: "2.25.33480002", seriesInstanceUID: "2.25.33480003",
                                                     sopInstanceUID: "2.25.33480001", sopClassUID: "1.2.840.10008.5.1.4.1.1.7",
                                                     transferSyntax: syntax),
                    frames: frames, accept: accept, requestURL: url)
            }
            let native = try retrieve(fixture.object, .explicitVRLittleEndian)
            let response = try retrieve(encapsulated, Self.syntax)
            XCTAssertEqual(response.statusCode, 200, label)
            let contentType = try XCTUnwrap(response.headers["Content-Type"])
            XCTAssertTrue(contentType.contains("transfer-syntax=1.2.840.10008.1.2.1") && !contentType.contains(Self.syntax.rawValue),
                          "\(label): \(contentType)")
            func withoutBoundary(_ response: DicomWebHTTPResponse) throws -> Data {
                let type = try XCTUnwrap(response.headers["Content-Type"])
                let boundary = try XCTUnwrap(type.range(of: "boundary=").map { type[$0.upperBound...].prefix { $0 != ";" && $0 != "\"" } })
                var body = response.body
                while let range = body.range(of: Data(boundary.utf8)) { body.removeSubrange(range) }
                return body
            }
            XCTAssertEqual(try withoutBoundary(response), try withoutBoundary(native), "\(label): same parts as the native twin")
            XCTAssertNotNil(response.body.range(of: fixture.frame(0) + fixture.frame(2)), "\(label): frames 1 and 3, unpadded")
        }
    }

    /// Issue #3362: the instance validator checks every fragment against the native frame length instead of
    /// recording that it has no rule for the syntax.
    func test_instanceValidator_checksEveryFragmentAgainstTheNativeFrameLength() throws {
        let fixture = try fixture(rows: 3, columns: 5, frames: 3, bits: 8, signed: false)
        let valid = try DicomTranscoder().transcode(fixture.object, to: Self.syntax)
        let report = try DicomInstanceValidator.validate(valid)
        XCTAssertFalse(report.diagnostics.contains { $0.code == .codestreamRuleUnavailable }, "\(report.diagnostics)")
        XCTAssertFalse(report.diagnostics.contains { $0.severity == .error && [.codestream, .pixelsAndGeometry, .structure].contains($0.layer) },
                       "\(report.diagnostics)")

        let fragments = try (0..<3).map { try DCMDecoder(data: valid).makeEncapsulatedPixelFrameReader().frameData(at: $0) }
        let short = try encapsulatedObject(fragments: [fragments[0], Data(fragments[1].dropLast(2)), fragments[2]], template: fixture.object)
        let shortReport = try DicomInstanceValidator.validate(short)
        XCTAssertTrue(shortReport.diagnostics.contains {
            $0.code == .pixelMetadataContradiction && $0.severity == .error && $0.path.contains(.frame(1))
        }, "\(shortReport.diagnostics)")
        XCTAssertFalse(shortReport.diagnostics.contains { $0.severity == .error && $0.path.contains(.frame(0)) })
    }

    // MARK: - Fixtures

    private struct Fixture {
        let object: Data
        let pixels: Data
        let frames: Int
        let photometric: String
        let planar: Int?

        func frame(_ index: Int) -> Data {
            let length = pixels.count / frames
            return pixels.subdata(in: index * length..<(index + 1) * length)
        }
    }

    private func str(_ tag: DicomTag, _ vr: DicomVR, _ values: [String]) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings(values)) }
    private func num(_ tag: DicomTag, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value])) }

    private func fixture(rows: Int = 4, columns: Int = 6, frames: Int, samples: Int = 1, bits: Int = 16, signed: Bool = true,
                         photometric: String = "MONOCHROME2", planar: Int? = nil) throws -> Fixture {
        var pixels = Data()
        let bytesPerSample = bits / 8
        for frame in 0..<frames {
            let planes = planar == 1 ? samples : 1
            for plane in 0..<planes {
                for pixel in 0..<(rows * columns) {
                    for sample in 0..<(planar == 1 ? 1 : samples) {
                        let component = planar == 1 ? plane : sample
                        let raw: Int = pixel < 3 ? -5 : pixel * 97 + component * 1000 - 1000 + frame * 13
                        let value = signed ? raw : abs(raw)
                        for byte in 0..<bytesPerSample { pixels.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
                    }
                }
            }
        }
        let dataSet = DicomDataSet(elements: [
            str(.sopClassUID, .UI, ["1.2.840.10008.5.1.4.1.1.7"]), str(.sopInstanceUID, .UI, ["2.25.33480001"]),
            str(.studyInstanceUID, .UI, ["2.25.33480002"]), str(.seriesInstanceUID, .UI, ["2.25.33480003"]),
            str(.patientName, .PN, ["Encapsulated^Case"]), str(.patientID, .LO, ["E-1"]), str(.modality, .CS, ["OT"]),
            str(.imageType, .CS, ["ORIGINAL", "PRIMARY"]), str(.instanceNumber, .IS, ["1"]), str(.numberOfFrames, .IS, [String(frames)]),
            num(.rows, UInt(rows)), num(.columns, UInt(columns)), num(.samplesPerPixel, UInt(samples)),
            str(.photometricInterpretation, .CS, [photometric]),
            num(.bitsAllocated, UInt(bits)), num(.bitsStored, UInt(bits)), num(.highBit, UInt(bits - 1)),
            num(.pixelRepresentation, signed ? 1 : 0)
        ] + (planar.map { [num(.planarConfiguration, UInt($0))] } ?? []) + [
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: bits > 8 ? .OW : .OB,
                             value: .bytes(pixels.count.isMultiple(of: 2) ? pixels : pixels + Data([0])))
        ])
        let object = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .explicitVRLittleEndian))
        return Fixture(object: object, pixels: pixels, frames: frames, photometric: photometric, planar: planar)
    }

    private func encapsulatedObject(fragments: [Data], template: Data) throws -> Data {
        var dataSet = try DCMDecoder(data: template).dataSet
        DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: try DicomTranscoder.encapsulate(fragments: fragments))
        return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: Self.syntax))
    }

    private func decodedFrames(_ data: Data) throws -> [Data] {
        let reader = DicomDecodedFrameReader(decoder: try DCMDecoder(data: data))
        return try (0..<max(1, reader.frameCount)).map { index -> Data in
            switch try reader.frame(at: index).pixels {
            case .gray16(let values), .rgb16(let values): return values.withUnsafeBufferPointer { Data(buffer: $0) }
            case .gray8(let values): return Data(values)
            case .rgb8(let values): return Data(values)
            }
        }
    }

    /// The native Pixel Data bytes of every frame (without the trailing pad).
    private func nativePixelBytes(_ data: Data) throws -> Data {
        let decoder = try DCMDecoder(data: data)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)
        let range = try XCTUnwrap(descriptor.byteRange(forFrames: 0..<descriptor.numberOfFrames))
        return decoder.dicomDataSnapshot().subdata(in: range)
    }
}
