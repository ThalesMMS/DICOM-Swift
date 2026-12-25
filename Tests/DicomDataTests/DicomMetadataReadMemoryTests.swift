//
//  DicomMetadataReadMemoryTests.swift
//  DicomDataTests
//
//  Measures what a metadata read of a data set with a large binary value outside Pixel Data costs in
//  memory, and checks that a metadata read can skip Float and Double Float Pixel Data (issue #3388).
//
//  Measured on this input before the change, 64 MiB values, one case per process: Float Pixel Data (OF)
//  peak +256 MiB, Double Float Pixel Data (OD) peak +130 MiB, Encapsulated Document (OB) peak +2 MiB.
//
//  Issue #3422 decodes each numeric value into one array. Release build, same input, one case per process,
//  before -> after: OF (Float Pixel Data and Point Coordinates Data alike) +258 -> +130 MiB, OD +130 -> +66 MiB,
//  OL +194 -> +130 MiB; the recovering read of a skipped OF or OD +2 MiB; OB unchanged at +2 MiB.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomData

final class DicomMetadataReadMemoryTests: XCTestCase {
    private static let valueBytes = 64 * 1024 * 1024

    func test_floatPixelData_skippedOnRequest_keepsTheElementAndCostsNoMemory() throws {
        for (tag, vr) in [(0x7FE0_0008, DicomVR.OF), (0x7FE0_0009, .OD)] {
            let wire = Self.wire(tag: tag, vr: vr.code, valueBytes: Self.valueBytes) + Self.trailingPadding
            var dataSet: DicomDataSet?
            let peak = try Self.peakFootprintIncrease {
                dataSet = try DicomDataSetParser.dataSet(from: wire, startingAt: 0, skippingFloatingPointPixelData: true)
            }
            print(String(format: "#3388 %@ pixel data %d MiB, skipped: metadata read peak +%.1f MiB", vr.code,
                         Self.valueBytes >> 20, Double(peak) / 1_048_576))

            XCTAssertEqual(dataSet?.string(for: 0x0008_0060), "MR")
            XCTAssertEqual(dataSet?[tag]?.vr, vr, "the element stays as evidence of the pixels")
            XCTAssertEqual(dataSet?[tag]?.value, .empty)
            XCTAssertNotNil(dataSet?[0xFFFC_FFFC], "the elements after the skipped value are read")
            XCTAssertLessThan(peak, Self.valueBytes / 8)
        }
    }

    func test_floatPixelData_readByDefault_keepsItsValues() throws {
        for (tag, vr) in [(0x7FE0_0008, "OF"), (0x7FE0_0009, "OD")] {
            let wire = Self.wire(tag: tag, vr: vr, valueBytes: 16)
            let expected = vr == "OF"
                ? DicomDataValue.floats(Array(repeating: Double(Float(bitPattern: 0x3F3F_3F3F)), count: 4))
                : .floats(Array(repeating: Double(bitPattern: 0x3F3F_3F3F_3F3F_3F3F), count: 2))
            XCTAssertEqual(try DicomDataSetParser.dataSet(from: wire)[tag]?.value, expected)
            XCTAssertEqual(try DicomDataSetParser.dataSet(from: wire, startingAt: 0)[tag]?.value, expected)
        }
    }

