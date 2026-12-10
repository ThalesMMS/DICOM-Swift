//
//  DicomJXLDeepColourFrameTests.swift
//  DicomCoreTests
//
//  JPEG XL RGB above 8 bits reaches the caller as 16-bit RGB through the DICOM frame path (issue #3398),
//  under JPEG XL Lossless (.110) and JPEG XL (.112).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXL
import DicomTestSupport
import Foundation
import ImageIO
import XCTest
@testable import DicomCore

/// JPEG XL RGB above 8 bits reaches the caller as 16-bit RGB through the DICOM frame path (issue #3398), under
/// JPEG XL Lossless (.110) and JPEG XL (.112).
final class DicomJXLDeepColourFrameTests: XCTestCase {
    private typealias Fixture = DicomDeepColorTypedFrameTests

    private static func shape(bitsStored: Int, rows: Int = 13, columns: Int = 17) -> Fixture.Shape {
        Fixture.Shape(rows: rows, columns: columns, frames: 1, samples: 3, bitsAllocated: 16, bitsStored: bitsStored,
                      photometric: "RGB", planar: 0)
    }

    /// A reversible Modular codestream written at codec level: the DICOM backend writes no colour above 8 bits.
    private static func losslessStream(_ frame: [UInt16], shape: Fixture.Shape) throws -> Data {
        let pixels = shape.rows * shape.columns
        let planes = (0..<3).map { component in (0..<pixels).map { Int32(frame[$0 * 3 + component]) } }
        var stream = try SpecModularEncoder.encodePlanes(width: shape.columns, height: shape.rows, planes: planes,
                                                         bitsPerSample: UInt32(shape.bitsStored)).codestream
        if stream.count % 2 == 1 { stream.append(0) }
        return stream
    }

