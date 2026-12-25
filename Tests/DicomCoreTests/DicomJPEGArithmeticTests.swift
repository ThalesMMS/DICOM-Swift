//
//  DicomJPEGArithmeticTests.swift
//  DicomCoreTests
//
//  Arithmetic-coded DCT JPEG (SOF9 sequential, SOF10 progressive; issue #3394) decodes sample for sample as
//  libjpeg-turbo decodes it, at codec level and under the retired transfer syntaxes .52, .54 and .56; the
//  hierarchical processes (.59 to .66), which have no decoder, are refused with their own message. Lossless
//  arithmetic (.58) is covered by `DicomJPEGLosslessArithmeticTests`.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore
@testable import DicomJPEG

/// Arithmetic-coded DCT JPEG (SOF9 sequential, SOF10 progressive; issue #3394) decodes sample for sample as
/// libjpeg-turbo decodes it, at codec level and under the retired transfer syntaxes .52, .54 and .56; the
/// hierarchical processes (.59 to .66), which have no decoder, are refused with their own message. Lossless
/// arithmetic (.58) is covered by `DicomJPEGLosslessArithmeticTests`.
final class DicomJPEGArithmeticTests: XCTestCase {
    private typealias Fixture = DicomDeepColorTypedFrameTests

    private static func samples(_ width: Int, _ height: Int, components: Int, bits: Int, seed: UInt64) -> [UInt16] {
        let maximum = (1 << bits) - 1
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        var values: [UInt16] = []
        for y in 0..<height {
            for x in 0..<width {
                for component in 0..<components {
                    state ^= state << 13; state ^= state >> 7; state ^= state << 17
                    let noise = Int(state % 41) - 20
                    let ramp = (x * (component + 2) * maximum) / max(1, 3 * width) + (y * maximum) / max(1, 2 * height)
                    let edge = (x / 6 + y / 5 + component).isMultiple(of: 2) ? maximum / 4 : 0
                    values.append(UInt16(min(max(ramp + edge + noise * (maximum / 255), 0), maximum)))
                }
            }
        }
        return values
    }

    private static func startOfFrame(_ jpeg: Data) -> UInt8? {
        var index = 2
        while index + 3 < jpeg.count, jpeg[index] == 0xFF {
            let marker = jpeg[index + 1]
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC { return marker }
            index += 2 + (Int(jpeg[index + 2]) << 8 | Int(jpeg[index + 3]))
        }
        return nil
    }

    private static func own(_ jpeg: Data, components: Int, bits: Int) throws -> [UInt16] {
        let image = try JLIDecoder().decode(from: [UInt8](jpeg), configuration: JLIDecoderConfiguration(
            outputPixelFormat: bits > 8 ? .uint16 : .uint8, outputColorModel: components == 3 ? .rgb : .grayscale))
        if bits <= 8 { return image.data.map(UInt16.init) }
        return stride(from: 0, to: image.data.count, by: 2).map { UInt16(image.data[$0]) | UInt16(image.data[$0 + 1]) << 8 }
    }

    func test_arithmeticCodedFrames_sequentialAndProgressive_equalLibjpegTurbo() throws {
        var seed: UInt64 = 40
        for bits in [8, 12] {
            for components in [1, 3] {
                for (width, height) in [(64, 48), (37, 29), (3, 2)] {
                    for mode in [[], ["-progressive"], ["-restart", "1"], ["-progressive", "-restart", "3B"], ["-sample", "2x2"],
                                 ["-sample", "2x1", "-progressive"], ["-quality", "100"]] {
                        if components == 1, mode.contains("-sample") { continue }
                        seed += 1
                        let label = "\(width)x\(height)x\(components) \(bits)-bit \(mode.joined(separator: " "))"
                        let source = Self.samples(width, height, components: components, bits: bits, seed: seed)
                        let jpeg = try LibjpegTurboOracle.encode(source, width: width, height: height, components: components,
                                                                 precision: bits, arguments: ["-arithmetic"] + mode)
                        XCTAssertEqual(Self.startOfFrame(jpeg), mode.contains("-progressive") ? 0xCA : 0xC9, label)
                        let reference = try LibjpegTurboOracle.decode(jpeg)
                        XCTAssertEqual(try Self.own(jpeg, components: components, bits: bits), reference, label)
                    }
                }
            }
        }
    }

