//
//  JPEGSequentialScanTests.swift
//  DicomCoreTests
//
//  Checks complete sequential JPEG scan layouts and refuses duplicate, missing, or invalid scans.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomTestUtilities
import Foundation
import XCTest
@testable import DicomCore
@testable import DicomJPEG

final class JPEGSequentialScanTests: XCTestCase {
    func test_separateAndMixedScansMatchInterleavedAtEveryScale() throws {
        let manifest = try fixture("JPEGSequentialScans", extension: "json")
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 12)
        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let reference = try XCTUnwrap(entry["reference"] as? String)
            if name == reference { continue }
            for scale in [1, 2, 4, 8] {
                let config = JLIDecoderConfiguration(outputPixelFormat: .uint8, outputColorModel: .rgb, scale: scale)
                let expected = try JLIDecoder().decode(from: Array(fixture(reference)), configuration: config)
                XCTAssertNoThrow(try {
                    let actual = try JLIDecoder().decode(from: Array(fixture(name)), configuration: config)
                    XCTAssertEqual(actual.width, expected.width)
                    XCTAssertEqual(actual.height, expected.height)
                    XCTAssertEqual(actual.data, expected.data, "\(name), scale \(scale)")
                }(), "\(name), scale \(scale)")
            }
        }
    }

    func test_DICOMBaselineAndEightBitExtendedDecodeEverySequentialLayout() throws {
        for suffix in ["separate", "mixed_y", "mixed_ycb"] {
            for syntax in [DicomTransferSyntax.jpegBaseline, .jpegExtended] {
                var jpeg = try fixture("sequential_2x2_\(suffix)")
                if syntax == .jpegExtended {
                    let sof = try XCTUnwrap(jpeg.range(of: Data([0xFF, 0xC0])))
                    jpeg[sof.lowerBound + 1] = 0xC1
                }
                let descriptor = DicomCompressedFrameDescriptor(
                    transferSyntaxUID: syntax.rawValue, rows: 19, columns: 17,
                    bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0,
                    samplesPerPixel: 3, photometricInterpretation: "YBR_FULL_422", planarConfiguration: 0)
                let expected = try JLIDecoder().decode(from: Array(fixture("sequential_2x2_interleaved")))
                let actual = try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: descriptor)
                XCTAssertEqual(actual.buffer.data, Data(expected.data), "\(suffix), \(syntax)")
            }
        }
    }

    func test_incompleteDuplicateUnknownAndInvalidSequentialScansFailTyped() throws {
        let jpeg = try fixture("sequential_2x2_separate")
        let offsets = (0..<(jpeg.count - 1)).filter { jpeg[$0] == 0xFF && jpeg[$0 + 1] == 0xDA }
        XCTAssertEqual(offsets.count, 3)
        let last = try XCTUnwrap(offsets.last)
        let incomplete = Data(jpeg.prefix(last)) + Data([0xFF, 0xD9])
        var duplicate = jpeg
        duplicate[offsets[1] + 5] = jpeg[offsets[0] + 5]
        var unknown = jpeg
        unknown[offsets[0] + 5] = 99
        var invalid = jpeg
        invalid[offsets[0] + 7] = 1 // Sequential scans must start at DC (Ss=0).
        for (name, bytes) in [("incomplete", incomplete), ("duplicate", duplicate),
                              ("unknown", unknown), ("spectral selection", invalid)] {
            XCTAssertThrowsError(try JLIDecoder().decode(from: Array(bytes)), name) { error in
                guard case JLIError.decodingFailed = error else { return XCTFail("\(name): \(error)") }
            }
        }
    }

    /// Issue #3011: decodes running at once must not race on shared buffers. The full-resolution
    /// path used to write the count of the shared empty-array singleton; run this case under
    /// Thread Sanitizer (`swift test --sanitize=thread`) to see a race come back.
    func test_concurrentFullResolutionDecodes_matchTheSerialDecode() async throws {
        let bytes = Array(try fixture("sequential_2x2_interleaved"))
        let expected = try JLIDecoder().decode(from: bytes)
        let results = try await withThrowingTaskGroup(of: JLIImage.self) { group in
            for _ in 0..<16 {
                group.addTask { try JLIDecoder().decode(from: bytes) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(results.count, 16)
        for image in results {
            XCTAssertEqual(image.width, expected.width)
            XCTAssertEqual(image.height, expected.height)
            XCTAssertEqual(image.data, expected.data)
        }
    }

    /// Coefficients turn into samples in bands of MCU rows. A gate of one block makes a band of nearly every MCU row and
    /// a task of nearly every block; the largest gate reconstructs the frame in one band and one task.
    func test_everyBandSize_reconstructsTheSameSamples() throws {
        let gate = JLIDecoder.reconstructMinBlocksPerChunk
        defer { JLIDecoder.reconstructMinBlocksPerChunk = gate }
        let width = 83, height = 61
        let ramp = (0..<(width * height * 3)).map { ($0 * 7 + ($0 / width) * 5 + ($0 ^ ($0 >> 5)) % 23) }
        let gray8 = try JLIImage(width: width, height: height, pixelFormat: .uint8, colorModel: .grayscale,
                                 data: ramp.prefix(width * height).map { UInt8($0 & 0xFF) })
        let gray12 = try JLIImage(width: width, height: height, pixelFormat: .uint16, colorModel: .grayscale,
                                  data: ramp.prefix(width * height).flatMap { [UInt8($0 & 0xFF), UInt8(($0 >> 8) & 0x0F)] })
        let colour = try JLIImage(width: width, height: height, pixelFormat: .uint8, colorModel: .rgb, data: ramp.map { UInt8($0 & 0xFF) })
        var streams: [(name: String, bytes: [UInt8])] = []
        for progressive in [false, true] {
            streams.append(("gray 8, progressive \(progressive)", try JLIEncoder().encode(
                gray8, configuration: .init(progressive: progressive, restartInterval: progressive ? 0 : 7))))
            for sampling in [JLIChromaSubsampling.yuv420, .yuv422, .yuv444] {
                streams.append(("colour \(sampling), progressive \(progressive)", try JLIEncoder().encode(
                    colour, configuration: .init(chromaSubsampling: sampling, progressive: progressive))))
            }
        }
        streams.append(("gray 12", try JLIEncoder().encode(gray12, configuration: .init())))
        for name in ["sequential_2x2_separate", "sequential_2x2_mixed_y", "sequential_2x2_mixed_ycb"] {
            streams.append((name, Array(try fixture(name))))
        }
        for (name, bytes) in streams {
            for scale in [1, 2, 4, 8] {
                for format in [nil, JLIPixelFormat.float32] where format == nil || name.hasPrefix("gray") {
                    let configuration = JLIDecoderConfiguration(outputPixelFormat: format, scale: scale)
                    JLIDecoder.reconstructMinBlocksPerChunk = 1 << 20
                    let whole = try JLIDecoder().decode(from: bytes, configuration: configuration)
                    for blocks in [1, 3] {
                        JLIDecoder.reconstructMinBlocksPerChunk = blocks
                        let banded = try JLIDecoder().decode(from: bytes, configuration: configuration)
                        XCTAssertEqual(banded.data, whole.data, "\(name), scale \(scale), \(String(describing: format)), gate \(blocks)")
                    }
                }
            }
        }
    }

    /// A 1536 x 1536 frame of flat blocks, coded in one bit per DC difference and one per end of block.
    func test_sequentialFrame_takesTheMemoryOfOneBandOfCoefficients() throws {
        let gate = JLIDecoder.reconstructMinBlocksPerChunk
        defer { JLIDecoder.reconstructMinBlocksPerChunk = gate }
        // The band grows with the number of cores; a small one keeps the bound below independent of the machine.
        JLIDecoder.reconstructMinBlocksPerChunk = 256
        let side = 1536
        let bytes = Self.flatFrame(sof: 0xC0, side: side, entropy: [UInt8](repeating: 0, count: side * side / 64 * 2 / 8))
        let meter = FootprintMeter()
        let image = try JLIDecoder().decode(from: bytes)
        let peak = meter.stop()
        XCTAssertEqual(image.data, [UInt8](repeating: 128, count: side * side))
        // Coefficients, samples and planes of the whole frame took 13 bytes per pixel.
        XCTAssertLessThan(peak, 8 * side * side)
    }

    func test_frameWithoutTheDataOfItsBlocks_failsBeforeTakingTheirMemory() throws {
        for sof: UInt8 in [0xC0, 0xC2] {
            let bytes = Self.flatFrame(sof: sof, side: 8192, entropy: [0, 0, 0, 0])
            let meter = FootprintMeter()
            XCTAssertThrowsError(try JLIDecoder().decode(from: bytes)) { error in
                guard case JLIError.decodingFailed = error else { return XCTFail("\(error)") }
            }
            // The coefficients of the frame are 268 MB.
            XCTAssertLessThan(meter.stop(), 1 << 26, "SOF 0x\(String(sof, radix: 16))")
        }
    }

    /// A square grayscale frame with one Huffman code of one bit per table: DC difference 0 and end of block. A
    /// progressive frame has only its first DC scan.
    private static func flatFrame(sof: UInt8, side: Int, entropy: [UInt8]) -> [UInt8] {
        func segment(_ marker: UInt8, _ body: [UInt8]) -> [UInt8] {
            [0xFF, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xFF)] + body
        }
        let size = [UInt8(side >> 8), UInt8(side & 0xFF)], oneCode = [UInt8(1)] + [UInt8](repeating: 0, count: 16)
        return [0xFF, 0xD8] + segment(0xDB, [0] + [UInt8](repeating: 1, count: 64))
            + segment(sof, [8] + size + size + [1, 1, 0x11, 0])
            + segment(0xC4, [0x00] + oneCode) + segment(0xC4, [0x10] + oneCode)
            + segment(0xDA, [1, 1, 0, 0, sof == 0xC2 ? 0 : 63, 0]) + entropy + [0xFF, 0xD9]
    }

    private func fixture(_ name: String, extension ext: String = "jpg") throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext)))
    }
}
