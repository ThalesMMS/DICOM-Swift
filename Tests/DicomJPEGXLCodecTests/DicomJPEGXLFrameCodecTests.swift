//
//  DicomJPEGXLFrameCodecTests.swift
//  DicomJPEGXLCodecTests
//
//  Decodes and encodes JPEG XL frames through the standalone frame codec product alone, without DicomCore: lossless
//  round trips, codestreams written by libjxl, the JPEG a recompressed frame rebuilds, and typed refusals.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXLCodec
import Foundation
import XCTest

final class DicomJPEGXLFrameCodecTests: XCTestCase {
    private typealias Codec = DicomJPEGXLFrameCodec
    private typealias Shape = DicomJPEGXLFrameCodec.FrameShape

    // MARK: - Fixtures written by libjxl
    //
    // Synthetic content only, written by cjxl 0.12.0 and checked with djxl 0.12.0, which gives back the source
    // byte for byte. The sample formulas are repeated in the tests below.
    //
    // grey12: a 7x5 PGM of maxval 4095, sample (x, y) = (x*587 + y*1291 + x*y*31) % 4096, the last one 4095;
    //   `cjxl grey12.pgm grey12.jxl -d 0 -e 7 --container=0` (a naked codestream of 79 bytes).
    // rgb16: a 4x3 PPM of maxval 65535, R = (x*20011 + y*7919) % 65536, G = 65535 - R, B = (x*y*12345 + 999) % 65536;
    //   `cjxl rgb16.ppm rgb16.jxl -d 0 -e 7 --container=0` (cjxl wraps the 16-bit codestream in a container with a
    //   `jxll` level box: 162 bytes).
    // grey8Recompressed: a 16x8 PGM, sample (x, y) = (x*16 + y*8) & 0xFF, made a JPEG by libjpeg-turbo 3.2.1
    //   (`cjpeg -quality 90 -baseline`, grey8JPEG, 387 bytes) and recompressed losslessly by `cjxl grey8.jpg
    //   grey8.jxl` (a container with a `jbrd` box, 549 bytes); `djxl grey8.jxl back.jpg` rebuilds grey8JPEG exactly.
    // grey8VarDCT and rgb8VarDCT: lossy frames for the general decoder, `cjxl <in> <out> -d 1 -e 7 --container=0`
    //   (naked codestreams, 104 and 105 bytes) from the 16x8 PGM above and from a 16x8 PPM with R = (x*16) & 0xFF,
    //   G = (y*32) & 0xFF, B = ((x + y)*8) & 0xFF.

