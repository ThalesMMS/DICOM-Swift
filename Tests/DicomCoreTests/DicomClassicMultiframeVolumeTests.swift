//
//  DicomClassicMultiframeVolumeTests.swift
//  DicomCoreTests
//
//  Checks frame-count and memory-budget refusals before allocating native or encapsulated volumes.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomCore
import Foundation
import XCTest

final class DicomClassicMultiframeVolumeTests: XCTestCase {
    func test_frameCountString_ignoresUnrepresentableOrNonIntegerValues() throws {
        let original = try file(sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2, frames: 4321)
        let range = try XCTUnwrap(original.range(of: Data("4321".utf8)))
        for (text, expected) in [("1e30", 1), ("nan ", 1), ("inf ", 1), ("2.50", 1), ("  +2", 2)] {
            var encoded = original
            encoded.replaceSubrange(range, with: text.utf8)
            XCTAssertEqual(try DCMDecoder(data: encoded).nImages, expected, text)
        }
    }

    func test_metadataTraversal_countsOnlyDataFragmentsWithoutTrustingFrameCount() throws {
        let data = try EncapsulatedFixtureFactory.makeFile(transferSyntax: .rleLossless,
            fragments: [Data([1, 2]), Data([3, 4])], declaredFrames: 999, rows: 1, columns: 2)
        let meta = try DicomPart10FileMetaParser.parse(data)
        let inspection = try DicomDataSetParser.dataSetLocatingPixelData(from: data, startingAt: meta.dataSetOffset,
                                                                         transferSyntax: .rleLossless)
        XCTAssertEqual(inspection.pixelDataHeader?.fragmentCount, 2)
    }

