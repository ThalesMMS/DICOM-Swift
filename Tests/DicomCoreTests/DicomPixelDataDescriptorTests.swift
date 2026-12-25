//
//  DicomPixelDataDescriptorTests.swift
//  DicomCoreTests
//
//  Checks pixel-layout overflow and bit-level boundaries for packed single-bit frames.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import XCTest
@testable import DicomCore

final class DicomPixelDataDescriptorTests: XCTestCase {
    func test_overflowingSampleWidth_rejectsLayoutWithoutTrapping() {
        XCTAssertNil(DicomPixelDataDescriptor(
            rows: 1, columns: 1, numberOfFrames: 1,
            bitsAllocated: Int.max, bitsStored: 1, highBit: 0,
            pixelRepresentation: 0, samplesPerPixel: 1, planarConfiguration: nil,
            photometricInterpretation: "MONOCHROME2", pixelDataOffset: 0
        ))
    }

    func test_overflowingAbsoluteBitRange_rejectsLayoutBeforeFrameAllocation() {
        for offset in [Int.max, Int.max / 8] {
            XCTAssertNil(DicomPixelDataDescriptor(
                rows: 1, columns: 1, numberOfFrames: 2,
                bitsAllocated: 8, bitsStored: 8, highBit: 7,
                pixelRepresentation: 0, samplesPerPixel: 1, planarConfiguration: nil,
                photometricInterpretation: "MONOCHROME2", pixelDataOffset: offset
            ))
        }
    }

    func test_nonByteAlignedSingleBitFrames_trackBitGranularBoundaries() throws {
        let descriptor = try XCTUnwrap(DicomPixelDataDescriptor(
            rows: 1,
            columns: 3,
            numberOfFrames: 2,
            bitsAllocated: 1,
            bitsStored: 1,
            highBit: 0,
            pixelRepresentation: 0,
            samplesPerPixel: 1,
            planarConfiguration: nil,
            photometricInterpretation: "MONOCHROME2",
            pixelDataOffset: 100
        ))

        XCTAssertEqual(descriptor.bitsPerFrame, 3)
        XCTAssertEqual(descriptor.totalPixelBytes, 1)
        XCTAssertEqual(descriptor.frameBitOffsets, [800, 803])
        XCTAssertEqual(descriptor.frameOffsets, [100, 100])
        XCTAssertEqual(descriptor.bitRange(forFrame: 0), 800..<803)
        XCTAssertEqual(descriptor.bitRange(forFrame: 1), 803..<806)
        XCTAssertEqual(descriptor.byteRange(forFrame: 0), 100..<101)
        XCTAssertEqual(descriptor.byteRange(forFrame: 1), 100..<101)
    }

    func test_hugeFrameCount_layoutAnswersForAnyFrameWithoutAnOffsetPerFrame() throws {
        let frames = 999_999_999_999
        let descriptor = try XCTUnwrap(DicomPixelDataDescriptor(
            rows: 512, columns: 512, numberOfFrames: frames,
            bitsAllocated: 16, bitsStored: 16, highBit: 15,
            pixelRepresentation: 0, samplesPerPixel: 1, planarConfiguration: nil,
            photometricInterpretation: "MONOCHROME2", pixelDataOffset: 100
        ))

        let last = 100 + (frames - 1) * 524_288
        XCTAssertEqual(descriptor.byteRange(forFrame: frames - 1), last..<(last + 524_288))
        XCTAssertNil(descriptor.byteRange(forFrame: frames))
    }

    func test_frameOffsets_matchTheRangeOfEachFrame() throws {
        for (rows, columns, bits) in [(3, 5, 1), (7, 1, 1), (4, 2, 1), (3, 5, 8), (2, 3, 16)] {
            let descriptor = try XCTUnwrap(DicomPixelDataDescriptor(
                rows: rows, columns: columns, numberOfFrames: 9,
                bitsAllocated: bits, bitsStored: bits, highBit: bits - 1,
                pixelRepresentation: 0, samplesPerPixel: 1, planarConfiguration: nil,
                photometricInterpretation: "MONOCHROME2", pixelDataOffset: 11
            ))
            let expected = (0..<9).map { 11 * 8 + $0 * rows * columns * bits }

            XCTAssertEqual(descriptor.frameBitOffsets, expected)
            XCTAssertEqual(descriptor.frameOffsets, expected.map { $0 / 8 })
            XCTAssertEqual((0..<9).map { descriptor.bitRange(forFrame: $0)?.lowerBound }, expected)
            XCTAssertEqual((0..<9).map { descriptor.byteRange(forFrame: $0)?.lowerBound }, expected.map { $0 / 8 })
        }
    }