    private static let grey12 = """
        /wogQBgUFwIIAAEABAFLGIsVARKeGNTNiSDapNfzOIMl39IDUBNIERZcXWr2QKgHHRrdenSUaeILJ1vYACa0gGoPVJZRKiHUdR/fOK2TAA==
        """
    private static let rgb16 = """
        AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAB5anhsY/8KEDD8ABQXAggAAQCIAUsYixVCCtBtpgQE\
        +K0LBAPwBaqt4mB0xbtbxdl3Turd1EhZDiqgF4oc+AWqoXL+srgqteLgigmQ0TcA/43PBP8fo/qyS3KgbEHHgbbvPGjzWabtb6TS\
        5sjMvjTP1atdamc+
        """
    private static let grey8RecompressedMetadataBomb = """
        AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CsFBUNwIAAAEGGpicmTBDSAILQMCAISAkKtKAABA\
        yFHZgqE4/yeIjBHKOKcUtB8hQ5ilDjLMQOkONVgfMpx8zIBDDiosctCwA9tHDf37I8scdtyBhqL7X4xxxiSXbPLJKKc8M80123wz\
        zjkLPTTRRRt9NNJJSz011VVbfTXWWYs9Ntllm3022mnLPTfdddt9N955Cz444YUbfjjiiUcu+eSUV2755ZhnHrroo5Neuumno556\
        7LLPTnvttt+Oe+7BCz888cUbfzzyyUcv/fTUV2/99dhnD3744o9Pfvnmn49++vDHL//89Ndv//345/8P8AMAAADP//9/ACQA4rFA\
        cu//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8AEgBxWAC69//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///HwAJgDgs\
        AN37f/7//wMgARCHBaB7/8///38AJADisAB07//5//8PgARAHBaA7v0/////AZAAiMMC0L3/5///PwASAHFYALr3//z//wdAAiAO\
        C0D3/p////8ASADEYQHo3v/z//8fAAmAOCwA3ft//v//AyABEIcFoHv/z///fwAkAOKwAHTv//n//w+ABEAcFoDu/T////8BkACI\
        wwLQvf/n//8/ABIAcVgAuvf//P//B0ACIA4LQPf+n////wBIAMRhAeje//P//x8ACYA4LADd+3/+//8DIAEQhwWge//P//9/ACQA\
        4rAAdO//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8AEgBxWAC69//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///HwAJ\
        gDgsAN37f/7//wMgARCHBaB7/8///38AJADisAB07//5//8PgARAHBaA7v0/////AZAAiMMC0L3/5///PwASAHFYALr3//z//wdA\
        AiAOC0D3/p////8ASADEYQHo3v/z//8fAAmAOCwA3ft//v//AyABEIcFoHv/z///fwAkAOKwAHTv//n//w+ABEAcFoDu/T////8B\
        kACIwwLQvf/n//8/ABIAcVgAuvf//P//B0ACIA4LQPf+n////wBIAMRhAeje//P//x8ACYA4LADd+3/+//8DIAEQhwWge//P//9/\
        ACQA4rAAdO//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8AEgBxWAC69//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///\
        HwAJgDgsAN37f/7//wMgARCHBaB7/8///38AJADisAB07//5//8PgARAHBaA7v0/////AZAAiMMC0L3/5///PwASAHFYALr3//z/\
        /wdAAiAOC0D3/p////8ASADEYQHo3v/z//8fAAmAOCwA3ft//v//AyABEIcFoHv/PwAAAO5qeGxwgAAAAeBbABAAbAMMZAxkDGT+\
        /w6AyBUAhYYkBQAA8AAAAA8AAAAAAAAAQMCSRJFx7IQ0dxiAkAIbQoRFhBwbFYPXizEesz5GV5KgJbEjPZMEAAHiBBAj2EICoG4d\
        Z2Dfz90nfP4hABFoGKUPrEvhB+qd6In+P0gt2dbstbSxz9dnFeu1cAgoUAXhAuuGMJOXHG4KkP3jBWbHX6YbRp4KBg0AAAAAAKAk\
        sQBBk7H7nz+dRVRhFRisn3GOGNwHAcHR0/zh7GYuH//oDU++OBSfHW3t+jKkNdnKUjWoHltz2y96k1l6hgA=
        """

    private static let grey8Recompressed = """
        AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CsFBUNwIAAABBGpicmTBDSAILQMCAISAkKtKAABA\
        yFHZgqE4/yeIjBHKOKcUtB8hQ5ilDjLMQOkONVgfMpx8zIBDDiosctCwA9tHDf37I8scdtyBhqL7X4xxxiSXbPLJKKc8M80123wz\
        zjkLPTTRRRt9NNJJSz011VVbfTXWWYs9Ntllm3022mnLPTfdddt9N955Cz444YUbfjjiiUcu+eSUV2755ZhnHrroo5Neuumno556\
        7LLPTnvttt+Oe+7BCz888cUbfzzyyUcv/fTUV2/99dhnD3744o9Pfvnmn49++vDHL//89Ndv//345/8P8AMAAAALCIDgABBKRklG\
        AAEBAAABAAEAAAMAAADuanhscIAAAAHgWwAQAGwDDGQMZAxk/v8OgMgVAIWGJAUAAPAAAAAPAAAAAAAAAEDAkkSRceyENHcYgJAC\
        G0KERYQcGxWD14sxHrM+RleSoCWxIz2TBAAB4gQQI9hCAqBuHWdg38/dJ3z+IQARaBilD6xL4QfqneiJ/j9ILdnW7LW0sc/XZxXr\
        tXAIKFAF4QLrhjCTlxxuCpD94wVmx1+mG0aeCgYNAAAAAACgJLEAQZOx+58/nUVUYRUYrJ9xjhjcBwHB0dP84exmLh//6A1PvjgU\
        nx1t7foypDXZylI1qB5bc9svepNZeoYA
        """
    private static let grey8JPEG = """
        /9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMU\
        FRUVDA8XGBYUGBIUFRT/wAALCAAIABABAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUF\
        BAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVW\
        V1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi\
        4+Tl5ufo6erx8vP09fb3+Pn6/9oACAEBAAA/APCv2bfht/x6/uvTtX2r8WPiH/wzF+zhrHiqzPleJLzbpGg/JnF/MrbJOY3T90iS\
        z7ZBtfydhILiv//Z
        """
    private static let grey8VarDCT = """
        /wrBQVJcCAATiAIAaAG1nyAAABUqo4wbvJzr+fJDh8W0jesMbbVtYQljs70wSEg4YozLHm7O8czgYFollSQSIrixXVWsoOoIOVb2\
        BJUOQJB9pc8mIX5aUSBDhgqkGhOXE/NdNxzcmgo=
        """
    private static let rgb8VarDCT = """
        /wrBQUJxIQATiAIAbAG1nyAAABUqo4wbvJzr+fJDh8W0jesMbbVtYQljs70wSEg4gumFPHvzxAfZNJbm+MNNUGhbSSIpVDea3a6u\
        U0Ti+fXHcUU2BMgal3IPO3J+vZG7gQCs/nAAGzkK
        """