    func test_floatPixelDataInsideAnItem_isNotSkipped() throws {
        let item = Self.wire(tag: 0x7FE0_0008, vr: "OF", valueBytes: 8).dropFirst(10)
        var wire = Data([0x08, 0x00, 0x15, 0x11, 0x53, 0x51, 0, 0])
        wire.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: (item.count + 8) >> (8 * $0)) })
        wire.append(contentsOf: [0xFE, 0xFF, 0x00, 0xE0] + (0..<4).map { UInt8(truncatingIfNeeded: item.count >> (8 * $0)) })
        wire.append(item)
        let dataSet = try DicomDataSetParser.dataSet(from: wire, startingAt: 0, skippingFloatingPointPixelData: true)
        guard case .sequence(let items)? = dataSet[0x0008_1115]?.value else { return XCTFail("no sequence") }
        XCTAssertEqual(items.first?.dataSet[0x7FE0_0008]?.value,
                       .floats(Array(repeating: Double(Float(bitPattern: 0x3F3F_3F3F)), count: 2)))
    }

    func test_skippedFloatPixelData_cutShortStillThrows() {
        let wire = Self.wire(tag: 0x7FE0_0008, vr: "OF", valueBytes: 64).dropLast(4)
        XCTAssertThrowsError(try DicomDataSetParser.dataSet(from: Data(wire), startingAt: 0,
                                                            skippingFloatingPointPixelData: true))
    }

    /// Issue #3422: the recovering reads honour the request too, in the result and in what the read costs.
    func test_recoveringReads_skipFloatPixelDataOnRequest() throws {
        for (tag, vr) in [(0x7FE0_0008, DicomVR.OF), (0x7FE0_0009, .OD)] {
            let small = Self.wire(tag: tag, vr: vr.code, valueBytes: 16) + Self.trailingPadding
            let reads: [(String, (Data, Bool) throws -> DicomDataSetReadResult)] = [
                ("read", { try DicomDataSetParser.read(from: $0, mode: .recover, skippingFloatingPointPixelData: $1) }),
                ("readPartial", { try DicomDataSetParser.readPartial(from: $0, skippingFloatingPointPixelData: $1) })
            ]
            for (name, read) in reads {
                let skipped = try read(small, true).dataSet
                XCTAssertEqual(skipped[tag]?.vr, vr, name)
                XCTAssertEqual(skipped[tag]?.value, .empty, name)
                XCTAssertNotNil(skipped[0xFFFC_FFFC], "the elements after the skipped value are read: \(name)")
                XCTAssertEqual(try read(small, false).dataSet[tag]?.value.vm.count, vr == .OF ? 4 : 2, name)
            }

            let wire = Self.wire(tag: tag, vr: vr.code, valueBytes: Self.valueBytes) + Self.trailingPadding
            var result: DicomDataSetReadResult?
            let peak = try Self.peakFootprintIncrease {
                result = try DicomDataSetParser.read(from: wire, mode: .recover, skippingFloatingPointPixelData: true)
            }
            print(String(format: "#3422 %@ pixel data %d MiB, skipped: recovering read peak +%.1f MiB", vr.code,
                         Self.valueBytes >> 20, Double(peak) / 1_048_576))
            XCTAssertEqual(result?.dataSet[tag]?.value, .empty)
            XCTAssertLessThan(peak, Self.valueBytes / 8)
        }
    }

    /// Issue #3422: a large OF, OD or OL value outside Pixel Data is decoded into the array it is kept in and no
    /// other: Point Coordinates Data (OF) and Long Primitive Point Index List (OL) cost about twice the value's size
    /// (four bytes become an eight-byte Double or UInt), Double Point Coordinates Data (OD) about once.
    func test_largeNumericValuesOutsidePixelData_areDecodedIntoOneArray() throws {
        let cases: [(tag: Int, vr: DicomVR, count: Int, limit: Double)] = [
            (0x0066_0016, .OF, Self.valueBytes / 4, 2.5), (0x0066_0022, .OD, Self.valueBytes / 8, 1.5),
            (0x0066_0040, .OL, Self.valueBytes / 4, 2.5)
        ]
        for (tag, vr, count, limit) in cases {
            let wire = Self.wire(tag: tag, vr: vr.code, valueBytes: Self.valueBytes)
            var dataSet: DicomDataSet?
            let peak = try Self.peakFootprintIncrease { dataSet = try DicomDataSetParser.dataSet(from: wire) }
            print(String(format: "#3422 %@ value %d MiB outside Pixel Data: metadata read peak +%.1f MiB", vr.code,
                         Self.valueBytes >> 20, Double(peak) / 1_048_576))
            XCTAssertEqual(dataSet?[tag]?.value.vm.count, count)
            XCTAssertLessThan(Double(peak), Double(Self.valueBytes) * limit, vr.code)
        }
    }

    func test_numericValues_decodeToTheSameValuesInBothByteOrders() {
        let float = Float(12.5).bitPattern, double = Double(-42.25).bitPattern
        func bytes<T: FixedWidthInteger>(_ value: T, littleEndian: Bool) -> Data {
            withUnsafeBytes(of: littleEndian ? value.littleEndian : value.bigEndian) { Data($0) }
        }
        for littleEndian in [true, false] {
            XCTAssertEqual(DicomDataValueDecoder.binaryValue(
                for: .OF, data: bytes(float, littleEndian: littleEndian) + bytes(float, littleEndian: littleEndian),
                littleEndian: littleEndian), .floats([12.5, 12.5]))
            XCTAssertEqual(DicomDataValueDecoder.binaryValue(
                for: .OD, data: bytes(double, littleEndian: littleEndian), littleEndian: littleEndian), .floats([-42.25]))
            XCTAssertEqual(DicomDataValueDecoder.binaryValue(
                for: .OL, data: bytes(UInt32(0xFEDC_BA98), littleEndian: littleEndian), littleEndian: littleEndian),
                .unsignedIntegers([0xFEDC_BA98]))
            XCTAssertEqual(DicomDataValueDecoder.binaryValue(
                for: .OF, data: Data([1, 2, 3]), littleEndian: littleEndian), .floats([]))
        }
    }

    /// The measurement that settles the rest of the issue: an OB value is a view of the bytes it was read from, so
    /// a large encapsulated document adds nothing to the read.
    func test_encapsulatedDocument_isNotCopiedByTheMetadataRead() throws {
        let wire = Self.wire(tag: 0x0042_0011, vr: "OB", valueBytes: Self.valueBytes)
        var dataSet: DicomDataSet?
        let peak = try Self.peakFootprintIncrease { dataSet = try DicomDataSetParser.dataSet(from: wire) }
        print(String(format: "#3388 Encapsulated Document %d MiB: metadata read peak +%.1f MiB",
                     Self.valueBytes >> 20, Double(peak) / 1_048_576))
        XCTAssertEqual(dataSet?[0x0042_0011]?.bytesValue?.count, Self.valueBytes)
        XCTAssertLessThan(peak, Self.valueBytes / 2)
    }

    // MARK: - Synthetic input and measurement

    /// (FFFC,FFFC) Data Set Trailing Padding, two bytes.
    private static let trailingPadding = Data([0xFC, 0xFF, 0xFC, 0xFF, 0x4F, 0x42, 0, 0, 2, 0, 0, 0, 0, 0])

    /// Modality, then one long-form element holding `valueBytes` of a non-zero pattern (zero pages would not be
    /// charged to the process until written).
    private static func wire(tag: Int, vr: String, valueBytes: Int) -> Data {
        var data = Data([0x08, 0x00, 0x60, 0x00, 0x43, 0x53, 2, 0]) + Data("MR".utf8)
        data.append(contentsOf: [UInt8((tag >> 16) & 0xFF), UInt8(tag >> 24), UInt8(tag & 0xFF), UInt8((tag >> 8) & 0xFF)])
        data.append(contentsOf: vr.utf8)
        data.append(contentsOf: [0, 0])
        data.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: valueBytes >> (8 * $0)) })
        data.append(Data(repeating: 0x3F, count: valueBytes))
        return data
    }

    /// The largest increase of the process footprint while `body` runs, sampled from another thread.
    private static func peakFootprintIncrease(_ body: () throws -> Void) rethrows -> Int {
        let before = footprint()
        let peak = Peak(before)
        let sampler = Thread {
            while !Thread.current.isCancelled {
                peak.record(footprint())
                usleep(200)
            }
        }
        sampler.start()
        defer { sampler.cancel() }
        try body()
        peak.record(footprint())
        return peak.value - before
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    private final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var maximum: Int

        init(_ initial: Int) { maximum = initial }

        func record(_ sample: Int) {
            lock.lock()
            maximum = max(maximum, sample)
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return maximum
        }
    }
}
