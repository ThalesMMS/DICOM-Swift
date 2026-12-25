//
//  DicomJPEGIJGExactnessTests.swift
//  DicomCoreTests
//
//  Lossy JPEG decodes sample for sample as libjpeg-turbo decodes it (issue #3397): the IJG integer
//  inverse DCT, chroma upsampling and YCbCr conversion, on 8- and 12-bit frames, grayscale and
//  colour, sequential and progressive, in the chroma samplings libjpeg writes.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import CryptoKit
import DicomJPEG
import Foundation
import XCTest
@testable import DicomCore

/// Lossy JPEG decodes sample for sample as libjpeg-turbo decodes it (issue #3397): the IJG integer inverse DCT,
/// chroma upsampling and YCbCr conversion, on 8- and 12-bit frames, grayscale and colour, sequential and
/// progressive, in the chroma samplings libjpeg writes.
final class DicomJPEGIJGExactnessTests: XCTestCase {
    /// Smooth structure with sharp edges and deterministic noise, so every coefficient and both clamps are exercised.
    private static func samples(_ width: Int, _ height: Int, components: Int, bits: Int, seed: UInt64) -> [UInt16] {
        let maximum = (1 << bits) - 1
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        var values: [UInt16] = []
        values.reserveCapacity(width * height * components)
        for y in 0..<height {
            for x in 0..<width {
                for component in 0..<components {
                    state ^= state << 13; state ^= state >> 7; state ^= state << 17
                    let noise = Int(state % 61) - 30
                    let ramp = (x * (component + 2) * maximum) / max(1, 3 * width) + (y * maximum) / max(1, 2 * height)
                    let edge = (x / 5 + y / 7 + component).isMultiple(of: 2) ? maximum / 3 : 0
                    values.append(UInt16(min(max(ramp + edge + noise * (maximum / 255), 0), maximum)))
                }
            }
        }
        return values
    }

    private static func own(_ jpeg: Data, components: Int, bits: Int) throws -> [UInt16] {
        let image = try JLIDecoder().decode(from: [UInt8](jpeg), configuration: JLIDecoderConfiguration(
            outputPixelFormat: bits > 8 ? .uint16 : .uint8, outputColorModel: components == 3 ? .rgb : .grayscale))
        if bits <= 8 { return image.data.map(UInt16.init) }
        return stride(from: 0, to: image.data.count, by: 2).map { UInt16(image.data[$0]) | UInt16(image.data[$0 + 1]) << 8 }
    }

