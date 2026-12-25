//
//  JPEGLosslessComponentScanTests.swift
//  DicomCoreTests
//
//  Colour JPEG Lossless coded as one scan per component (issue #3395): three single-component
//  scans decode to the same samples as the interleaved scan of the same content, at 8 and at 16
//  bits, and as libjpeg-turbo decodes the streams it writes that way.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import Foundation
import XCTest
@testable import DicomCore

/// Colour JPEG Lossless coded as one scan per component (issue #3395): three single-component scans decode to the
/// same samples as the interleaved scan of the same content, at 8 and at 16 bits, and as libjpeg-turbo decodes the
/// streams it writes that way.
final class JPEGLosslessComponentScanTests: XCTestCase {
    private static func rgb(_ width: Int, _ height: Int, bits: Int) -> [UInt16] {
        let maximum = (1 << bits) - 1
        var samples: [UInt16] = []
        for y in 0..<height {
            for x in 0..<width {
                samples.append(UInt16((x * 977 + y * 131) & maximum))
                samples.append(UInt16((x * x * 37 + y * 4001 + 5) & maximum))
                samples.append(UInt16((maximum - (x * 59 + y * y * 211)) & maximum))
            }
        }
        return samples
    }

    /// The Huffman tables, the restart interval and the scan (header and entropy-coded segment) of a
    /// single-component stream written by the own encoder.
    private static func tablesAndScan(of stream: Data) throws -> (tables: [UInt8], scan: [UInt8]) {
        let bytes = [UInt8](stream)
        var index = 2
        var tables: [UInt8] = []
        while index + 4 <= bytes.count, bytes[index] == 0xFF {
            let marker = bytes[index + 1], length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if marker == 0xDA { return (tables, Array(bytes[index..<(bytes.count - 2)])) }
            if marker == 0xC4 || marker == 0xDD { tables += bytes[index..<(index + 2 + length)] }
            index += 2 + length
        }
        throw XCTSkip("the own encoder wrote no scan")
    }