    // MARK: - Lossless round trips

    func test_losslessRoundTrip_greyDepthsSignedAndUnsigned_returnTheSamePixels() throws {
        for (bitsAllocated, bitsStored) in [(8, 8), (16, 12), (16, 16)] {
            for signed in [false, true] {
                let shape = Shape(rows: 5, columns: 7, bitsAllocated: bitsAllocated, bitsStored: bitsStored,
                                  samplesPerPixel: 1, isSigned: signed)
                try assertRoundTrip(shape, "\(bitsStored) in \(bitsAllocated), signed \(signed)")
            }
        }
    }

    func test_losslessRoundTrip_everyBitsStored_returnsTheSamePixels() throws {
        for bitsStored in 1...16 {
            for signed in [false, true] {
                let shape = Shape(rows: 3, columns: 5, bitsAllocated: bitsStored <= 8 ? 8 : 16, bitsStored: bitsStored,
                                  samplesPerPixel: 1, isSigned: signed)
                try assertRoundTrip(shape, "Bits Stored \(bitsStored), signed \(signed)")
            }
        }
    }

    func test_losslessRoundTrip_signedExtremes_keepTwoComplementInTheContainer() throws {
        let shape12 = Shape(rows: 1, columns: 4, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: true)
        let pixels12 = Self.native([-2048, 2047, -1, 0], bitsAllocated: 16)
        XCTAssertEqual(Array(pixels12), [0x00, 0xF8, 0xFF, 0x07, 0xFF, 0xFF, 0x00, 0x00])
        let decoded12 = try decodePixels(try Codec.encodeLosslessFrame(pixels12, shape: shape12), .lossless, shape12)
        XCTAssertEqual(decoded12, pixels12)

        let shape16 = Shape(rows: 2, columns: 2, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 1, isSigned: true)
        let pixels16 = Self.native([-32_768, 32_767, -1, 0], bitsAllocated: 16)
        let decoded16 = try decodePixels(try Codec.encodeLosslessFrame(pixels16, shape: shape16), .lossless, shape16)
        XCTAssertEqual(decoded16, pixels16)

        let shape8 = Shape(rows: 1, columns: 3, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: true)
        let pixels8 = Self.native([-128, 127, -1], bitsAllocated: 8)
        let decoded8 = try decodePixels(try Codec.encodeLosslessFrame(pixels8, shape: shape8), .lossless, shape8)
        XCTAssertEqual(decoded8, pixels8)
    }

    func test_losslessRoundTrip_rgb8OddSizes_returnsTheSamePixels() throws {
        for (rows, columns) in [(5, 7), (1, 1), (3, 1), (33, 21)] {
            let shape = Shape(rows: rows, columns: columns, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3,
                              isSigned: false)
            try assertRoundTrip(shape, "RGB8 \(columns)x\(rows)")
        }
    }

    func test_losslessRoundTrip_spansSeveralGroups_returnsTheSamePixels() throws {
        let shape = Shape(rows: 300, columns: 270, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1,
                          isSigned: true)
        try assertRoundTrip(shape, "12-bit signed across groups")
    }