    private func assertExact(width: Int, height: Int, components: Int, bits: Int, arguments: [String], seed: UInt64,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let label = "\(width)x\(height)x\(components) \(bits)-bit \(arguments.joined(separator: " "))"
        let source = Self.samples(width, height, components: components, bits: bits, seed: seed)
        let jpeg = try LibjpegTurboOracle.encode(source, width: width, height: height, components: components, precision: bits,
                                                 arguments: arguments)
        let reference = try LibjpegTurboOracle.decode(jpeg)
        let decoded = try Self.own(jpeg, components: components, bits: bits)
        XCTAssertEqual(decoded.count, reference.count, label, file: file, line: line)
        let differing = zip(decoded, reference).filter { $0 != $1 }.count
        let largest = zip(decoded, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertEqual(differing, 0, "\(label): \(differing) samples differ from libjpeg-turbo, by up to \(largest)", file: file, line: line)
    }

    func test_grayscaleFrames_ofEightAndTwelveBits_equalLibjpegTurbo() throws {
        var seed: UInt64 = 1
        for bits in [8, 12] {
            for (width, height) in [(64, 48), (67, 45), (7, 5), (1, 1)] {
                for quality in ["35", "75", "95", "100"] {
                    for mode in [[], ["-progressive"]] {
                        seed += 1
                        try assertExact(width: width, height: height, components: 1, bits: bits,
                                        arguments: ["-quality", quality] + mode, seed: seed)
                    }
                }
            }
        }
    }

    func test_colourFrames_inEverySamplingLibjpegWrites_equalLibjpegTurbo() throws {
        var seed: UInt64 = 100
        // 1x1 = 4:4:4, 2x1 = 4:2:2, 2x2 = 4:2:0, 1x2 = 4:4:0, 4x1 = 4:1:1. The last four subsample the first component
        // (issue #4062).
        for bits in [8, 12] {
            for sampling in ["1x1", "2x1", "2x2", "1x2", "4x1", "1x1,2x1,1x1", "1x1,2x2,2x2", "2x1,1x2,1x2", "1x1,1x3,1x1"] {
                for (width, height) in [(64, 48), (67, 45), (5, 3), (3, 2)] {
                    for mode in [["-quality", "80"], ["-quality", "95", "-progressive"]] {
                        seed += 1
                        try assertExact(width: width, height: height, components: 3, bits: bits,
                                        arguments: ["-sample", sampling] + mode, seed: seed)
                    }
                }
            }
        }
    }

    /// 12-bit DCT colour reaches the caller as 16-bit RGB through the DICOM frame path, under the Extended syntax and
    /// the retired progressive ones, whether the label says YBR or RGB.
    func test_twelveBitColourFrames_throughTheFrameReader_areRGB16EqualToLibjpegTurbo() async throws {
        typealias Fixture = DicomDeepColorTypedFrameTests
        let cases: [(DicomTransferSyntax, String, [String])] = [
            (.jpegExtended, "YBR_FULL", ["-sample", "1x1"]), (.jpegExtended, "YBR_FULL_422", ["-sample", "2x1"]),
            (.jpegExtended, "RGB", ["-rgb"]), (.jpegFullProgression, "YBR_FULL_422", ["-sample", "2x1", "-progressive"])
        ]
        for (syntax, photometric, arguments) in cases {
            let label = "\(syntax.rawValue) \(photometric)"
            let shape = Fixture.Shape(rows: 21, columns: 34, frames: 1, samples: 3, bitsAllocated: 16, bitsStored: 12,
                                      photometric: photometric, planar: 0)
            let source = Self.samples(shape.columns, shape.rows, components: 3, bits: 12, seed: 21)
            var jpeg = try LibjpegTurboOracle.encode(source, width: shape.columns, height: shape.rows, components: 3, precision: 12,
                                                     arguments: ["-quality", "90"] + arguments)
            let reference = try LibjpegTurboOracle.decode(jpeg)
            if jpeg.count % 2 == 1 { jpeg.append(0) }

            let decision = DicomCodecCapabilities.resolve(DicomCodecCapabilityRequest(operation: .decode, descriptor: DicomCompressedFrameDescriptor(
                transferSyntaxUID: syntax.rawValue, rows: shape.rows, columns: shape.columns, bitsAllocated: 16, bitsStored: 12,
                highBit: 11, pixelRepresentation: 0, samplesPerPixel: 3, photometricInterpretation: photometric,
                planarConfiguration: 0)), environment: [:])
            XCTAssertTrue(decision.canExecute, "\(label): \(decision.reason ?? "")")

            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [jpeg], syntax: syntax)))
            let execution = try await reader.frameExecution(at: 0)
            XCTAssertEqual(execution.frame.pixels, .rgb16(interleaved: reference), label)
            XCTAssertEqual(execution.frame.metadata.bitsStored, 12, label)
            XCTAssertEqual(try Fixture.syncFrame(reader, 0).pixels, .rgb16(interleaved: reference), "synchronous legacy path, \(label)")
        }
    }

    /// 12-bit colour is decoded, never written: PS3.5 Table 8.2.1-1 has no three-sample entry above JPEG Baseline.
    func test_twelveBitColour_isNotEncodable() {
        let decision = DicomCodecCapabilities.resolve(DicomCodecCapabilityRequest(operation: .encode, descriptor: DicomCompressedFrameDescriptor(
            transferSyntaxUID: DicomTransferSyntax.jpegExtended.rawValue, rows: 8, columns: 8, bitsAllocated: 16, bitsStored: 12,
            highBit: 11, pixelRepresentation: 0, samplesPerPixel: 3, photometricInterpretation: "YBR_FULL_422",
            planarConfiguration: 0)), environment: [:])
        XCTAssertFalse(decision.canExecute)
    }

    /// Components coded as R, G and B (no colour transform): the planes are the IDCT output.
    func test_rgbCodedColourFrames_equalLibjpegTurbo() throws {
        for bits in [8, 12] {
            let width = 41, height = 23
            let source = Self.samples(width, height, components: 3, bits: bits, seed: 7)
            let jpeg = try LibjpegTurboOracle.encode(source, width: width, height: height, components: 3, precision: bits,
                                                     arguments: ["-rgb", "-quality", "90"])
            let reference = try LibjpegTurboOracle.decode(jpeg)
            let image = try JLIDecoder().decode(from: [UInt8](jpeg), configuration: JLIDecoderConfiguration(
                outputPixelFormat: bits > 8 ? .uint16 : .uint8, outputColorModel: .rgb, appliesColorTransform: false))
            let decoded = bits <= 8 ? image.data.map(UInt16.init)
                : stride(from: 0, to: image.data.count, by: 2).map { UInt16(image.data[$0]) | UInt16(image.data[$0 + 1]) << 8 }
            XCTAssertEqual(decoded, reference, "\(bits)-bit")
        }
    }

    // MARK: - A subsampled first component (issue #4062)

    private static let subsampledWidth = 21, subsampledHeight = 27

    /// Synthetic 21x27 frames whose first component has a smaller sampling factor than another one, written by
    /// `cjpeg -rgb -quality 75 -optimize -sample <sampling>`, with the SHA-256 of the samples `djpeg` (libjpeg-turbo
    /// 3.2.1) decodes: `rgb` from the codestream as it is (Adobe transform 0), `yCbCr` with the transform byte set to 1.
    private static let subsampledFirstComponent: [(sampling: String, jpeg: String, rgb: String, yCbCr: String)] = [
        (sampling: "1x1,2x1,1x1",
            jpeg:
                "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwAIBgYHBgUIBwcHCQkICgwUDQwLCwwZEhMPFB0aHx4dGhwcICQuJyAiLCMcHCg3KSwwMTQ0NB8nOT04MjwuMzQy" +
                "/8AAEQgAGwAVA1IRAEchAEIRAP/EABoAAQACAwEAAAAAAAAAAAAAAAUABwIEBgP/xAAoEAAABQMDAwQDAAAAAAAAAAAAAQIDBCExQRMUIgUGEhEkccEj" +
                "UVL/2gAMA1IARwBCAAA/ANfsRn2blMfQ7CTMvUDyZl6jOV1NW6PlkWlGZ9s3TAJdmc7iBRnqatFPLA4DtZgm5MVCC8UqMvJJUI65G9JmXqBpMy9Rxspa" +
                "t0fyLojw2Sjt/iRb+SBTszncQKsrVop+BUvZLZvs6rnJbZeqTt6ZG7JmXqB5My9R4SoSt0dMi147jxx0Ga8fogU7M53ECjMJWimmBWfYhFs3KY+grJWq" +
                "tQPJWqtQjKab3R8SuLSjEW2bpgEurV53ECrLTeiniVh//9k=",
            rgb: "12a3b796309f773aa058ac9da99f6b5d0f427d817711cd85750d474ba0bdb165",
            yCbCr: "1681b54e00e18c19bbb202b3bce6359338fdcedecd645c2e3e3e7a101f62b71c"),
        (sampling: "1x1,2x2,2x2",
            jpeg:
                "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwAIBgYHBgUIBwcHCQkICgwUDQwLCwwZEhMPFB0aHx4dGhwcICQuJyAiLCMcHCg3KSwwMTQ0NB8nOT04MjwuMzQy" +
                "/8AAEQgAGwAVA1IRAEciAEIiAP/EABkAAAIDAQAAAAAAAAAAAAAAAAAEAgUGB//EACQQAAEDBAEEAwEAAAAAAAAAAAABAgQDEiExIgUTMkEGFFEj/9oA" +
                "DANSAEcAQgAAPwCXw2D9ZGUFS5auEVPXo2EmZvJTyZm8i8mZvJTSZm8jM3qbrl5CTOpuu8ivmvdcoix7rjrsboTvr0+bdfg3Vmc9gZ+rM57A20Xqbu35" +
                "AUMV7u2Bz/4PHSpGc963OanFy5VMeh2TM3kp5MzeQkvdnJTyXuzknNhOuXAkyE67Rs5tKncvFBFlKnd4odUjscsen/R2v1SdWZz2BTVXuv2AlFhO7egN" +
                "LFpU+34oB//Z",
            rgb: "bb6be5ff30153653945b26f039e907698aa66d499f505fb025af2b2d5cf79946",
            yCbCr: "73b501709c437099475f340a01ca67afb99f6aa8126f896eb67946464cebf125"),
        (sampling: "2x1,1x2,1x2",
            jpeg:
                "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwAIBgYHBgUIBwcHCQkICgwUDQwLCwwZEhMPFB0aHx4dGhwcICQuJyAiLCMcHCg3KSwwMTQ0NB8nOT04MjwuMzQy" +
                "/8AAEQgAGwAVA1IhAEcSAEISAP/EABoAAAIDAQEAAAAAAAAAAAAAAAUGAAIHAwT/xAAmEAABAwMEAgEFAAAAAAAAAAACAAEDBAUhERMiMRRBcRIyYZGS" +
                "/9oADANSAEcAQgAAPwABZrMULjK5M7By0070WhWgGq2aAQcXL2/4ymS5VneUv3Ks7yr1VzLyn5e0BqjLyn+U70NiLY+8f0ouZ1nN8pfOs5vlOUNzLZHl" +
                "6QKEy2R+FjthjIpohKQnFyZnZ3fR1p1BRxR07nGAgTaaOLaO2Ve5VneUHuRlnK4VVEXlPj2mWqij8p+LdpooQN4MyH/TqLyHWc3ygxmX1vlDoaItkcek" +
                "zQxR7I8W6X//2Q==",
            rgb: "5d7bf4995497cef0c6d8270e1f206589eeb1e65362bb4f90e15af3773f95ab0f",
            yCbCr: "8a756bfbc1da0b6aa4c303c473b8297637be2b0d18f4abc5018762f84147e689"),
        (sampling: "1x1,1x3,1x1",
            jpeg:
                "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwAIBgYHBgUIBwcHCQkICgwUDQwLCwwZEhMPFB0aHx4dGhwcICQuJyAiLCMcHCg3KSwwMTQ0NB8nOT04MjwuMzQy" +
                "/8AAEQgAGwAVA1IRAEcTAEIRAP/EABkAAAMBAQEAAAAAAAAAAAAAAAAFBgcEA//EACcQAAEDAwIGAgMAAAAAAAAAAAQAAQIDITEFEhMiMjM0QYGxcuHw" +
                "/9oADANSAEcAQgAAPwBNoulCtKD0pzlUZ22s7Wd/XpWBJmbqfJMzdTxJmbrxNJP3Pea0XStPrzg0SaUYUn6pRy386qSTM3U8SZm6nyTM3XFAk/dmatAd" +
                "JC4HcqP8fpVdUznyp+qZz5U/VM58pwKSfw8zWM6B5FH82+01JnK90ITU3qdamH4j/H2yTkzle6ELhh1KjA7CU1Zy35QhOBe2v//Z",
            rgb: "c4cb766f296d12f5b40f242dba375e8ab1f54a8d2870ada2a364260ffd927d6a",
            yCbCr: "e352272bf25a015d4399ddb485d5d4ad7f195c1987df8f1c3708852b670ea15a")
    ]

    /// The codestream of a fixture with its Adobe APP14 transform byte set, which decides between RGB and YCbCr.
    private static func codestream(_ base64: String, adobeTransform: UInt8) throws -> Data {
        var jpeg = try XCTUnwrap(Data(base64Encoded: base64))
        jpeg[try XCTUnwrap(jpeg.range(of: Data("Adobe".utf8))).lowerBound + 11] = adobeTransform
        return jpeg
    }

    private static func rgb8Descriptor(width: Int, height: Int) -> DicomCompressedFrameDescriptor {
        DicomCompressedFrameDescriptor(transferSyntaxUID: DicomTransferSyntax.jpegBaseline.rawValue, rows: height, columns: width,
                                       bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0, samplesPerPixel: 3,
                                       photometricInterpretation: "RGB", planarConfiguration: 0)
    }

    func test_framesWithASubsampledFirstComponent_equalLibjpegInRGBAndYCbCr() throws {
        let descriptor = Self.rgb8Descriptor(width: Self.subsampledWidth, height: Self.subsampledHeight)
        for fixture in Self.subsampledFirstComponent {
            for (transform, expected) in [(UInt8(0), fixture.rgb), (1, fixture.yCbCr)] {
                let frame = try DicomJPEGSwiftBackend.decodeSynchronously(Self.codestream(fixture.jpeg, adobeTransform: transform),
                                                                          descriptor: descriptor)
                let digest = SHA256.hash(data: frame.buffer.data).map { String(format: "%02x", $0) }.joined()
                XCTAssertEqual(digest, expected, "\(fixture.sampling), Adobe transform \(transform)")
            }
        }
    }

    func test_framesWithASubsampledFirstComponent_atReducedScales_followTheFullFrame() throws {
        let width = Self.subsampledWidth, height = Self.subsampledHeight
        let descriptor = Self.rgb8Descriptor(width: width, height: height)
        for fixture in Self.subsampledFirstComponent {
            for transform: UInt8 in [0, 1] {
                let jpeg = try Self.codestream(fixture.jpeg, adobeTransform: transform)
                let full = [UInt8](try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: descriptor).buffer.data)
                for scale in [2, 4, 8] {
                    let label = "\(fixture.sampling), Adobe transform \(transform), scale \(scale)"
                    let reduced = try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: descriptor, scale: scale)
                    XCTAssertEqual(reduced.width, (width + scale - 1) / scale, label)
                    XCTAssertEqual(reduced.height, (height + scale - 1) / scale, label)
                    let samples = [UInt8](reduced.buffer.data)
                    XCTAssertEqual(samples.count, reduced.width * reduced.height * 3, label)
                    // At 1/8 a subsampled plane of this frame keeps two samples a line; above that, the mean distance to the
                    // box average of the full frame shows the planes in register, not merely in bounds.
                    guard scale < 8 else { continue }
                    var distance = 0
                    for y in 0..<reduced.height {
                        for x in 0..<reduced.width {
                            for component in 0..<3 {
                                var sum = 0, count = 0
                                for row in (y * scale)..<min(height, (y + 1) * scale) {
                                    for column in (x * scale)..<min(width, (x + 1) * scale) {
                                        sum += Int(full[(row * width + column) * 3 + component])
                                        count += 1
                                    }
                                }
                                distance += abs(Int(samples[(y * reduced.width + x) * 3 + component]) - sum / count)
                            }
                        }
                    }
                    XCTAssertLessThan(Double(distance) / Double(samples.count), 12, label)
                }
            }
        }
    }

    /// One bit of a sampling byte of an ordinary 4:4:4 frame is enough to make another component the largest one.
    func test_flippedSamplingBitOfAFullResolutionFrame_decodesOrFailsTyped() throws {
        let width = 40, height = 24
        let image = try JLIImage(width: width, height: height, pixelFormat: .uint8, colorModel: .rgb,
                                 data: Self.samples(width, height, components: 3, bits: 8, seed: 4062).map(UInt8.init))
        for colorSpace: JLIEncodingColorSpace in [.yCbCr, .xyb] {
            let jpeg = try JLIEncoder().encode(image, configuration: JLIEncoderConfiguration(chromaSubsampling: .yuv444, colorSpace: colorSpace))
            let sampling = try XCTUnwrap(Data(jpeg).range(of: Data([0xFF, 0xC0]))).lowerBound + 11
            for component in 0..<3 {
                XCTAssertEqual(jpeg[sampling + component * 3], 0x11)
                for bit in 0..<8 {
                    var damaged = jpeg
                    damaged[sampling + component * 3] ^= 1 << UInt8(bit)
                    for scale in [1, 2, 4, 8] {
                        let label = "\(colorSpace), component \(component), bit \(bit), scale \(scale)"
                        do {
                            let decoded = try JLIDecoder().decode(from: damaged, configuration: JLIDecoderConfiguration(scale: scale))
                            XCTAssertEqual(colorSpace, .yCbCr, "\(label): a subsampled XYB component has no reconstruction")
                            XCTAssertEqual(decoded.width, (width + scale - 1) / scale, label)
                            XCTAssertEqual(decoded.height, (height + scale - 1) / scale, label)
                        } catch {
                            XCTAssertTrue(error is JLIError, "\(label): \(error)")
                        }
                    }
                }
            }
        }
    }

    /// The XYB planes are coded at full resolution; a smaller one is an unsupported frame, at every scale.
    func test_xybFrameWithASubsampledComponent_isRefusedTyped() throws {
        let width = 40, height = 24
        let image = try JLIImage(width: width, height: height, pixelFormat: .uint8, colorModel: .rgb,
                                 data: Self.samples(width, height, components: 3, bits: 8, seed: 4062).map(UInt8.init))
        let jpeg = try JLIEncoder().encode(image, configuration: JLIEncoderConfiguration(colorSpace: .xyb))
        let sampling = try XCTUnwrap(Data(jpeg).range(of: Data([0xFF, 0xC0]))).lowerBound + 11
        for scale in [1, 2, 4, 8] {
            let configuration = JLIDecoderConfiguration(scale: scale)
            XCTAssertEqual(try JLIDecoder().decode(from: jpeg, configuration: configuration).width, (width + scale - 1) / scale)
            for component in 0..<3 {
                var subsampled = jpeg
                subsampled[sampling + component * 3] = 0x21
                XCTAssertThrowsError(try JLIDecoder().decode(from: subsampled, configuration: configuration)) { error in
                    guard case JLIError.unsupportedJPEGFeature = error else { return XCTFail("component \(component), scale \(scale): \(error)") }
                }
            }
        }
    }

    // MARK: - Restart intervals that change between scans (issue #3740)

    /// A synthetic 40x33 YCbCr 4:2:0 frame written by `cjpeg -progressive -restart 1 -quality 60`: one MCU row between
    /// restart markers is 3 MCUs in the DC and chroma scans and 5 blocks in the luma ones, and the last DRI is 5.
    private static let restartedProgressiveFrame =
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//" +
        "2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wgARCAAhACgDASIAAhEBAxEB/8QA" +
        "GAABAQEBAQAAAAAAAAAAAAAAAwAEAgX/xAAZAQEBAQADAAAAAAAAAAAAAAAEAgMAAQX/3QAEAAP/2gAMAwEAAhADEAAAAfAVtHO87P3bRtVC/wD/0M2jtoEK" +
        "qstC12a//9HQlH8pVrJ6VaK//8QAGxAAAgMBAQEAAAAAAAAAAAAAAAECERIhMQP/3QAEAAX/2gAIAQEAAQUCjEz3Bjigf//QSFESoSZk/9GMShRKFGj/0oqy" +
        "u0ZMn//T+ZH1EfIH/8QAGhEAAwEAAwAAAAAAAAAAAAAAAAIDARAxQf/dAAQAA//aAAgBAwEBPwFKE6mVP//QRydDKH//0U6E94//xAAgEQACAQMEAwAAAAAA" +
        "AAAAAAAAAQISITEDBBFCIjJR/9oACAECAQE/AYKoa042yePxH//QhNqFsscuLIqP/9GHQh0Nv6H/xAAXEAEBAQEAAAAAAAAAAAAAAAAgEAER/90ABAAF/9oA" +
        "CAEBAAY/Aj//0D//0bzJ/9I//9M//8QAHBAAAgMAAwEAAAAAAAAAAAAAAAERITEQQVGB/9oACAEBAAE/IQRWECEro//QlwqgRtWNOeiJ/9GAraJxSBFXp//S" +
        "Ms/hVwKGC8af/9PXB14Mn//dAAQAA//aAAwDAQACAAMAAAAQZI8//9CgnP8A/9Hzzz//xAAcEQEBAAMAAwEAAAAAAAAAAAABABEhMUFRYbH/2gAIAQMBAT8Q" +
        "E1mR37mDBf/QFfkjt75kxq//0f2uocL/xAAhEQACAAUEAwAAAAAAAAAAAAAAAREhMVHBQWGBoZHw8f/aAAgBAgEBPxA7zWshqKaNm/h//9BLdgJWil5bsvei" +
        "WSlslHt6n//Rq5YMmCmf/8QAHxAAAgICAgMBAAAAAAAAAAAAAREAITFBUXEQYbGR/90ABAAF/9oACAEBAAE/EEmwu44Cq5goQfUeAV8TGdt1P//QTABmDsFw" +
        "omFqPqmdQCIJU//Rrkj8jABWcRMEBLLhqi04CQ8kJ//SpBLcaS4ygNGxvudzv1BoIPTif//T+Ex9jwY+hPrP/9k="

    func test_progressiveFrameWhoseScansHaveDifferentRestartIntervals_equalsLibjpegTurbo() throws {
        let decoded = try Self.own(XCTUnwrap(Data(base64Encoded: Self.restartedProgressiveFrame)), components: 3, bits: 8)
        // The samples `djpeg` (libjpeg-turbo 3.2.1) decodes.
        XCTAssertEqual(SHA256.hash(data: Data(decoded.map(UInt8.init))).map { String(format: "%02x", $0) }.joined(),
                       "63f1bd471886fb5b7607478a2ca1b69871f11940f581f85ad118219bf0dc44f0")
    }

    func test_framesWithRestartIntervals_equalLibjpegTurbo() throws {
        var seed: UInt64 = 3740
        for (components, sampling) in [(3, ["-sample", "2x2"]), (3, ["-sample", "2x1"]), (3, ["-sample", "1x1"]), (1, [])] {
            for restart in ["1", "3", "2B"] {
                for mode in [[], ["-progressive"]] {
                    seed += 1
                    try assertExact(width: 67, height: 45, components: components, bits: 8,
                                    arguments: ["-quality", "85", "-restart", restart] + sampling + mode, seed: seed)
                }
            }
        }
    }

    /// The interval of a lossless scan is the one before it, not one that another DRI sets after it.
    func test_losslessFrame_usesTheRestartIntervalOfItsScan() throws {
        let width = 19, height = 8
        let samples = Self.samples(width, height, components: 1, bits: 8, seed: 3740).map(UInt8.init)
        let image = try JLIImage(width: width, height: height, pixelFormat: .uint8, colorModel: .grayscale, data: samples)
        let jpeg = try JLIEncoder().encode(image, configuration: JLIEncoderConfiguration(restartInterval: 2 * width, lossless: true))
        XCTAssertEqual(try JLIDecoder().decode(from: jpeg).data, samples)
        let laterInterval = Array(jpeg.dropLast(2)) + [0xFF, 0xDD, 0x00, 0x04, 0x00, 0x05] + jpeg.suffix(2)
        XCTAssertEqual(try JLIDecoder().decode(from: laterInterval).data, samples)
    }
}
