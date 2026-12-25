//
//  DicomPixelAttributeCorrectionTests.swift
//  DicomCoreTests
//
//  Issue #3342: High Bit 0 with Bits Stored above 1, and native Pixel Data under Bits Allocated 12, are read
//  as GDCM reads them (v3.2.2 and v3.2.3), and the correction is recorded. Synthetic objects only.
//
//  Thales Matheus Mendonça Santos — November 2026
//

import DicomCore
import Foundation
import XCTest

final class DicomPixelAttributeCorrectionTests: XCTestCase {
    private let samples: [UInt16] = [1, 500, 4_095, 2_048]

    func test_highBitZeroWithTwelveBitsStored_decodesLikeItsHighBitElevenTwin() throws {
        let twin = try decode(bitsAllocated: 16, highBit: 11, pixelData: words(samples))
        let repaired = try decode(bitsAllocated: 16, highBit: 0, pixelData: words(samples))
        XCTAssertEqual(storedValues(twin), samples)
        XCTAssertEqual(repaired.pixels, twin.pixels)
        XCTAssertEqual(repaired.metadata.highBit, 11)
        XCTAssertEqual(repaired.metadata.dataCorrections, [.highBit(declared: 0, used: 11)])
        XCTAssertEqual(twin.metadata.dataCorrections, [])
    }

    func test_otherInconsistentHighBit_keepsItsRefusal() {
        XCTAssertThrowsError(try decode(bitsAllocated: 16, highBit: 5, pixelData: words(samples))) {
            guard case DicomDecodedFrameReader.ReadError.decodeFailed = $0 else { return XCTFail("\($0)") }
        }
    }

    func test_nativeBitsAllocatedTwelve_holdingSixteenBitWords_decodesAsWords() throws {
        let frame = try decode(bitsAllocated: 12, highBit: 11, pixelData: words(samples))
        XCTAssertEqual(storedValues(frame), samples)
        XCTAssertEqual(frame.pixels, try decode(bitsAllocated: 16, highBit: 11, pixelData: words(samples)).pixels)
        XCTAssertEqual(frame.metadata.bitsAllocated, 16)
        XCTAssertEqual(frame.metadata.dataCorrections, [.bitsAllocatedTwelveHoldsWords])
    }

    func test_nativeBitsAllocatedTwelve_holdingPackedSamples_isUnpacked() throws {
        // Two samples share three bytes: (1, 500) and (4095, 2048).
        let packed = Data([0x01, 0x40, 0x1F, 0xFF, 0x0F, 0x80])
        let frame = try decode(bitsAllocated: 12, highBit: 11, pixelData: packed)
        XCTAssertEqual(storedValues(frame), samples)
        XCTAssertEqual(frame.metadata.dataCorrections, [.bitsAllocatedTwelvePacked])
    }

    func test_nativeBitsAllocatedTwelve_withAnotherLength_isRefusedWithItsOwnMessage() throws {
        // 4 x 4: 24 bytes packed, 32 bytes as words.
        let url = try write(bitsAllocated: 12, highBit: 11, rows: 4, pixelData: Data(count: 28))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try DicomDecodedFrameReader(contentsOf: url)) {
            guard case DICOMError.invalidDICOMFormat(let reason) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(reason, "Native Pixel Data under Bits Allocated 12 has 28 bytes: neither packed 12-bit "
                + "samples (24 bytes) nor 16-bit words (32 bytes)")
        }
    }

    /// Issue #4516: a file written from one with Bits Allocated 12 has 16-bit words, and says so.
    func test_filesWrittenFromBitsAllocatedTwelve_declareTheirSixteenBitWords() throws {
        let packed = Data([0x01, 0x40, 0x1F, 0xFF, 0x0F, 0x80])
        for (label, pixelData) in [("packed", packed), ("words", words(samples))] {
            let url = try write(bitsAllocated: 12, highBit: 11, rows: 2, pixelData: pixelData)
            defer { try? FileManager.default.removeItem(at: url) }
            let outputs = [
                ("tag edit", try DicomPart10Rewriter().rewrite(contentsOf: url, replacing: [
                    DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["AFTER"]))
                ]).fileData),
                ("new UIDs", try DicomPart10Rewriter().rewrite(contentsOf: url, uidValueReplacements: ["2.25.3342": "2.25.4516"]).fileData),
                ("without identity", try DicomAnonymizer().rewrite(contentsOf: url).fileData),
                ("implicit VR", try DicomTranscoder().transcode(contentsOf: url, to: .implicitVRLittleEndian)),
                ("RLE", try DicomTranscoder().transcode(contentsOf: url, to: .rleLossless))
            ]
            for (operation, output) in outputs {
                let decoder = try DCMDecoder(data: output)
                XCTAssertEqual(decoder.dataSet.int(for: .bitsAllocated), 16, "\(label), \(operation)")
                XCTAssertEqual(decoder.dataSet.int(for: .bitsStored), 12, "\(label), \(operation)")
                XCTAssertEqual(decoder.dataSet.int(for: .highBit), 11, "\(label), \(operation)")
                XCTAssertEqual(decoder.pixelDataCorrections, [], "\(label), \(operation)")
                XCTAssertEqual(try DicomDecodedFrameReader(decoder: decoder).frame(at: 0).pixels, .gray16(samples), "\(label), \(operation)")
                if operation != "RLE" {
                    let written = try DicomPart10PixelDataPreserver.dataSet(from: decoder)
                    XCTAssertEqual(written[.pixelData]?.bytesValue, words(samples), "\(label), \(operation)")
                }
            }
        }
    }

    // MARK: - Fixtures

    private func words(_ values: [UInt16]) -> Data {
        var data = Data()
        for value in values { data.append(UInt8(value & 0xFF)); data.append(UInt8(value >> 8)) }
        return data
    }

    /// The Data-backed frame: the path that checks the declared bit layout against the stored bytes.
    private func decode(bitsAllocated: UInt, highBit: UInt, pixelData: Data) throws -> DicomDataBackedDecodedFrame {
        let url = try write(bitsAllocated: bitsAllocated, highBit: highBit, rows: 2, pixelData: pixelData)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try DicomDecodedFrameReader(contentsOf: url)
        XCTAssertEqual(try reader.frame(at: 0).pixels, .gray16(samples), "the typed frame agrees")
        return try reader.dataBackedFrame(at: 0)
    }

    private func storedValues(_ frame: DicomDataBackedDecodedFrame) -> [UInt16] {
        let bytes = [UInt8](frame.pixels.data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map {
            frame.pixels.byteOrder == .bigEndian ? UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1])
                : UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
        }
    }

    private func write(bitsAllocated: UInt, highBit: UInt, rows: UInt, pixelData: Data) throws -> URL {
        func unsigned(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
        }
        func text(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        let dataSet = DicomDataSet(elements: [
            text(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.4"), text(.sopInstanceUID, .UI, "2.25.3342"),
            text(.modality, .CS, "MR"), unsigned(.samplesPerPixel, 1), text(.photometricInterpretation, .CS, "MONOCHROME2"),
            unsigned(.rows, rows), unsigned(.columns, rows), unsigned(.bitsAllocated, bitsAllocated),
            unsigned(.bitsStored, 12), unsigned(.highBit, highBit), unsigned(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(pixelData))
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("correction-\(UUID().uuidString).dcm")
        try DicomDataSetWriter.part10Data(from: dataSet).write(to: url)
        return url
    }
}