    func test_encodeLosslessFrame_writesANakedCodestream() throws {
        let shape = Shape(rows: 5, columns: 7, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        let codestream = try Codec.encodeLosslessFrame(Self.native(Self.samples(shape), bitsAllocated: 8), shape: shape)
        XCTAssertEqual(Array(codestream.prefix(2)), [0xFF, 0x0A])
    }

    // MARK: - Codestreams written by libjxl

    func test_decodeFrame_libjxlGrey12_isPixelExact() throws {
        let fragment = try Self.fixture(Self.grey12)
        let shape = Shape(rows: 5, columns: 7, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)
        var expected = (0..<5).flatMap { y in (0..<7).map { x in (x * 587 + y * 1291 + x * y * 31) % 4096 } }
        expected[expected.count - 1] = 4095
        let pixels = Self.native(expected, bitsAllocated: 16)
        XCTAssertEqual(try decodePixels(fragment, .lossless, shape), pixels)
        XCTAssertEqual(try decodePixels(fragment, .jpegXL, shape), pixels, "the reversible route of .112")
    }

    func test_decodeFrame_libjxlRGB16Container_isPixelExact() throws {
        let fragment = try Self.fixture(Self.rgb16)
        let shape = Shape(rows: 3, columns: 4, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 3, isSigned: false)
        let expected = (0..<3).flatMap { y in
            (0..<4).flatMap { x -> [Int] in
                let red = (x * 20_011 + y * 7_919) % 65_536
                return [red, 65_535 - red, (x * y * 12_345 + 999) % 65_536]
            }
        }
        XCTAssertEqual(try decodePixels(fragment, .lossless, shape), Self.native(expected, bitsAllocated: 16))
    }

    func test_decodeFrame_trailingPaddingByte_isStripped() throws {
        let grey = try Self.fixture(Self.grey12)
        let greyShape = Shape(rows: 5, columns: 7, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)
        XCTAssertEqual(grey.count % 2, 1, "the naked codestream has an odd length")
        XCTAssertEqual(try decodePixels(grey + Data([0]), .lossless, greyShape), try decodePixels(grey, .lossless, greyShape))

        // A container does not parse with the extra byte, so the decoder retries without it.
        let rgb = try Self.fixture(Self.rgb16)
        let rgbShape = Shape(rows: 3, columns: 4, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 3, isSigned: false)
        XCTAssertEqual(try decodePixels(rgb + Data([0]), .lossless, rgbShape), try decodePixels(rgb, .lossless, rgbShape))
    }

    // MARK: - JPEG recompression

    func test_decodeFrame_recompressedJPEG_returnsTheOriginalJPEG() throws {
        let fragment = try Self.fixture(Self.grey8Recompressed)
        let jpeg = try Self.fixture(Self.grey8JPEG)
        let shape = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        for syntax in [Codec.Syntax.jpegRecompression, .jpegXL] {
            guard case .jpeg(let rebuilt) = try Codec.decodeFrame(fragment, syntax: syntax, shape: shape) else {
                return XCTFail("\(syntax) must rebuild the JPEG")
            }
            XCTAssertEqual(rebuilt, jpeg, "\(syntax)")
            XCTAssertEqual(Array(rebuilt.prefix(2)), [0xFF, 0xD8], "SOI")
            XCTAssertEqual(Array(rebuilt.suffix(2)), [0xFF, 0xD9], "EOI")
        }
        XCTAssertEqual(fragment.count % 2, 1)
        guard case .jpeg(let padded) = try Codec.decodeFrame(fragment + Data([0]), syntax: .jpegRecompression, shape: shape) else {
            return XCTFail("a padded .111 fragment must rebuild the JPEG")
        }
        XCTAssertEqual(padded, jpeg)
    }

    func test_decodeFrame_recompressedJPEGOfAnotherShape_isAMismatch() throws {
        let fragment = try Self.fixture(Self.grey8Recompressed)
        expectFailure(.mismatch, "rows") {
            try Codec.decodeFrame(fragment, syntax: .jpegRecompression,
                                  shape: Shape(rows: 9, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false))
        }
        expectFailure(.mismatch, "components") {
            try Codec.decodeFrame(fragment, syntax: .jpegRecompression,
                                  shape: Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false))
        }
        expectFailure(.mismatch, ".112 with reconstruction data under a 16-bit shape") {
            try Codec.decodeFrame(fragment, syntax: .jpegXL,
                                  shape: Shape(rows: 8, columns: 16, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 1, isSigned: false))
        }
    }