    func test_truncatedAndCorruptArithmeticScans_failOrDecodeWithoutCrashing() throws {
        let source = Self.samples(40, 24, components: 3, bits: 8, seed: 9)
        for mode in [[], ["-progressive"], ["-restart", "2"]] {
            let jpeg = try LibjpegTurboOracle.encode(source, width: 40, height: 24, components: 3, precision: 8,
                                                     arguments: ["-arithmetic"] + mode)
            var state: UInt64 = 77
            for _ in 0..<60 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                var damaged = [UInt8](jpeg)
                let position = Int(state >> 33) % damaged.count
                if state & 1 == 0 { damaged[position] ^= UInt8(truncatingIfNeeded: state >> 12) | 1 } else { damaged.removeSubrange(position...) }
                _ = try? JLIDecoder().decode(from: damaged, configuration: JLIDecoderConfiguration(outputPixelFormat: .uint8, outputColorModel: .rgb))
            }
        }
    }

    /// A refinement scan (G.1.3.3) moves a coefficient away from zero by one step, whatever its value, so a stream that
    /// repeats the scan half a million times carries it past 32 bits. The step wraps instead of stopping the process.
    func test_repeatedRefinementScans_pastTheCoefficientRange_doNotStopTheDecoder() throws {
        let component = JPEGComponentInfo(id: 1, horizontalSampling: 1, verticalSampling: 1, quantTableIndex: 0)
        let header = JPEGScanHeader(components: [(componentSelector: 1, dcTableId: 0, acTableId: 0)], spectralStart: 1, spectralEnd: 1,
                                    successiveApproxHigh: 13, successiveApproxLow: 12)
        // 0xB0 decodes to the less probable symbol of a fresh statistics bin: the correction bit is 1.
        let scan = JPEGScanData(header: header, entropyData: [0xB0], dcTables: [:], acTables: [:], restartInterval: 0)
        for (start, expected) in [(Int32(4096), Int32(8192)), (.max, .max &+ 4096), (-4096, -8192), (.min, .min &- 4096)] {
            var block = [Int32](repeating: 0, count: 64)
            block[1] = start
            var decoder = ArithmeticScanDecoder(components: [component], mcuCountH: 1, mcuCountV: 1, blocksPerRow: [1],
                                                realBlocksW: [1], realBlocksH: [1], coeffs: [block])
            try decoder.decode(scans: [scan], progressive: true)
            XCTAssertEqual(decoder.coeffs[0][1], expected, "from \(start)")
        }
    }

    /// Ss, Se, Ah and Al outside T.81 Table B.3 are refused before the scan is read, by the Huffman and the arithmetic
    /// decoder: a band end past 63 indexed outside the block and stopped the process.
    func test_progressiveScanParameters_outsideTheStandardRange_areRefused() throws {
        let component = JPEGComponentInfo(id: 1, horizontalSampling: 1, verticalSampling: 1, quantTableIndex: 0)
        // One code, `0`: category 0 in a DC scan, end of block in an AC scan.
        let table = HuffmanTable(bits: [1] + [UInt8](repeating: 0, count: 15), values: [0])
        func scan(_ ss: Int, _ se: Int, _ ah: Int, _ al: Int, components: Int = 1) -> JPEGScanData {
            let selectors = (0..<components).map { _ in (componentSelector: UInt8(1), dcTableId: 0, acTableId: 0) }
            let header = JPEGScanHeader(components: selectors, spectralStart: ss, spectralEnd: se,
                                        successiveApproxHigh: ah, successiveApproxLow: al)
            return JPEGScanData(header: header, entropyData: [0, 0, 0, 0], dcTables: [0: table], acTables: [0: table],
                                restartInterval: 0)
        }
        func decodeHuffman(_ scan: JPEGScanData) throws {
            var decoder = ProgressiveDecoder(components: [component], mcuCountH: 1, mcuCountV: 1, blocksPerRow: [1],
                                             blocksPerCol: [1], realBlocksW: [1], realBlocksH: [1])
            try decoder.decode(scans: [scan])
        }
        func decodeArithmetic(_ scan: JPEGScanData) throws {
            var decoder = ArithmeticScanDecoder(components: [component], mcuCountH: 1, mcuCountV: 1, blocksPerRow: [1],
                                                realBlocksW: [1], realBlocksH: [1], coeffs: [[Int32](repeating: 0, count: 64)])
            try decoder.decode(scans: [scan], progressive: true)
        }

        for (ss, se, ah, al) in [(0, 0, 0, 0), (0, 0, 0, 13), (0, 0, 13, 12), (1, 1, 0, 0), (1, 63, 0, 13), (63, 63, 13, 12)] {
            XCTAssertNoThrow(try decodeHuffman(scan(ss, se, ah, al)), "\(ss)-\(se), \(ah), \(al)")
        }
        let outOfRange: [(ss: Int, se: Int, ah: Int, al: Int)] = [(0, 1, 0, 0), (0, 63, 0, 0), (1, 0, 0, 0), (5, 4, 0, 0), (1, 64, 0, 0), (64, 64, 0, 0), (1, 255, 0, 0),
                       (255, 255, 0, 0), (0, 0, 0, 14), (1, 63, 0, 15), (0, 0, 14, 13), (1, 63, 14, 13), (1, 63, 2, 0),
                       (1, 63, 1, 1), (0, 0, 1, 2)]
        var invalid = outOfRange.map { scan($0.ss, $0.se, $0.ah, $0.al) }
        invalid.append(scan(1, 63, 0, 0, components: 2))
        for scan in invalid {
            let decoders: [(JPEGScanData) throws -> Void] = [decodeHuffman, decodeArithmetic]
            for decode in decoders {
                XCTAssertThrowsError(try decode(scan), "\(scan.header)") { error in
                    XCTAssertTrue("\(error)".lowercased().contains("progressive scan parameters are invalid"), "\(scan.header): \(error)")
                }
            }
        }
    }

    /// The three retired arithmetic DCT syntaxes carry their frames through the DICOM frame path.
    func test_retiredArithmeticSyntaxes_throughTheFrameReader_equalLibjpegTurbo() async throws {
        let cases: [(DicomTransferSyntax, [String], Int, Int, String)] = [
            (.jpegExtendedArithmetic, [], 8, 1, "MONOCHROME2"), (.jpegExtendedArithmetic, [], 12, 1, "MONOCHROME2"),
            (.jpegExtendedArithmetic, ["-sample", "2x1"], 8, 3, "YBR_FULL_422"),
            (.jpegSpectralSelectionArithmetic, ["-progressive"], 12, 1, "MONOCHROME2"),
            (.jpegFullProgressionArithmetic, ["-progressive"], 8, 1, "MONOCHROME2"),
            (.jpegFullProgressionArithmetic, ["-progressive", "-sample", "1x1"], 8, 3, "YBR_FULL")
        ]
        for (syntax, arguments, bits, components, photometric) in cases {
            let label = "\(syntax.rawValue) \(bits)-bit x\(components)"
            let shape = Fixture.Shape(rows: 23, columns: 31, frames: 1, samples: components, bitsAllocated: bits > 8 ? 16 : 8,
                                      bitsStored: bits, photometric: photometric, planar: components == 3 ? 0 : nil)
            let source = Self.samples(shape.columns, shape.rows, components: components, bits: bits, seed: UInt64(bits + components))
            var jpeg = try LibjpegTurboOracle.encode(source, width: shape.columns, height: shape.rows, components: components,
                                                     precision: bits, arguments: ["-arithmetic"] + arguments)
            let reference = try LibjpegTurboOracle.decode(jpeg)
            if jpeg.count % 2 == 1 { jpeg.append(0) }
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [jpeg], syntax: syntax)))
            let expected: DicomDecodedFramePixelBuffer = components == 3 ? .rgb8(interleaved: reference.map { UInt8($0) })
                : bits > 8 ? .gray16(reference) : .gray8(reference.map { UInt8($0) })
            let execution = try await reader.frameExecution(at: 0)
            XCTAssertEqual(execution.frame.pixels, expected, label)
            XCTAssertEqual(try Fixture.syncFrame(reader, 0).pixels, expected, "synchronous path, \(label)")
        }
    }

    /// An arithmetic codestream does not travel under a Huffman syntax, nor a Huffman codestream under an arithmetic one.
    func test_processAndSyntaxMismatch_isRefused() async throws {
        let shape = Fixture.Shape(rows: 16, columns: 16, frames: 1, samples: 1, bitsAllocated: 8, bitsStored: 8,
                                  photometric: "MONOCHROME2", planar: nil)
        let source = Self.samples(16, 16, components: 1, bits: 8, seed: 3)
        for (syntax, arguments) in [(DicomTransferSyntax.jpegExtended, ["-arithmetic"]), (.jpegBaseline, ["-arithmetic"]),
                                    (.jpegExtendedArithmetic, []), (.jpegFullProgressionArithmetic, ["-progressive"])] {
            var jpeg = try LibjpegTurboOracle.encode(source, width: 16, height: 16, components: 1, precision: 8, arguments: arguments)
            if jpeg.count % 2 == 1 { jpeg.append(0) }
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [jpeg], syntax: syntax)))
            do {
                _ = try await reader.frameExecution(at: 0)
                XCTFail("\(syntax.rawValue) decoded a codestream of another entropy coding")
            } catch {}
        }
    }

    /// The hierarchical processes (.59 to .66) are registered, with no decoder: they fail as unsupported transfer
    /// syntaxes with a message that names the process.
    func test_undecodedRetiredSyntaxes_areRegisteredAndRefusedWithTheirOwnMessage() throws {
        let undecoded: [DicomTransferSyntax] = [
            .jpegExtendedHierarchical, .jpegExtendedHierarchicalArithmetic,
            .jpegSpectralSelectionHierarchical, .jpegSpectralSelectionHierarchicalArithmetic, .jpegFullProgressionHierarchical,
            .jpegFullProgressionHierarchicalArithmetic, .jpegLosslessHierarchical, .jpegLosslessHierarchicalArithmetic
        ]
        XCTAssertEqual(undecoded.map(\.rawValue), ["59", "60", "61", "62", "63", "64", "65", "66"].map { "1.2.840.10008.1.2.4.\($0)" })
        let shape = Fixture.Shape(rows: 4, columns: 4, frames: 1, samples: 1, bitsAllocated: 8, bitsStored: 8,
                                  photometric: "MONOCHROME2", planar: nil)
        for syntax in undecoded {
            let support = try XCTUnwrap(DicomTransferSyntaxRegistry.standard.compressedPixelSupport(for: syntax))
            XCTAssertEqual(support.status, .unsupported, syntax.rawValue)
            XCTAssertTrue(syntax.isCompressed)
            XCTAssertTrue(support.diagnostic.lowercased().contains("hierarchical"), support.diagnostic)
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(
                shape: shape, fragments: [Data([0xFF, 0xD8, 0xFF, 0xD9])], syntax: syntax)))
            XCTAssertThrowsError(try Fixture.syncFrame(reader, 0)) { error in
                guard case DicomDecodedFrameReader.ReadError.unsupportedTransferSyntax(let uid, let diagnostics) = error else {
                    return XCTFail("\(syntax.rawValue): \(error)")
                }
                XCTAssertEqual(uid, syntax.rawValue)
                XCTAssertTrue(diagnostics.joined().lowercased().contains("hierarchical"), "\(diagnostics)")
            }
        }
        for syntax in [DicomTransferSyntax.jpegExtendedArithmetic, .jpegSpectralSelectionArithmetic, .jpegFullProgressionArithmetic,
                       .jpegLosslessArithmetic] {
            XCTAssertEqual(DicomTransferSyntaxRegistry.standard.compressedPixelSupport(for: syntax)?.status, .decoded, syntax.rawValue)
        }
    }
}