    func test_nativeDeclaredFrames_exceedingPixelDataAreRejectedBeforeAllocation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-short-\(UUID()).dcm")
        defer { try? FileManager.default.removeItem(at: url) }
        for bits: UInt in [8, 16] {
            for trailingBytes in [0, 64] {
                var data = try file(sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2,
                                    frames: 1_000_000_000, bits: bits)
                data.append(Data(repeating: 0, count: trailingBytes))
                try data.write(to: url)
                let loader = DicomSeriesLoader(allocateVoxelData: { _ in
                    XCTFail("Native Pixel Data must be validated before allocation")
                    throw NSError(domain: "UnexpectedAllocation", code: 1)
                })
                XCTAssertThrowsError(try loader.loadClassicMultiframeVolume(at: url)) { error in
                    guard case DicomSeriesLoaderError.failedToDecode(url) = error else {
                        return XCTFail("Expected failedToDecode, got \(error)")
                    }
                }
            }
        }
        var truncated = try file(sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2, frames: 2)
        truncated.removeLast(4)
        try truncated.write(to: url)
        let loader = DicomSeriesLoader(allocateVoxelData: { _ in
            XCTFail("Truncated Pixel Data must be validated before allocation")
            throw NSError(domain: "UnexpectedAllocation", code: 1)
        })
        XCTAssertThrowsError(try loader.loadClassicMultiframeVolume(at: url)) { error in
            guard case DicomSeriesLoaderError.failedToDecode(url) = error else {
                return XCTFail("Expected failedToDecode, got \(error)")
            }
        }
    }

    func test_encapsulatedDecodedVolume_exceedingSafetyLimitIsRejectedBeforeAllocation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-compressed-limit-\(UUID()).dcm")
        defer { try? FileManager.default.removeItem(at: url) }
        try EncapsulatedFixtureFactory.makeFile(transferSyntax: .rleLossless, fragments: [Data([0]), Data([0])],
            declaredFrames: 2, rows: 32_768, columns: 32_768).write(to: url)
        let loader = DicomSeriesLoader(allocateVoxelData: { _ in
            XCTFail("Decoded volume limit must be checked before allocation")
            throw NSError(domain: "UnexpectedAllocation", code: 1)
        })
        XCTAssertThrowsError(try loader.loadClassicMultiframeVolume(at: url)) { error in
            guard case DicomSeriesLoaderError.unsupportedMultiframe = error else {
                return XCTFail("Expected unsupportedMultiframe, got \(error)")
            }
        }
    }

    func test_validEncapsulatedMultiframe_usesDecodedSizeAndPreservesFrames() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-compressed-valid-\(UUID()).dcm")
        defer { try? FileManager.default.removeItem(at: url) }
        func rle(_ samples: [UInt8]) -> Data {
            var header = Data(repeating: 0, count: 64)
            header[0] = 1
            header[4] = 64
            return header + Data([UInt8(samples.count - 1)]) + Data(samples) + Data([0])
        }
        try EncapsulatedFixtureFactory.makeFile(transferSyntax: .rleLossless,
            fragments: [rle([1, 2, 3, 4]), rle([5, 6, 7, 8])], declaredFrames: 2).write(to: url)
        let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)
        XCTAssertEqual(volume.voxels.count, 16)
        XCTAssertEqual(volume.voxels.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }, [1, 2, 3, 4, 5, 6, 7, 8])
    }

    func test_largeDeclaredFrameCount_rejectsOverflowBeforeAllocation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("classic-overflow-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for sopClass in [DicomSOPClassGeometry.nuclearMedicineSOPClassUID, "1.2.840.10008.5.1.4.1.1.3.1"] {
            for frameCount in [999_999_999_999, 5_000_000_000] {
                let url = directory.appendingPathComponent("large.dcm")
                try file(sopClass: sopClass, size: 32_768, frames: frameCount).write(to: url)
                XCTAssertEqual(try DCMDecoder(contentsOf: url).nImages, frameCount)
                let loader = DicomSeriesLoader(allocateVoxelData: { _ in
                    XCTFail("Overflow must be rejected before calling the allocator")
                    throw NSError(domain: "UnexpectedAllocation", code: 1)
                })
                XCTAssertThrowsError(try loader.loadClassicMultiframeVolume(at: url)) { error in
                    guard case let DicomSeriesLoaderError.unsupportedMultiframe(format) = error else {
                        return XCTFail("Expected unsupportedMultiframe, got \(error)")
                    }
                    XCTAssertEqual(format.numberOfFrames, frameCount)
                }
            }
        }
    }

    func test_validClassicMultiframe_keepsFrameOrderAndVoxelSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-valid-\(UUID()).dcm")
        defer { try? FileManager.default.removeItem(at: url) }
        for (bits, syntax) in [(UInt(8), DicomTransferSyntax.explicitVRLittleEndian),
                               (16, .explicitVRLittleEndian), (8, .deflatedExplicitVRLittleEndian)] {
            let pixels = bits == 8 ? Data([1, 2, 3, 4, 5, 6, 7, 8]) : Data([1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8, 0])
            try file(sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2, frames: 2,
                     bits: bits, pixels: pixels, syntax: syntax).write(to: url)
            let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)
            XCTAssertEqual([volume.width, volume.height, volume.depth], [2, 2, 2])
            XCTAssertEqual(volume.voxels.count, 16)
            XCTAssertEqual(volume.voxels.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }, [1, 2, 3, 4, 5, 6, 7, 8])
        }
    }

    // MARK: - Samples in fewer bits than their word (issue #3733)

    /// 12-bit samples in 16-bit words, whose volume has to hold the stored values the 2D shows: `words` as they are in
    /// the file and `values` as stored.
    static let narrowSamples: [(label: String, highBit: UInt, signed: Bool, words: [UInt16], values: [Int16])] = [
        ("a sign that is not extended", 11, true, [0x0F9C, 0x0064, 0x0800, 0x07FF], [-100, 100, -2048, 2047]),
        ("an overlay in the spare bits", 11, false, [0x1064, 0xF000, 0x8FFF, 0x0001], [100, 0, 4095, 1]),
        ("High Bit 15", 15, false, [0x0640, 0xFFF0, 0x001F, 0x0000], [100, 4095, 1, 0]),
        ("High Bit 15 with a sign", 15, true, [0xF9C0, 0x0640, 0x8000, 0x7FF0], [-100, 100, -2048, 2047])
    ]

    func test_samplesInFewerBitsThanTheirWord_areTheStoredValuesOfThe2D() throws {
        for sample in Self.narrowSamples {
            let frame = sample.words.reduce(into: Data()) { data, word in
                data.append(UInt8(word & 0xFF))
                data.append(UInt8(word >> 8))
            }
            func short(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
                .init(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-narrow-\(UUID()).dcm")
            defer { try? FileManager.default.removeItem(at: url) }
            // The second frame has the samples of the first in reverse.
            let reversed = stride(from: frame.count - 2, through: 0, by: -2).reduce(into: Data()) { $0.append(frame[$1..<($1 + 2)]) }
            try file(sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2, frames: 2, bits: 16, pixels: frame + reversed,
                     extra: [short(.bitsStored, 12), short(.highBit, sample.highBit), short(.pixelRepresentation, sample.signed ? 1 : 0)])
                .write(to: url)

            let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)
            let voxels = volume.voxels.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            XCTAssertEqual(voxels, sample.values + Array(sample.values.reversed()), sample.label)
            try Self.assertVoxels(voxels, equalThe2DOf: url, frames: [0, 1], sample.label)
        }
    }

    /// Compares the voxels with `storedSampleData()` of the frames, which the 2D shows.
    static func assertVoxels(_ voxels: [Int16], equalThe2DOf url: URL, frames: [Int], _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let reader = try DicomDecodedFrameReader(contentsOf: url)
        let samples = try frames.reduce(into: Data()) { data, index in
            let frame: DicomDecodedFrame = try reader.frame(at: index)
            data.append(frame.storedSampleData())
        }
        XCTAssertEqual(samples.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }, voxels, label, file: file, line: line)
    }

    // MARK: - Nuclear Medicine frames (issue #4083)

    /// Two time slots of three slices, stored from the last slice to the first with the slots side by side.
    private static let timeSlots: [UInt] = [2, 1, 2, 1, 2, 1]
    private static let sliceNumbers: [UInt] = [3, 3, 2, 2, 1, 1]

    func test_gatedReconstruction_formsAVolumeOfEachPhaseInSliceOrder() throws {
        let url = try nuclearMedicineFile(type: "RECON GATED TOMO", timeSlots: Self.timeSlots, slices: Self.sliceNumbers)
        defer { try? FileManager.default.removeItem(at: url) }
        let dataSet = try DCMDecoder(contentsOf: url).dataSet
        let frames = DicomNuclearMedicineFrames(
            dataSet: dataSet, sopClassUID: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, frameCount: 6
        )
        XCTAssertEqual(frames, .phases([[5, 3, 1], [4, 2, 0]]))

        let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url, frameIndices: [5, 3, 1])
        XCTAssertEqual(volume.depth, 3)
        XCTAssertEqual(Self.firstSamples(volume), [50, 30, 10])
        XCTAssertEqual(volume.sliceRescaleParameters.count, 3)
        XCTAssertEqual(volume.geometryProvenance?.sliceOrdering, .storedFrames)

        for frameIndices in [nil, [], [6], [-1]] as [[Int]?] {
            XCTAssertThrowsError(try DicomSeriesLoader().loadClassicMultiframeVolume(at: url, frameIndices: frameIndices),
                                 "the phases are not neighbouring slices: \(String(describing: frameIndices))") {
                guard frameIndices == nil else { return Self.assertUnsupported($0) }
                guard case DicomSeriesLoaderError.duplicateSlicePosition = $0 else {
                    return XCTFail("Expected duplicateSlicePosition, got \($0)")
                }
            }
        }
    }

    func test_gatedReconstructionOfTwoIntervals_ordersThePhasesByIntervalThenTimeSlot() throws {
        let url = try nuclearMedicineFile(type: "RECON GATED TOMO", timeSlots: [2, 1, 2, 1], slices: [1, 1, 1, 1],
                                          intervals: [2, 2, 1, 1])
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(DicomNuclearMedicineFrames(
            dataSet: try DCMDecoder(contentsOf: url).dataSet,
            sopClassUID: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, frameCount: 4
        ), .phases([[3], [2], [1], [0]]))
    }

    func test_gatedReconstructionOfOnePhase_isOneVolumeInSliceOrder() throws {
        let url = try nuclearMedicineFile(type: "RECON GATED TOMO", timeSlots: [1, 1, 1], slices: [2, 3, 1])
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(Self.firstSamples(try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)), [20, 0, 10])
    }

    func test_gatedReconstructionWithoutUsableVectors_isRefused() throws {
        let cases: [(name: String, timeSlots: [UInt], slices: [UInt])] = [
            ("no vectors", [], []), ("no slices", Self.timeSlots, []), ("no time slots", [], Self.sliceNumbers),
            ("short slices", Self.timeSlots, [3, 3, 2, 2, 1]), ("repeated slice", Self.timeSlots, [3, 3, 2, 2, 2, 1]),
            ("missing slice", Self.timeSlots, [4, 4, 2, 2, 1, 1]), ("uneven phases", [1, 1, 1, 1, 2, 2], [1, 2, 3, 4, 1, 2])
        ]
        for (name, timeSlots, slices) in cases {
            let url = try nuclearMedicineFile(type: "RECON GATED TOMO", timeSlots: timeSlots, slices: slices, frames: 6)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertThrowsError(try DicomSeriesLoader().loadClassicMultiframeVolume(at: url), name) {
                Self.assertUnsupported($0)
            }
        }
    }

    func test_nuclearMedicineImageType_decidesWhetherTheFramesAreSlices() throws {
        for type in ["STATIC", "DYNAMIC", "GATED", "WHOLE BODY", "TOMO", "GATED TOMO"] {
            let url = try nuclearMedicineFile(type: type, timeSlots: [], slices: [], frames: 3)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertThrowsError(try DicomSeriesLoader().loadClassicMultiframeVolume(at: url), type) {
                Self.assertUnsupported($0)
            }
        }
        // Undeclared or outside the standard: it opens as before, and says that the frames may not be slices.
        for (type, ordering) in [("RECON TOMO", .storedFrames), (nil, .undeclaredFrames), ("VENDOR", .undeclaredFrames)]
            as [(String?, DicomSeriesVolumeGeometryProvenance.SliceOrdering)] {
            let url = try nuclearMedicineFile(type: type, timeSlots: [], slices: [], frames: 3)
            defer { try? FileManager.default.removeItem(at: url) }
            let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)
            XCTAssertEqual(Self.firstSamples(volume), [0, 10, 20], type ?? "none")
            XCTAssertEqual(volume.geometryProvenance?.sliceOrdering, ordering, type ?? "none")
        }
    }

    private static func assertUnsupported(_ error: any Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case DicomSeriesLoaderError.unsupportedMultiframe = error else {
            return XCTFail("Expected unsupportedMultiframe, got \(error)", file: file, line: line)
        }
    }

    /// The first sample of each 2 × 2 slice.
    private static func firstSamples(_ volume: DicomSeriesVolume) -> [Int16] {
        let voxels = volume.voxels.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        return stride(from: 0, to: voxels.count, by: 4).map { voxels[$0] }
    }

    /// 2 × 2 frames whose samples are ten times the frame index. Empty vectors are left out.
    private func nuclearMedicineFile(type: String?, timeSlots: [UInt], slices: [UInt], intervals: [UInt] = [],
                                     frames: Int? = nil) throws -> URL {
        let frames = frames ?? slices.count
        func vector(_ tag: Int, _ values: [UInt]) -> [DicomDataElement] {
            values.isEmpty ? [] : [.init(tag: tag, vr: .US, value: .unsignedIntegers(values))]
        }
        let imageType = type.map {
            [DicomDataElement(tag: 0x0008_0008, vr: .CS, value: .strings(["ORIGINAL", "PRIMARY", $0, "EMISSION"]))]
        } ?? []
        let data = try file(
            sopClass: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, size: 2, frames: frames,
            pixels: Data((0..<frames).flatMap { [UInt8](repeating: UInt8($0 * 10), count: 4) }),
            extra: imageType + vector(0x0054_0060, intervals) + vector(0x0054_0070, timeSlots) + vector(0x0054_0080, slices)
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-nm-\(UUID()).dcm")
        try data.write(to: url)
        return url
    }

    private func file(sopClass: String, size: UInt, frames: Int, bits: UInt = 8,
                      pixels: Data = Data([1, 2, 3, 4, 5, 6, 7, 8]),
                      syntax: DicomTransferSyntax = .explicitVRLittleEndian,
                      extra: [DicomDataElement] = []) throws -> Data {
        func text(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            .init(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        func short(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
            .init(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
        }
        return try DicomDataSetWriter.part10Data(from: .init(elements: [
            text(.sopClassUID, .UI, sopClass), text(.sopInstanceUID, .UI, "2.25.281300001"),
            text(.numberOfFrames, .IS, "\(frames)"), text(.photometricInterpretation, .CS, "MONOCHROME2"),
            short(.rows, size), short(.columns, size), short(.samplesPerPixel, 1), short(.bitsAllocated, bits),
            short(.bitsStored, bits), short(.highBit, bits - 1), short(.pixelRepresentation, 0),
            .init(tag: DicomTag.pixelData.rawValue, vr: bits == 8 ? .OB : .OW, value: .bytes(pixels))
        ] + extra), options: .init(transferSyntax: syntax, mediaStorageSOPClassUID: sopClass,
                           mediaStorageSOPInstanceUID: "2.25.281300001"))
    }
}
