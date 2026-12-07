//
//  DicomSourceFrameIndexTwelveBitTests.swift
//  DicomCoreTests
//
//  Issue #3362: native Pixel Data under Bits Allocated 12 read frame by frame through the frame index, as
//  `DCMDecoder` reads the whole file (issue #3342): 16-bit words as they are, packed 12-bit samples unpacked,
//  any other length refused with its own message. Synthetic objects only.
//
//  Thales Matheus Mendonça Santos — November 2026
//

import DicomCore
import Foundation
import XCTest

final class DicomSourceFrameIndexTwelveBitTests: XCTestCase {
    /// 3 × 3 pixels: nine samples, so the second frame of packed samples starts half a byte in.
    private let frames: [[UInt16]] = [
        [1, 500, 4_095, 2_048, 7, 0, 3_000, 16, 255],
        [4_095, 0, 1_234, 9, 2_047, 2_049, 1, 4_000, 77],
        [10, 20, 30, 40, 50, 60, 70, 80, 4_094]
    ]

    func test_nativeBitsAllocatedTwelve_holdingSixteenBitWords_decodesEveryFrameLikeItsSixteenBitTwin() async throws {
        let words = Self.words(frames.flatMap { $0 })
        let twin = try await DicomSourceFrameSession.open(source: DicomByteSource(data: Self.object(bitsAllocated: 16, pixelData: words)))
        let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: Self.object(bitsAllocated: 12, pixelData: words)))
        for (index, samples) in frames.enumerated() {
            let frame = try await session.frame(at: index)
            let expected = try await twin.frame(at: index)
            XCTAssertEqual(frame.pixels, .gray16(samples), "frame \(index)")
            XCTAssertEqual(frame.pixels, expected.pixels, "frame \(index)")
            XCTAssertEqual(frame.metadata.bitsAllocated, 16)
            XCTAssertEqual(frame.metadata.dataCorrections, [.bitsAllocatedTwelveHoldsWords])
            let backed = try await session.dataBackedFrame(at: index)
            let expectedBacked = try await twin.dataBackedFrame(at: index)
            XCTAssertEqual(backed.pixels, expectedBacked.pixels, "frame \(index)")
        }
    }

    func test_nativeBitsAllocatedTwelve_holdingPackedSamples_unpacksFramesThatStartHalfAByteIn() async throws {
        let packed = Self.packed(frames.flatMap { $0 })
        XCTAssertEqual(packed.count, 41, "27 samples of 12 bits")
        // The writer pads the odd value; a source that left the pad out is read the same way.
        for pixelData in [packed, packed + Data([0])] {
            let session = try await DicomSourceFrameSession.open(source: DicomByteSource(
                data: Self.object(bitsAllocated: 12, pixelData: pixelData, evenLength: pixelData.count.isMultiple(of: 2))))
            for (index, samples) in frames.enumerated() {
                let frame = try await session.frame(at: index)
                XCTAssertEqual(frame.pixels, .gray16(samples), "frame \(index)")
                XCTAssertEqual(frame.metadata.bitsAllocated, 16)
                XCTAssertEqual(frame.metadata.dataCorrections, [.bitsAllocatedTwelvePacked])
            }
        }
    }

    func test_nativeBitsAllocatedTwelve_withAnotherLength_isRefusedWithItsOwnMessage() async throws {
        // 27 samples: 41 bytes packed (42 padded), 54 bytes as words.
        let source = DicomByteSource(data: try Self.object(bitsAllocated: 12, pixelData: Data(count: 48)))
        do {
            _ = try await DicomSourceFrameSession.open(source: source)
            XCTFail("a length that is neither layout must be refused")
        } catch DicomSourceFrameIndex.Failure.unsupportedLayout(let reason) {
            XCTAssertEqual(reason, "Native Pixel Data under Bits Allocated 12 has 48 bytes: neither packed 12-bit "
                + "samples (41 bytes) nor 16-bit words (54 bytes)")
        }
    }

    // MARK: - Fixtures

    private static func words(_ values: [UInt16]) -> Data {
        var data = Data()
        for value in values { data.append(UInt8(value & 0xFF)); data.append(UInt8(value >> 8)) }
        return data
    }

    /// Two samples share three bytes: the first takes the low nibble of the middle byte.
    private static func packed(_ values: [UInt16]) -> Data {
        var data = Data(count: (values.count * 12 + 7) / 8)
        for (index, value) in values.enumerated() {
            let byte = index / 2 * 3
            if index.isMultiple(of: 2) {
                data[byte] = UInt8(value & 0xFF)
                data[byte + 1] |= UInt8(value >> 8)
            } else {
                data[byte + 1] |= UInt8((value & 0x0F) << 4)
                data[byte + 2] = UInt8(value >> 4)
            }
        }
        return data
    }

    private static func object(bitsAllocated: UInt, pixelData: Data, evenLength: Bool = true) throws -> Data {
        func unsigned(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
        }
        func text(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        var object = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            text(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.4"), text(.sopInstanceUID, .UI, "2.25.3362"),
            text(.modality, .CS, "MR"), unsigned(.samplesPerPixel, 1), text(.photometricInterpretation, .CS, "MONOCHROME2"),
            text(.numberOfFrames, .IS, "3"), unsigned(.rows, 3), unsigned(.columns, 3),
            unsigned(.bitsAllocated, bitsAllocated), unsigned(.bitsStored, 12), unsigned(.highBit, 11),
            unsigned(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(pixelData))
        ]))
        if !evenLength {
            // The value was written with its pad byte: declare the odd length and drop the pad.
            XCTAssertEqual(object.last, 0)
            object.removeLast()
            let length = UInt32(pixelData.count)
            let lengthOffset = object.count - pixelData.count - 4
            for byte in 0..<4 { object[lengthOffset + byte] = UInt8(truncatingIfNeeded: length >> (8 * UInt32(byte))) }
        }
        return object
    }
}
