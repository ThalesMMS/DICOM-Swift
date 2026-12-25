//
//  J2KRegionSampleWidthTests.swift
//  DicomCoreTests
//
//  A region of a JPEG 2000 image is copied with the bytes per sample the decoder wrote, never with those
//  the SIZ marker segment declares (#4066). The codestreams are written by the own encoder, and the Ssiz
//  byte is changed here.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomJPEG2000

/// Regions copied with the bytes per sample the decoder wrote (#4066).
final class J2KRegionSampleWidthTests: XCTestCase {
    private static let width = 40, height = 30
    private static let region = J2KRegion(x: 11, y: 7, width: 20, height: 15)
    private static let decoder = J2KDecoder(sampleByteOrder: .littleEndian)

    func test_regionOfMoreThan16DeclaredBits_isRefused() async throws {
        for bits in [17, 24, 38] {
            let codestream = try await Self.codestream(bits: 16, declaring: bits)
            for region in [Self.region, J2KRegion(x: 0, y: 0, width: Self.width, height: Self.height)] {
                do {
                    _ = try await Self.decoder.decodePartial(codestream, options: J2KPartialDecodingOptions(region: region))
                    XCTFail("\(bits) bits were accepted")
                } catch J2KError.invalidParameter(let reason) {
                    XCTAssertTrue(reason.contains("\(bits)"), reason)
                }
            }
        }
    }

    func test_region_equalsTheCropOfTheFullImage() async throws {
        for bits in [8, 12, 16] {
            let codestream = try await Self.codestream(bits: bits, declaring: bits)
            let bytes = bits <= 8 ? 1 : 2
            let full = try await [UInt8](Self.decoder.decode(codestream).components[0].data)
            let image = try await Self.decoder.decodePartial(codestream, options: J2KPartialDecodingOptions(region: Self.region))
            let crop = (Self.region.y..<(Self.region.y + Self.region.height)).flatMap { y in
                full[((y * Self.width + Self.region.x) * bytes)..<((y * Self.width + Self.region.x + Self.region.width) * bytes)]
            }
            XCTAssertEqual([UInt8](image.components[0].data), crop, "\(bits) bits")
        }
    }

    func test_componentThatDoesNotCoverTheRegion_isRefused() throws {
        func image(width: Int, bytes: Int) -> J2KImage {
            let component = J2KComponent(index: 0, bitDepth: 16, signed: false, width: width, height: Self.height, data: Data(count: bytes))
            return J2KImage(width: Self.width, height: Self.height, components: [component], colorSpace: .grayscale)
        }
        let whole = Self.width * Self.height * 2
        XCTAssertEqual(try Self.decoder.extractRegion(from: image(width: Self.width, bytes: whole), region: Self.region).width, Self.region.width)
        for (width, bytes) in [(Self.width, whole - 1), (Self.width, 0), (Self.width / 2, whole / 2)] {
            XCTAssertThrowsError(try Self.decoder.extractRegion(from: image(width: width, bytes: bytes), region: Self.region)) { error in
                guard case J2KError.invalidParameter = error else { return XCTFail("\(error)") }
            }
        }
    }

    /// The full and the reduced decode accept what they accepted.
    func test_fullAndReducedDecode_ofMoreThan16DeclaredBits_areUnchanged() async throws {
        let codestream = try await Self.codestream(bits: 16, declaring: 24)
        let full = try await Self.decoder.decode(codestream)
        XCTAssertEqual(full.components[0].data.count, Self.width * Self.height * 2)
        let reduced = try await Self.decoder.decodePartial(codestream, options: J2KPartialDecodingOptions(maxResolutionLevel: 1))
        XCTAssertEqual(reduced.components[0].data.count, (Self.width / 2) * (Self.height / 2) * 2)
        let upscaled = try await Self.decoder.decodeResolution(codestream, options: J2KResolutionDecodingOptions(level: 1, upscale: true))
        XCTAssertEqual(upscaled.components[0].data.count, Self.width * Self.height * 2)
    }

    /// A lossless codestream of two decomposition levels with its Ssiz byte changed to declare `declared` bits.
    private static func codestream(bits: Int, declaring declared: Int) async throws -> Data {
        let samples = (0..<(width * height)).map { ($0 * 197 + 31) % (1 << bits) }
        let data = bits <= 8 ? Data(samples.map(UInt8.init)) : Data(samples.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let component = J2KComponent(index: 0, bitDepth: bits, signed: false, width: width, height: height, data: data,
                                     sampleByteOrder: bits <= 8 ? nil : .littleEndian)
        var codestream = try await J2KEncoder(encodingConfiguration: J2KEncodingConfiguration(
            quality: 1, lossless: true, decompositionLevels: 2)).encode(
                J2KImage(width: width, height: height, components: [component], colorSpace: .grayscale))
        // SOC, the SIZ marker and 38 bytes of its segment come before the Ssiz of the first component.
        XCTAssertEqual(codestream[42], UInt8(bits - 1))
        codestream[42] = UInt8(declared - 1)
        return codestream
    }
}