    /// A three-component SOF3 frame whose components are coded in three scans, each with its own table and predictor.
    private static func componentScanStream(_ interleaved: [UInt16], width: Int, height: Int, bits: Int,
                                            predictors: [Int] = [1, 4, 7], restartRows: Int = 0) throws -> Data {
        var stream: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC3, 0x00, 17, UInt8(bits),
                               UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 3]
        for component in 1...3 { stream += [UInt8(component), 0x11, 0x00] }
        for component in 0..<3 {
            let plane = stride(from: component, to: interleaved.count, by: 3).map { interleaved[$0] }
            let single = try JPEGLosslessEncoder.encode(
                samples: plane, width: width, height: height, precision: bits, componentCount: 1,
                parameters: .init(predictor: predictors[component], restartIntervalRows: component == 1 ? restartRows : 0))
            var (tables, scan) = try tablesAndScan(of: single)
            // A scan without restart markers after one with them states its own interval.
            if restartRows > 0, component != 1 { tables += [0xFF, 0xDD, 0x00, 0x04, 0x00, 0x00] }
            scan[5] = UInt8(component + 1)
            stream += tables + scan
        }
        return Data(stream + [0xFF, 0xD9])
    }

    func test_threeSingleComponentScans_decodeAsTheInterleavedScanOfTheSameContent() throws {
        let width = 23, height = 17
        for bits in [8, 16] {
            let source = Self.rgb(width, height, bits: bits)
            let interleaved = try JPEGLosslessEncoder.encode(samples: source, width: width, height: height, precision: bits, componentCount: 3)
            let separate = try Self.componentScanStream(source, width: width, height: height, bits: bits)
            let inspection = try DicomJPEGFrameInspector.inspect(separate)
            XCTAssertEqual(inspection.scans.map(\.componentIdentifiers), [[1], [2], [3]], "\(bits)-bit")
            XCTAssertEqual(inspection.scans.map(\.predictor), [1, 4, 7], "\(bits)-bit")

            let fromInterleaved = try JPEGLosslessDecoder().decode(data: interleaved)
            let fromSeparate = try JPEGLosslessDecoder().decode(data: separate)
            XCTAssertEqual(fromSeparate.componentCount, 3)
            XCTAssertEqual(fromSeparate.bitDepth, bits)
            XCTAssertEqual(fromSeparate.pixels, fromInterleaved.pixels, "\(bits)-bit")
            XCTAssertEqual(fromSeparate.pixels, source, "\(bits)-bit")

            // The frame backend delivers the same interleaved RGB samples.
            let descriptor = DicomCompressedFrameDescriptor(
                transferSyntaxUID: DicomTransferSyntax.jpegLossless.rawValue, rows: height, columns: width,
                bitsAllocated: bits, bitsStored: bits, highBit: bits - 1, pixelRepresentation: 0, samplesPerPixel: 3,
                photometricInterpretation: "RGB", planarConfiguration: 0)
            XCTAssertEqual(try DicomJPEGSwiftBackend.decodeSynchronously(separate, descriptor: descriptor).buffer.data,
                           try DicomJPEGSwiftBackend.decodeSynchronously(interleaved, descriptor: descriptor).buffer.data, "\(bits)-bit")
        }
    }

    func test_componentScans_withARestartIntervalInOneScanOnly_decodeExactly() throws {
        let width = 16, height = 12
        let source = Self.rgb(width, height, bits: 8)
        let separate = try Self.componentScanStream(source, width: width, height: height, bits: 8, restartRows: 3)
        XCTAssertEqual(try JPEGLosslessDecoder().decode(data: separate).pixels, source)
    }

    func test_componentScans_thatMissOrRepeatAComponent_areRefused() throws {
        let width = 9, height = 7
        let source = Self.rgb(width, height, bits: 8)
        var bytes = [UInt8](try Self.componentScanStream(source, width: width, height: height, bits: 8))
        // The third scan names the first component again.
        let lastScan = try XCTUnwrap(bytes.indices.dropLast().last { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xDA })
        bytes[lastScan + 5] = 1
        XCTAssertThrowsError(try JPEGLosslessDecoder().decode(data: Data(bytes)))
        // The stream ends after two of the three scans.
        let truncated = Data(bytes[..<lastScan] + [0xFF, 0xD9])
        XCTAssertThrowsError(try JPEGLosslessDecoder().decode(data: truncated))
    }

    /// cjpeg writes the non-interleaved lossless frames from a scan script and djpeg decodes them: an encoder and a
    /// decoder independent of the own codec.
    func test_componentScansWrittenByLibjpegTurbo_decodeAsLibjpegTurboDecodesThem() throws {
        let width = 31, height = 19
        let scansURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scans")
        try Data("0: 1-0, 0, 0;\n1: 4-0, 0, 0;\n2: 7-0, 0, 0;\n".utf8).write(to: scansURL)
        defer { try? FileManager.default.removeItem(at: scansURL) }
        for bits in [8, 16] {
            let source = Self.rgb(width, height, bits: bits)
            let jpeg = try LibjpegTurboOracle.encode(source, width: width, height: height, components: 3, precision: bits,
                                                     arguments: ["-lossless", "1", "-scans", scansURL.path])
            let inspection = try DicomJPEGFrameInspector.inspect(jpeg)
            XCTAssertEqual(inspection.process, .lossless, "\(bits)-bit")
            XCTAssertEqual(inspection.scans.map(\.componentIdentifiers.count), [1, 1, 1], "\(bits)-bit")
            let reference = try LibjpegTurboOracle.decode(jpeg)
            XCTAssertEqual(reference, source, "\(bits)-bit: djpeg restores the source")
            XCTAssertEqual(try JPEGLosslessDecoder().decode(data: jpeg).pixels, reference, "\(bits)-bit")
        }
    }

    /// Issue #3429: the Cornell reading of SSSS 16 (16 bits after the code, issue #3053) is retried on a frame coded
    /// in one scan per component too. Each scan holds three samples of 32767, as in
    /// `GDCMToleratedStructureTests.test_cornellCategory16Stream_decodesWithTheExtraBits`.
    func test_cornellCategory16Stream_inComponentScans_decodesWithTheExtraBits() throws {
        var stream = Data([0xFF, 0xD8])
        stream += [0xFF, 0xC3, 0x00, 0x11, 16, 0x00, 0x01, 0x00, 0x03, 0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00]
        // One DC table: '0' codes SSSS 0, '10' codes SSSS 16.
        stream += [0xFF, 0xC4, 0x00, 0x15, 0x00, 1, 1] + [UInt8](repeating: 0, count: 14) + [0x00, 0x10]
        for component in 1...3 {
            stream += [0xFF, 0xDA, 0x00, 0x08, 0x01, UInt8(component), 0x00, 0x01, 0x00, 0x00]
            // '10' + sixteen ones + '0' + '0', padded with ones; 0xFF is stuffed.
            stream += [0xBF, 0xFF, 0x00, 0xCF]
        }
        stream += [0xFF, 0xD9]
        let decoded = try JPEGLosslessDecoder().decode(data: stream)
        XCTAssertEqual(decoded.componentCount, 3)
        XCTAssertEqual(decoded.pixels, [UInt16](repeating: 32767, count: 9))
    }
}