    func test_declaredFramesBeyondTheFile_haveNoLayoutAndCountOnlyStorableFrames() throws {
        for declared in [3, 3_000_000_000, 999_999_999_999, Int.max] {
            let url = try makeTemporaryDICOM(
                bitsAllocated: 8,
                bitsStored: 8,
                highBit: 7,
                pixelRepresentation: 0,
                samplesPerPixel: 1,
                width: 2,
                height: 2,
                numberOfFrames: declared,
                pixelBytes: Array(UInt8(0)..<UInt8(8))
            )
            defer { try? FileManager.default.removeItem(at: url) }

            let decoder = try DCMDecoder(contentsOf: url)

            XCTAssertEqual(decoder.nImages, declared)
            XCTAssertNil(decoder.pixelDataDescriptor)
            XCTAssertNil(decoder.getAllFrames())
            XCTAssertEqual(decoder.storableFrameCount, 2)
            let reader = DicomDecodedFrameReader(decoder: decoder)
            XCTAssertEqual(reader.frameCount, 2)
            XCTAssertThrowsError(try reader.frame(at: 0))
        }
    }

    /// Pixels kept at a Pixel Data Provider URL leave nothing in the file to measure the declared frames by.
    func test_framesAtAProviderURL_keepTheDeclaredCountUpToALimit() throws {
        for (declared, expected) in [(10, 10), (999_999_999_999, 100_000)] {
            let dataSet = DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
                DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS, value: .strings(["MONOCHROME2"])),
                DicomDataElement(tag: DicomTag.numberOfFrames.rawValue, vr: .IS, value: .strings(["\(declared)"])),
                DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([512])),
                DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([512])),
                DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16])),
                DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([16])),
                DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([15])),
                DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US, value: .unsignedIntegers([0])),
                DicomDataElement(tag: DicomTag.pixelDataProviderURL.rawValue, vr: .UR, value: .strings(["https://example.test/jpip"]))
            ])
            let decoder = try DCMDecoder(data: DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
                transferSyntax: .jpipReferenced, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.7.3",
                mediaStorageSOPInstanceUID: "2.25.373401"
            )))

            XCTAssertEqual(decoder.nImages, declared)
            XCTAssertEqual(decoder.storableFrameCount, expected)
            XCTAssertEqual(DicomDecodedFrameReader(decoder: decoder).frameCount, expected)
        }
    }

    func testSingleFrame16BitUnsignedDescriptorAndFrameAccess() throws {
        let pixelBytes = littleEndianBytes(values: [UInt16(1), UInt16(2), UInt16(3), UInt16(4)])
        let url = try makeTemporaryDICOM(
            bitsAllocated: 16,
            bitsStored: 16,
            highBit: 15,
            pixelRepresentation: 0,
            samplesPerPixel: 1,
            width: 2,
            height: 2,
            numberOfFrames: 1,
            pixelBytes: pixelBytes
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)

        XCTAssertTrue(decoder.pixelsNotLoaded)
        XCTAssertEqual(descriptor.rows, 2)
        XCTAssertEqual(descriptor.columns, 2)
        XCTAssertEqual(descriptor.numberOfFrames, 1)
        XCTAssertEqual(descriptor.bitsAllocated, 16)
        XCTAssertEqual(descriptor.bitsStored, 16)
        XCTAssertEqual(descriptor.highBit, 15)
        XCTAssertEqual(descriptor.pixelRepresentation, 0)
        XCTAssertEqual(descriptor.samplesPerPixel, 1)
        XCTAssertNil(descriptor.planarConfiguration)
        XCTAssertEqual(descriptor.photometricInterpretation, "MONOCHROME2")
        XCTAssertEqual(descriptor.bytesPerSample, 2)
        XCTAssertEqual(descriptor.bytesPerFrame, pixelBytes.count)
        XCTAssertEqual(descriptor.totalPixelBytes, pixelBytes.count)
        XCTAssertEqual(descriptor.frameOffsets, [descriptor.pixelDataOffset])

        let frame = try XCTUnwrap(decoder.getFrame(0))
        XCTAssertEqual(frame.index, 0)
        XCTAssertEqual(frame.data, Data(pixelBytes))
        XCTAssertEqual(frame.byteRange, descriptor.byteRange(forFrame: 0))
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    func testMultiFrame8BitUnsignedFrameRangeAccess() throws {
        let pixelBytes = Array(UInt8(0)..<UInt8(12))
        let url = try makeTemporaryDICOM(
            bitsAllocated: 8,
            bitsStored: 8,
            highBit: 7,
            pixelRepresentation: 0,
            samplesPerPixel: 1,
            width: 2,
            height: 2,
            numberOfFrames: 3,
            pixelBytes: pixelBytes
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)

        XCTAssertEqual(descriptor.numberOfFrames, 3)
        XCTAssertEqual(descriptor.bytesPerSample, 1)
        XCTAssertEqual(descriptor.bytesPerFrame, 4)
        XCTAssertEqual(descriptor.totalPixelBytes, 12)
        XCTAssertEqual(descriptor.frameOffsets, [
            descriptor.pixelDataOffset,
            descriptor.pixelDataOffset + 4,
            descriptor.pixelDataOffset + 8
        ])
        XCTAssertEqual(decoder.getFrame(1)?.data, Data([4, 5, 6, 7]))

        let frames = try XCTUnwrap(decoder.getFrames(1..<3))
        XCTAssertEqual(frames.map(\.index), [1, 2])
        XCTAssertEqual(frames.map(\.data), [Data([4, 5, 6, 7]), Data([8, 9, 10, 11])])

        let allFrames = try XCTUnwrap(decoder.getAllFrames())
        XCTAssertEqual(allFrames.map(\.index), [0, 1, 2])
        XCTAssertEqual(allFrames.map(\.data), [
            Data([0, 1, 2, 3]),
            Data([4, 5, 6, 7]),
            Data([8, 9, 10, 11])
        ])
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    func testMultiFrame16BitSignedDescriptor() throws {
        let pixelBytes = littleEndianBytes(values: [Int16(-1), Int16(2), Int16(-3), Int16(4)])
        let url = try makeTemporaryDICOM(
            bitsAllocated: 16,
            bitsStored: 16,
            highBit: 15,
            pixelRepresentation: 1,
            samplesPerPixel: 1,
            width: 2,
            height: 1,
            numberOfFrames: 2,
            pixelBytes: pixelBytes
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)

        XCTAssertTrue(descriptor.isSigned)
        XCTAssertEqual(descriptor.numberOfFrames, 2)
        XCTAssertEqual(descriptor.bytesPerFrame, 4)
        XCTAssertEqual(decoder.getFrame(0)?.data, Data(littleEndianBytes(values: [Int16(-1), Int16(2)])))
        XCTAssertEqual(decoder.getFrame(1)?.data, Data(littleEndianBytes(values: [Int16(-3), Int16(4)])))
    }

    func testSingleFrame8BitSignedDescriptor() throws {
        let pixelBytes: [UInt8] = [0x80, 0x7F]
        let url = try makeTemporaryDICOM(
            bitsAllocated: 8,
            bitsStored: 8,
            highBit: 7,
            pixelRepresentation: 1,
            samplesPerPixel: 1,
            width: 2,
            height: 1,
            numberOfFrames: 1,
            pixelBytes: pixelBytes
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)

        XCTAssertTrue(descriptor.isSigned)
        XCTAssertEqual(descriptor.bytesPerFrame, 2)
        XCTAssertEqual(decoder.getFrame(0)?.data, Data(pixelBytes))
    }

    func testFrameAccessRejectsInvalidRanges() throws {
        let url = try makeTemporaryDICOM(
            bitsAllocated: 8,
            bitsStored: 8,
            highBit: 7,
            pixelRepresentation: 0,
            samplesPerPixel: 1,
            width: 2,
            height: 2,
            numberOfFrames: 2,
            pixelBytes: Array(UInt8(0)..<UInt8(8))
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)

        XCTAssertNil(decoder.getFrame(-1))
        XCTAssertNil(decoder.getFrame(2))
        XCTAssertNil(decoder.getFrames(1..<1))
        XCTAssertNil(decoder.getFrames(0..<3))
    }

    func testDescriptorRejectsTruncatedMultiframePayload() throws {
        let url = try makeTemporaryDICOM(
            bitsAllocated: 16,
            bitsStored: 16,
            highBit: 15,
            pixelRepresentation: 0,
            samplesPerPixel: 1,
            width: 2,
            height: 2,
            numberOfFrames: 2,
            pixelBytes: littleEndianBytes(values: [UInt16(1), UInt16(2), UInt16(3), UInt16(4)])
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)

        XCTAssertNil(decoder.pixelDataDescriptor)
        XCTAssertNil(decoder.getFrame(0))
    }

    private func makeTemporaryDICOM(
        bitsAllocated: UInt16,
        bitsStored: UInt16,
        highBit: UInt16,
        pixelRepresentation: UInt16,
        samplesPerPixel: UInt16,
        width: UInt16,
        height: UInt16,
        numberOfFrames: Int,
        pixelBytes: [UInt8]
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixel_descriptor_\(UUID().uuidString).dcm")
        var data = Data()
        data.append(Data(count: 128))
        data.append(contentsOf: "DICM".utf8)

        appendUS(&data, group: 0x0028, element: 0x0010, value: height)
        appendUS(&data, group: 0x0028, element: 0x0011, value: width)
        appendUS(&data, group: 0x0028, element: 0x0002, value: samplesPerPixel)
        appendCS(&data, group: 0x0028, element: 0x0004, value: samplesPerPixel == 3 ? "RGB" : "MONOCHROME2")
        if numberOfFrames > 1 {
            appendIS(&data, group: 0x0028, element: 0x0008, value: String(numberOfFrames))
        }
        appendUS(&data, group: 0x0028, element: 0x0100, value: bitsAllocated)
        appendUS(&data, group: 0x0028, element: 0x0101, value: bitsStored)
        appendUS(&data, group: 0x0028, element: 0x0102, value: highBit)
        appendUS(&data, group: 0x0028, element: 0x0103, value: pixelRepresentation)

        data.append(contentsOf: [0xE0, 0x7F, 0x10, 0x00])
        data.append(contentsOf: bitsAllocated == 8 ? Array("OB".utf8) : Array("OW".utf8))
        data.append(contentsOf: [0x00, 0x00])
        data.append(contentsOf: withUnsafeBytes(of: UInt32(pixelBytes.count).littleEndian) { Array($0) })
        data.append(contentsOf: pixelBytes)

        try data.write(to: url)
        return url
    }

    private func appendUS(_ data: inout Data, group: UInt16, element: UInt16, value: UInt16) {
        data.append(contentsOf: withUnsafeBytes(of: group.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: element.littleEndian) { Array($0) })
        data.append(contentsOf: "US".utf8)
        data.append(contentsOf: [0x02, 0x00])
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }

    private func appendCS(_ data: inout Data, group: UInt16, element: UInt16, value: String) {
        appendString(data: &data, group: group, element: element, vr: "CS", value: value)
    }

    private func appendIS(_ data: inout Data, group: UInt16, element: UInt16, value: String) {
        appendString(data: &data, group: group, element: element, vr: "IS", value: value)
    }

    private func appendString(data: inout Data, group: UInt16, element: UInt16, vr: String, value: String) {
        var bytes = Array(value.utf8)
        if bytes.count % 2 != 0 {
            bytes.append(0x20)
        }
        data.append(contentsOf: withUnsafeBytes(of: group.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: element.littleEndian) { Array($0) })
        data.append(contentsOf: vr.utf8)
        data.append(UInt8(bytes.count & 0xFF))
        data.append(UInt8((bytes.count >> 8) & 0xFF))
        data.append(contentsOf: bytes)
    }

    private func littleEndianBytes(values: [UInt16]) -> [UInt8] {
        values.flatMap { value in
            withUnsafeBytes(of: value.littleEndian) { Array($0) }
        }
    }

    private func littleEndianBytes(values: [Int16]) -> [UInt8] {
        values.flatMap { value in
            withUnsafeBytes(of: value.littleEndian) { Array($0) }
        }
    }
}