    func test_losslessRGBAboveEightBits_underBothSyntaxes_decodesToRGB16Exactly() async throws {
        for syntax in [DicomTransferSyntax.jpegXLLossless, .jpegXL] {
            for bitsStored in [16, 12, 10] {
                let label = "\(syntax.rawValue) \(bitsStored)-bit"
                let shape = Self.shape(bitsStored: bitsStored)
                let frame = Fixture.rgbFrames(shape, seed: UInt32(bitsStored))[0]
                let stream = try Self.losslessStream(frame, shape: shape)
                let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [stream], syntax: syntax)))
                let execution = try await reader.frameExecution(at: 0)
                XCTAssertEqual(execution.frame.pixels, .rgb16(interleaved: frame), label)
                XCTAssertEqual(execution.frame.metadata.bitsStored, bitsStored, label)
                let backed = try await reader.dataBackedFrame(at: 0)
                XCTAssertEqual(backed.pixels.format, .rgb16Interleaved, label)
                XCTAssertEqual(backed.pixels.data, Fixture.littleEndian(frame), label)
            }
        }
    }

    /// The irreversible route of `.112`: a VarDCT codestream of 16-bit RGB decodes to 16-bit RGB, as ImageIO reads it.
    func test_irreversibleRGB16_underJPEGXL_decodesToRGB16AsTheSystemDecoderDoes() async throws {
        let shape = Self.shape(bitsStored: 16, rows: 32, columns: 40)
        var frame: [UInt16] = []
        for y in 0..<shape.rows {
            for x in 0..<shape.columns {
                frame += [UInt16(x * 1_600), UInt16(y * 2_000), UInt16((x + y) * 900)]
            }
        }
        var image = ImageFrame(width: shape.columns, height: shape.rows, channels: 3, pixelType: .uint16, colorSpace: .sRGB)
        image.data = [UInt8](Fixture.littleEndian(frame))
        var stream = try VarDCTBitstreamWriter.encode(frame: image, distance: 0.5, bitsPerSample: 16)
        if stream.count % 2 == 1 { stream.append(0) }
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [stream], syntax: .jpegXL)))
        guard case .rgb16(let decoded) = try await reader.frameExecution(at: 0).frame.pixels else { return XCTFail("not rgb16") }
        XCTAssertEqual(decoded.count, frame.count)
        XCTAssertNotEqual(decoded, frame, "the route is irreversible")
        // The system decoder reads the same codestream to the same picture, within rounding of the lossy pipeline.
        let system = try Self.imageIOSamples(stream, shape: shape)
        let largest = zip(decoded, system).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(largest, 2, "largest difference from ImageIO \(largest)")
        // The lossless-only syntax refuses the same codestream.
        let lossless = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [stream], syntax: .jpegXLLossless)))
        do {
            _ = try await lossless.frameExecution(at: 0)
            XCTFail("a VarDCT frame decoded under JPEG XL Lossless")
        } catch {}
    }

    func test_capabilities_reportRGB16DecodeAsExecutableAndKeepItsEncodingAndOtherColourShapesRefused() {
        func decision(_ syntax: DicomTransferSyntax, stored: Int = 16, signed: Int = 0, photometric: String = "RGB", planar: Int = 0,
                      operation: DicomCodecOperation = .decode) -> DicomCodecDecision {
            DicomCodecCapabilities.resolve(DicomCodecCapabilityRequest(operation: operation, descriptor: DicomCompressedFrameDescriptor(
                transferSyntaxUID: syntax.rawValue, rows: 8, columns: 8, bitsAllocated: 16, bitsStored: stored, highBit: stored - 1,
                pixelRepresentation: signed, samplesPerPixel: 3, photometricInterpretation: photometric,
                planarConfiguration: planar)), environment: [:])
        }
        for syntax in [DicomTransferSyntax.jpegXLLossless, .jpegXL] {
            for stored in [10, 12, 16] {
                let result = decision(syntax, stored: stored)
                XCTAssertTrue(result.canExecute, "\(syntax.rawValue) \(stored)-bit: \(result.reason ?? "")")
            }
            XCTAssertFalse(decision(syntax, operation: .encode).canExecute, "encode \(syntax.rawValue)")
            XCTAssertFalse(decision(syntax, signed: 1).canExecute, "signed colour \(syntax.rawValue)")
            XCTAssertFalse(decision(syntax, photometric: "YBR_FULL").canExecute, "YBR_FULL \(syntax.rawValue)")
            XCTAssertFalse(decision(syntax, planar: 1).canExecute, "planar \(syntax.rawValue)")
            XCTAssertFalse(decision(syntax, stored: 8).canExecute, "8 bits stored in a 16-bit container \(syntax.rawValue)")
        }
        // JPEG recompression (.111) rebuilds 8-bit JPEG only.
        XCTAssertFalse(decision(.jpegXLJPEGRecompression).canExecute)
    }

    func test_rgb16Encoding_isRefusedTyped() async throws {
        let shape = Self.shape(bitsStored: 16, rows: 2, columns: 2)
        let frame = Fixture.rgbFrames(shape, seed: 3)[0]
        let descriptor = DicomCompressedFrameDescriptor(
            transferSyntaxUID: DicomTransferSyntax.jpegXLLossless.rawValue, rows: 2, columns: 2, bitsAllocated: 16, bitsStored: 16,
            highBit: 15, pixelRepresentation: 0, samplesPerPixel: 3, photometricInterpretation: "RGB", planarConfiguration: 0)
        do {
            _ = try await DicomJXLSwiftBackend().encode(DicomFrameEncodeRequest(
                frame: DicomCodecDecodedFrame(buffer: .owned(Fixture.littleEndian(frame)), width: 2, height: 2, bitsPerSample: 16,
                                              componentCount: 3),
                descriptor: descriptor, targetTransferSyntaxUID: descriptor.transferSyntaxUID, intent: .reversible))
            XCTFail("RGB16 was encoded")
        } catch let error as DicomJXLSwiftBackendError {
            guard case .unsupportedShape = error else { return XCTFail("\(error)") }
        }
    }

    /// The system decoder (ImageIO) is an independent reader of the same codestream: it must see the samples the own
    /// decoder delivers.
    func test_losslessRGB16Stream_isReadTheSameByImageIO() async throws {
        let shape = Self.shape(bitsStored: 16)
        let frame = Fixture.rgbFrames(shape, seed: 5)[0]
        let stream = try Self.losslessStream(frame, shape: shape)
        let system = try Self.imageIOSamples(stream, shape: shape)
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [stream], syntax: .jpegXLLossless)))
        let execution = try await reader.frameExecution(at: 0)
        XCTAssertEqual(execution.frame.pixels, .rgb16(interleaved: system))
    }

    /// The 16-bit RGB samples ImageIO decodes from a JPEG XL codestream; skips where it does not deliver them.
    private static func imageIOSamples(_ stream: Data, shape: Fixture.Shape) throws -> [UInt16] {
        guard let source = CGImageSourceCreateWithData(stream as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw XCTSkip("ImageIO does not decode JPEG XL on this system")
        }
        guard image.bitsPerComponent == 16, image.width == shape.columns, image.height == shape.rows,
              let data = image.dataProvider?.data as Data? else {
            throw XCTSkip("ImageIO did not deliver the 16-bit samples of the JPEG XL image")
        }
        let samplesPerPixel = image.bitsPerPixel / 16
        let bigEndian = image.byteOrderInfo == .order16Big || image.byteOrderInfo == .orderDefault
        var system: [UInt16] = []
        for row in 0..<shape.rows {
            for column in 0..<shape.columns {
                for component in 0..<3 {
                    let offset = row * image.bytesPerRow + (column * samplesPerPixel + component) * 2
                    let first = UInt16(data[data.startIndex + offset]), second = UInt16(data[data.startIndex + offset + 1])
                    system.append(bigEndian ? first << 8 | second : second << 8 | first)
                }
            }
        }
        return system
    }