    func test_decodeFrame_recompressedJPEGOfAnotherSize_isRefusedFromTheHeaderBeforeTheRebuild() throws {
        let fragment = try Self.fixture(Self.grey8Recompressed)
        // The header check words its refusal after the codestream; the check of a rebuilt JPEG names the JPEG.
        for syntax in [Codec.Syntax.jpegRecompression, .jpegXL] {
            for (rows, columns) in [(16, 8), (8, 15), (1, 1)] {
                let shape = Shape(rows: rows, columns: columns, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
                do throws(Codec.Failure) {
                    _ = try Codec.decodeFrame(fragment, syntax: syntax, shape: shape)
                    XCTFail("\(syntax) \(rows)x\(columns) must be refused")
                } catch {
                    XCTAssertEqual(error.kind, .mismatch, "\(error)")
                    XCTAssertTrue(error.reason.hasPrefix("codestream dimensions 16x8 do not match"), "\(error)")
                }
            }
        }
    }

    func test_decodeFrame_recompressedJPEGWhoseMetadataExpandsPastItsMarkers_isRefusedAtTheDeclaredSize() throws {
        // The recompressed fixture with its `jbrd` Brotli payload replaced by 809 bytes that expand to 1 GiB of
        // zeros. Its markers declare a few hundred bytes, so the rebuild stops there instead of expanding it all.
        let fragment = try Self.fixture(Self.grey8RecompressedMetadataBomb)
        XCTAssertEqual(fragment.count, 1_337)
        let shape = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        for syntax in [Codec.Syntax.jpegRecompression, .jpegXL] {
            do throws(Codec.Failure) {
                _ = try Codec.decodeFrame(fragment, syntax: syntax, shape: shape)
                XCTFail("\(syntax) must be refused")
            } catch {
                XCTAssertEqual(error.kind, .malformed, "\(error)")
                XCTAssertTrue(error.reason.contains("longer than the"), "\(error)")
            }
        }
    }

    // MARK: - Refusals

    func test_decodeFrame_headerContradictingTheShape_isRefusedBeforeDecoding() throws {
        // Each stream is cut after its image header, so a decode would fail as damage; a header that contradicts the
        // shape is refused first.
        let grey8 = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        let rgb8 = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false)
        let grey12 = Shape(rows: 8, columns: 16, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)
        let modularGrey = try Codec.encodeLosslessFrame(Self.native(Self.samples(grey8), bitsAllocated: 8), shape: grey8)
        let modularRGB = try Codec.encodeLosslessFrame(Self.native(Self.samples(rgb8), bitsAllocated: 8), shape: rgb8)
        let cases: [(String, Data, Codec.Syntax, Shape, Shape)] = [
            ("Modular grey 8-bit under Bits Stored 12", modularGrey, .lossless, grey8, grey12),
            ("Modular RGB under one sample", modularRGB, .lossless, rgb8, grey8),
            ("VarDCT grey 8-bit under Bits Stored 12", try Self.fixture(Self.grey8VarDCT), .jpegXL, grey8, grey12),
            ("VarDCT RGB under one sample", try Self.fixture(Self.rgb8VarDCT), .jpegXL, rgb8, grey8)
        ]
        for (label, stream, syntax, shape, contradicting) in cases {
            let header = stream.prefix(12)
            expectFailure(.malformed, "\(label): the cut stream under its own shape") {
                try Codec.decodeFrame(header, syntax: syntax, shape: shape)
            }
            expectFailure(.mismatch, label) { try Codec.decodeFrame(header, syntax: syntax, shape: contradicting) }
            expectFailure(.mismatch, "\(label), whole stream") {
                try Codec.decodeFrame(stream, syntax: syntax, shape: contradicting)
            }
        }
    }