#if os(macOS)
    // MARK: - libjxl, out of process (cjxl and djxl, where installed)

    /// Lossless RGB of 16 and 12 bits, both ways: cjxl writes the frame the DICOM frame path reads back exactly
    /// under `.110` and `.112`, as djxl does; djxl reads the own codestream as it was written.
    func test_libjxlLosslessRGBAboveEightBits_underBothSyntaxes_decodesToRGB16ExactlyBothWays() async throws {
        let tools = try LibjxlTools()
        defer { tools.remove() }
        for bitsStored in [16, 12] {
            let shape = Self.shape(bitsStored: bitsStored)
            let frame = Fixture.rgbFrames(shape, seed: UInt32(bitsStored) + 9)[0]
            let coded = try tools.encode(frame, shape: shape, distance: 0)
            XCTAssertEqual(coded.reference, frame, "djxl \(bitsStored)-bit")
            for syntax in [DicomTransferSyntax.jpegXLLossless, .jpegXL] {
                let label = "cjxl \(syntax.rawValue) \(bitsStored)-bit"
                let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [coded.stream], syntax: syntax)))
                let execution = try await reader.frameExecution(at: 0)
                XCTAssertEqual(execution.frame.pixels, .rgb16(interleaved: frame), label)
                XCTAssertEqual(execution.frame.metadata.bitsStored, bitsStored, label)
            }
            let own = try SpecModularEncoder.encodePlanes(
                width: shape.columns, height: shape.rows,
                planes: (0..<3).map { component in (0..<shape.rows * shape.columns).map { Int32(frame[$0 * 3 + component]) } },
                bitsPerSample: UInt32(bitsStored)).codestream
            XCTAssertEqual(try tools.decode(own, shape: shape), frame, "djxl reads the own \(bitsStored)-bit codestream as written")
        }
    }

    /// The irreversible route of `.112` on a libjxl VarDCT codestream of 16-bit RGB: 16-bit RGB within two codes (of
    /// 65535) of djxl. Two decoders of one lossy codestream differ only by the rounding order of the floating-point
    /// reconstruction; two codes is the bound the codec holds against djxl on every profile deeper than 8 bits
    /// (`JPEGXLVarDCTCodecTests`), about 0.003% of full scale.
    func test_libjxlIrreversibleRGB16_underJPEGXL_decodesToRGB16WithinTwoCodesOfDjxl() async throws {
        let tools = try LibjxlTools()
        defer { tools.remove() }
        let shape = Self.shape(bitsStored: 16, rows: 96, columns: 120)
        let frame = Self.picture(shape)
        for distance in [1.0, 3.0] {
            let coded = try tools.encode(frame, shape: shape, distance: distance)
            XCTAssertNotEqual(coded.reference, frame, "distance \(distance) is irreversible")
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [coded.stream], syntax: .jpegXL)))
            guard case .rgb16(let decoded) = try await reader.frameExecution(at: 0).frame.pixels else { return XCTFail("not rgb16") }
            XCTAssertEqual(decoded.count, coded.reference.count)
            let largest = zip(decoded, coded.reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
            print("JPEGXL_RGB16_FRAME_PATH distance \(distance): largest difference from djxl \(largest) of 65535")
            XCTAssertLessThanOrEqual(largest, 2, "distance \(distance): largest difference from djxl \(largest)")
            // The lossless-only syntax refuses the same codestream.
            let lossless = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [coded.stream], syntax: .jpegXLLossless)))
            do {
                _ = try await lossless.frameExecution(at: 0)
                XCTFail("a libjxl VarDCT frame decoded under JPEG XL Lossless")
            } catch {}
        }
    }

    /// RGB of 8 bits is unchanged: still 8-bit RGB, exact against libjxl when lossless and within one code of djxl
    /// on the irreversible route (the 8-bit bound of `JPEGXLVarDCTCodecTests`).
    func test_libjxlRGB8_underBothSyntaxes_staysRGB8() async throws {
        let tools = try LibjxlTools()
        defer { tools.remove() }
        var shape = Self.shape(bitsStored: 8, rows: 96, columns: 120)
        shape.bitsAllocated = 8
        let frame = Self.picture(shape)
        let coded = try tools.encode(frame, shape: shape, distance: 0)
        XCTAssertEqual(coded.reference, frame, "djxl 8-bit")
        for syntax in [DicomTransferSyntax.jpegXLLossless, .jpegXL] {
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [coded.stream], syntax: syntax)))
            let execution = try await reader.frameExecution(at: 0)
            XCTAssertEqual(execution.frame.pixels, .rgb8(interleaved: frame.map { UInt8($0) }), syntax.rawValue)
            let backed = try await reader.dataBackedFrame(at: 0)
            XCTAssertEqual(backed.pixels.format, .rgb8Interleaved, syntax.rawValue)
        }
        let lossy = try tools.encode(frame, shape: shape, distance: 1)
        let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [lossy.stream], syntax: .jpegXL)))
        guard case .rgb8(let decoded) = try await reader.frameExecution(at: 0).frame.pixels else { return XCTFail("not rgb8") }
        let largest = zip(decoded, lossy.reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(largest, 1, "largest difference from djxl \(largest)")
    }

    /// A smooth picture with a little texture, at the full scale of the shape: what an irreversible encoder is for.
    private static func picture(_ shape: Fixture.Shape) -> [UInt16] {
        let scale = Double((1 << shape.bitsStored) - 1)
        var state: UInt32 = 0x2545_F491
        var frame: [UInt16] = []
        frame.reserveCapacity(shape.rows * shape.columns * 3)
        for y in 0..<shape.rows {
            for x in 0..<shape.columns {
                let u = Double(x) / Double(shape.columns - 1), v = Double(y) / Double(shape.rows - 1)
                for value in [u, v, 0.5 + 0.5 * sin(6 * u) * cos(5 * v)] {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    let noise = (Double(state >> 16) / 65_535 - 0.5) * 0.02
                    frame.append(UInt16(min(max((value * 0.9 + 0.05 + noise) * scale, 0), scale).rounded()))
                }
            }
        }
        return frame
    }

    /// cjxl and djxl of libjxl, run out of process on files of a temporary directory.
    private struct LibjxlTools {
        let cjxl: String
        let djxl: String
        let directory: URL

        init() throws {
            cjxl = try DicomTestRuntimePreflight.requireExecutable(.libjxlTools, named: "cjxl")
            djxl = try DicomTestRuntimePreflight.requireExecutable(.libjxlTools, named: "djxl")
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }

        /// The bare codestream cjxl writes for the frame at the distance (0 is lossless), padded to even length as a
        /// DICOM fragment, and the samples djxl reads back from it.
        func encode(_ frame: [UInt16], shape: Fixture.Shape, distance: Double) throws -> (stream: Data, reference: [UInt16]) {
            let name = UUID().uuidString
            let input = directory.appendingPathComponent(name + ".ppm"), coded = directory.appendingPathComponent(name + ".jxl")
            let wide = shape.bitsStored > 8
            var ppm = Data("P6\n\(shape.columns) \(shape.rows)\n\((1 << shape.bitsStored) - 1)\n".utf8)
            for sample in frame {
                if wide { ppm.append(UInt8(sample >> 8)) }
                ppm.append(UInt8(sample & 0xFF))
            }
            try ppm.write(to: input)
            try run(cjxl, [input.path, coded.path, "--container=0", "--quiet", "-d", "\(distance)"])
            var stream = try Data(contentsOf: coded)
            let reference = try decode(stream, shape: shape)
            if stream.count % 2 == 1 { stream.append(0) }
            return (stream, reference)
        }

        /// The samples djxl reads from the codestream at the bit depth of the shape.
        func decode(_ stream: Data, shape: Fixture.Shape) throws -> [UInt16] {
            let name = UUID().uuidString
            let coded = directory.appendingPathComponent(name + ".jxl"), output = directory.appendingPathComponent(name + ".ppm")
            try stream.write(to: coded)
            try run(djxl, [coded.path, output.path, "--quiet", "--bits_per_sample=\(shape.bitsStored)"])
            let wide = shape.bitsStored > 8
            let count = shape.rows * shape.columns * 3
            let bytes = [UInt8](try Data(contentsOf: output).suffix(count * (wide ? 2 : 1)))
            guard bytes.count == count * (wide ? 2 : 1) else { throw CocoaError(.fileReadCorruptFile) }
            return (0..<count).map { wide ? UInt16(bytes[$0 * 2]) << 8 | UInt16(bytes[$0 * 2 + 1]) : UInt16(bytes[$0]) }
        }

        private func run(_ executable: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardError = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        }
    }
#endif
}