    func test_decodeFrame_libjxlVarDCT_decodesToTheDeclaredSize() throws {
        let grey8 = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        let rgb8 = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false)
        XCTAssertEqual(try decodePixels(try Self.fixture(Self.grey8VarDCT), .jpegXL, grey8).count, 128)
        XCTAssertEqual(try decodePixels(try Self.fixture(Self.rgb8VarDCT), .jpegXL, rgb8).count, 384)
        expectFailure(.mismatch, "a lossy frame under .110") {
            try Codec.decodeFrame(try Self.fixture(Self.grey8VarDCT), syntax: .lossless, shape: grey8)
        }
    }

    func test_decodeFrame_insideACancelledTask_isCancelledNotARefusal() async throws {
        let grey8 = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        let frames: [(String, Data, Codec.Syntax)] = [
            ("JPEG rebuild", try Self.fixture(Self.grey8Recompressed), .jpegRecompression),
            ("general decoder", try Self.fixture(Self.grey8VarDCT), .jpegXL)
        ]
        for (label, fragment, syntax) in frames {
            let task = Task { () -> Codec.Failure? in
                withUnsafeCurrentTask { $0?.cancel() }
                do throws(Codec.Failure) {
                    _ = try Codec.decodeFrame(fragment, syntax: syntax, shape: grey8)
                    return nil
                } catch {
                    return error
                }
            }
            let failure = await task.value
            XCTAssertEqual(failure?.kind, .cancelled, "\(label): \(String(describing: failure))")
            XCTAssertNoThrow(try Codec.decodeFrame(fragment, syntax: syntax, shape: grey8), "\(label) outside the task")
        }
    }

    func test_decodeFrame_codecFailureReasons_nameTheCauseAlone() {
        let failure: Codec.Failure
        do {
            _ = try Codec.decodeFrame(
                Self.fixture(Self.grey12), syntax: .lossless,
                shape: Shape(rows: 7, columns: 5, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false))
            return XCTFail("a transposed shape must be refused")
        } catch let error as Codec.Failure {
            failure = error
        } catch {
            return XCTFail("\(error)")
        }
        XCTAssertEqual(failure.kind, .mismatch)
        XCTAssertTrue(failure.reason.hasPrefix("JXLDecoder: "), failure.reason)
        XCTAssertTrue(failure.reason.hasSuffix("codestream dimensions 7x5 differ from the expected 5x7"), failure.reason)
    }

    func test_decodeFrame_shapeDisagreeingWithTheCodestream_isAMismatch() throws {
        let shape = Shape(rows: 21, columns: 33, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)
        let codestream = try Codec.encodeLosslessFrame(Self.native(Self.samples(shape), bitsAllocated: 16), shape: shape)
        let disagreements: [(String, Shape)] = [
            ("rows", Shape(rows: 22, columns: 33, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)),
            ("columns", Shape(rows: 21, columns: 32, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)),
            ("Bits Stored", Shape(rows: 21, columns: 33, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 1, isSigned: false)),
            ("Samples per Pixel", Shape(rows: 21, columns: 33, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 3, isSigned: false))
        ]
        for (label, other) in disagreements {
            expectFailure(.mismatch, label) { try Codec.decodeFrame(codestream, syntax: .lossless, shape: other) }
        }
    }

    func test_decodeFrame_truncatedOrGarbageInput_isMalformed() throws {
        let shape = Shape(rows: 21, columns: 33, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false)
        let codestream = try Codec.encodeLosslessFrame(Self.native(Self.samples(shape), bitsAllocated: 8), shape: shape)
        for cut in stride(from: 0, to: codestream.count - 1, by: 3) {
            expectFailure(.malformed, "cut at \(cut)") {
                try Codec.decodeFrame(codestream.prefix(cut), syntax: .lossless, shape: shape)
            }
        }
        var state: UInt64 = 0x3447
        let garbage = Data((0..<512).map { _ -> UInt8 in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        })
        for syntax in Codec.Syntax.allCases {
            let greyShape = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
            expectFailure(.malformed, "garbage under \(syntax)") { try Codec.decodeFrame(garbage, syntax: syntax, shape: greyShape) }
            expectFailure(.malformed, "empty under \(syntax)") { try Codec.decodeFrame(Data(), syntax: syntax, shape: greyShape) }
        }
        let recompressed = try Self.fixture(Self.grey8Recompressed)
        let jpegShape = Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)
        expectFailure(.malformed, "a plain codestream under .111") {
            try Codec.decodeFrame(try Self.fixture(Self.grey12), syntax: .jpegRecompression, shape: jpegShape)
        }
        expectFailure(.malformed, "a truncated .111 container") {
            try Codec.decodeFrame(recompressed.prefix(recompressed.count / 2), syntax: .jpegRecompression, shape: jpegShape)
        }
    }

    func test_shapesOutsideTheContract_areUnsupportedBeforeDecoding() {
        let fragment = Data([0xFF, 0x0A])
        // Shapes refused under every syntax, then shapes refused only under JPEG recompression.
        let refused: [(String, Codec.Syntax, Shape)] = [
            ("no rows", .lossless, Shape(rows: 0, columns: 4, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)),
            ("too many columns", .lossless, Shape(rows: 4, columns: 16_385, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false)),
            ("Bits Allocated 12", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 12, bitsStored: 12, samplesPerPixel: 1, isSigned: false)),
            ("Bits Allocated 32", .jpegXL, Shape(rows: 4, columns: 4, bitsAllocated: 32, bitsStored: 32, samplesPerPixel: 1, isSigned: false)),
            ("Bits Stored 0", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 0, samplesPerPixel: 1, isSigned: false)),
            ("Bits Stored above the container", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 9, samplesPerPixel: 1, isSigned: false)),
            ("two samples", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 2, isSigned: false)),
            ("signed RGB", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: true)),
            ("RGB of 7 bits", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 7, samplesPerPixel: 3, isSigned: false)),
            ("RGB of 8 bits in 16", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 16, bitsStored: 8, samplesPerPixel: 3, isSigned: false)),
            ("above the sample limit", .lossless, Shape(rows: 16_384, columns: 16_384, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false)),
            ("hostile integers", .lossless, Shape(rows: Int.max, columns: Int.min, bitsAllocated: Int.min, bitsStored: Int.min, samplesPerPixel: Int.max, isSigned: true)),
            ("hostile Bits Stored", .lossless, Shape(rows: 4, columns: 4, bitsAllocated: 16, bitsStored: Int.min, samplesPerPixel: 1, isSigned: true))
        ]
        for (label, syntax, shape) in refused {
            expectFailure(.unsupported, "decode, \(label)") { try Codec.decodeFrame(fragment, syntax: syntax, shape: shape) }
            expectFailure(.unsupported, "encode, \(label)") { try Codec.encodeLosslessFrame(Data(count: 16), shape: shape) }
        }
        let recompressionOnly: [(String, Shape)] = [
            ("16-bit", Shape(rows: 4, columns: 4, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 1, isSigned: false)),
            ("signed", Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: true)),
            ("7-bit", Shape(rows: 4, columns: 4, bitsAllocated: 8, bitsStored: 7, samplesPerPixel: 1, isSigned: false))
        ]
        for (label, shape) in recompressionOnly {
            expectFailure(.unsupported, ".111, \(label)") { try Codec.decodeFrame(fragment, syntax: .jpegRecompression, shape: shape) }
        }
        let rgb16 = Shape(rows: 3, columns: 4, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 3, isSigned: false)
        expectFailure(.unsupported, "RGB above 8 bits is decoded, not encoded") {
            try Codec.encodeLosslessFrame(Data(count: 72), shape: rgb16)
        }
    }

    func test_encodeLosslessFrame_pixelsOutsideTheShape_areAMismatch() {
        let shape = Shape(rows: 2, columns: 2, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)
        expectFailure(.mismatch, "short") { try Codec.encodeLosslessFrame(Data(count: 7), shape: shape) }
        expectFailure(.mismatch, "long") { try Codec.encodeLosslessFrame(Data(count: 9), shape: shape) }
        expectFailure(.mismatch, "above Bits Stored") {
            try Codec.encodeLosslessFrame(Self.native([0, 1, 2, 4096], bitsAllocated: 16), shape: shape)
        }
        let signed = Shape(rows: 2, columns: 2, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: true)
        expectFailure(.mismatch, "a negative sample not sign-extended to the container") {
            try Codec.encodeLosslessFrame(Data([0x00, 0x08, 0, 0, 0, 0, 0, 0]), shape: signed)
        }
    }

    // MARK: - Hostile input and concurrency

    func test_mutatedFragments_failTypedOrDecodeToTheDeclaredSize() throws {
        let rgbShape = Shape(rows: 21, columns: 33, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 3, isSigned: false)
        let rgb = try Codec.encodeLosslessFrame(Self.native(Self.samples(rgbShape), bitsAllocated: 8), shape: rgbShape)
        let cases: [(String, Data, Codec.Syntax, Shape)] = [
            ("own RGB8", rgb, .lossless, rgbShape),
            ("libjxl grey12", try Self.fixture(Self.grey12), .lossless,
             Shape(rows: 5, columns: 7, bitsAllocated: 16, bitsStored: 12, samplesPerPixel: 1, isSigned: false)),
            ("libjxl RGB16", try Self.fixture(Self.rgb16), .jpegXL,
             Shape(rows: 3, columns: 4, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 3, isSigned: false)),
            ("libjxl .111", try Self.fixture(Self.grey8Recompressed), .jpegRecompression,
             Shape(rows: 8, columns: 16, bitsAllocated: 8, bitsStored: 8, samplesPerPixel: 1, isSigned: false))
        ]
        var refused = 0
        for (label, seed, syntax, shape) in cases {
            let expectedBytes = shape.rows * shape.columns * shape.samplesPerPixel * shape.bitsAllocated / 8
            for index in 0..<seed.count {
                for mask in [UInt8(0x01), 0x10, 0x80] {
                    var mutated = seed
                    mutated[mutated.startIndex + index] ^= mask
                    do {
                        switch try Codec.decodeFrame(mutated, syntax: syntax, shape: shape) {
                        case .pixels(let pixels):
                            XCTAssertEqual(pixels.count, expectedBytes, "\(label) byte \(index) ^ \(mask)")
                        case .jpeg(let jpeg):
                            XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8], "\(label) byte \(index) ^ \(mask)")
                        }
                    } catch {
                        refused += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(refused, 0)
    }

    func test_decodeFrame_onSeveralThreadsAtOnce_givesTheSamePixels() throws {
        let shape = Shape(rows: 64, columns: 48, bitsAllocated: 16, bitsStored: 16, samplesPerPixel: 1, isSigned: true)
        let pixels = Self.native(Self.samples(shape), bitsAllocated: 16)
        let codestream = try Codec.encodeLosslessFrame(pixels, shape: shape)
        let results = ResultSlots(count: 8)
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            if case .pixels(let decoded)? = try? Codec.decodeFrame(codestream, syntax: .lossless, shape: shape) {
                results.set(decoded, at: index)
            }
        }
        XCTAssertEqual(results.values, Array(repeating: Optional(pixels), count: 8))
    }

    // MARK: - Helpers

    private func assertRoundTrip(_ shape: Shape, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let pixels = Self.native(Self.samples(shape), bitsAllocated: shape.bitsAllocated)
        let codestream = try Codec.encodeLosslessFrame(pixels, shape: shape)
        XCTAssertEqual(try decodePixels(codestream, .lossless, shape), pixels, label, file: file, line: line)
        XCTAssertEqual(try decodePixels(codestream, .jpegXL, shape), pixels, "\(label) under .112", file: file, line: line)
    }

    private func decodePixels(_ fragment: Data, _ syntax: Codec.Syntax, _ shape: Shape) throws -> Data {
        guard case .pixels(let pixels) = try Codec.decodeFrame(fragment, syntax: syntax, shape: shape) else {
            XCTFail("\(syntax) must decode to pixels")
            return Data()
        }
        return pixels
    }

    private func expectFailure<Value>(
        _ kind: Codec.Failure.Kind, _ label: String, file: StaticString = #filePath, line: UInt = #line,
        _ body: () throws -> Value
    ) {
        do {
            _ = try body()
            XCTFail("\(label): expected a \(kind) failure", file: file, line: line)
        } catch let failure as Codec.Failure {
            XCTAssertEqual(failure.kind, kind, "\(label): \(failure)", file: file, line: line)
            XCTAssertFalse(failure.reason.isEmpty, label, file: file, line: line)
            // The codec's own development notes stay out of the public reason.
            XCTAssertFalse(failure.reason.contains("not yet implemented"), "\(label): \(failure)", file: file, line: line)
            XCTAssertFalse(failure.reason.contains("ROADMAP"), "\(label): \(failure)", file: file, line: line)
        } catch {
            XCTFail("\(label): unexpected \(error)", file: file, line: line)
        }
    }

    private static func fixture(_ base64: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64), "fixture base64")
    }

    /// Deterministic samples covering the whole Bits Stored range, both ends included.
    private static func samples(_ shape: Shape) -> [Int] {
        let count = shape.rows * shape.columns * shape.samplesPerPixel
        let low = shape.isSigned ? -(1 << (shape.bitsStored - 1)) : 0
        let high = shape.isSigned ? (1 << (shape.bitsStored - 1)) - 1 : (1 << shape.bitsStored) - 1
        var state = UInt64(truncatingIfNeeded: count &* 2_654_435_761 &+ shape.bitsStored)
        var values = (0..<count).map { _ -> Int in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return low + Int((state >> 33) % UInt64(high - low + 1))
        }
        values[0] = low
        values[count - 1] = high
        return values
    }

    /// Native Pixel Data: little-endian samples in the Bits Allocated container, negative values as two's complement.
    private static func native(_ samples: [Int], bitsAllocated: Int) -> Data {
        var data = Data(capacity: samples.count * bitsAllocated / 8)
        for value in samples {
            if bitsAllocated == 8 {
                data.append(UInt8(truncatingIfNeeded: value))
            } else {
                let sample = UInt16(truncatingIfNeeded: value)
                data.append(UInt8(sample & 0xFF))
                data.append(UInt8(sample >> 8))
            }
        }
        return data
    }
}

/// Results written from several threads, one slot each.
private final class ResultSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Data?]

    init(count: Int) {
        slots = Array(repeating: nil, count: count)
    }

    func set(_ value: Data, at index: Int) {
        lock.withLock { slots[index] = value }
    }

    var values: [Data?] {
        lock.withLock { slots }
    }
}
