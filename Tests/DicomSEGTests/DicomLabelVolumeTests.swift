//
//  DicomLabelVolumeTests.swift
//  DicomSEGTests
//
//  A volume of labels written as a Label Map Segmentation and read back, and the volume a BINARY or FRACTIONAL
//  object assembles into, through the standalone segmentation product.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import DicomObjects
import DicomSEG
import Foundation
import XCTest

final class DicomLabelVolumeTests: XCTestCase {
    private static let ctImageStorage = "1.2.840.10008.5.1.4.1.1.2"
    private static let frameOfReferenceUID = "2.25.704"
    private static let sourceSeriesUID = "2.25.705"
    private static let orientation = DicomPlaneOrientation(row: SIMD3<Double>(1, 0, 0), column: SIMD3<Double>(0, 1, 0))

    // MARK: - Volume to Label Map and back

    func test_labelVolume_roundTripsThroughALabelMapAtEightAndSixteenBitsInEveryEncoding() throws {
        for wide in [false, true] {
            let volume = Self.volume(wide: wide)
            let segmentation = try volume.labelMapSegmentation(
                segments: Self.segments(lesion: wide ? 300 : 2), frameOfReferenceUID: Self.frameOfReferenceUID,
                referencedSeriesInstanceUID: Self.sourceSeriesUID, pixelPaddingValue: 0, contentLabel: "ORGANS")
            // Every plane is a frame, the empty last one included.
            XCTAssertEqual(segmentation.frames.count, volume.planes)
            for encoding in DicomSegmentationPixelEncoding.allCases {
                let name = "\(wide ? 16 : 8) bits \(encoding.rawValue)"
                let bytes = try Self.part10(segmentation, encoding: encoding)
                let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: bytes), name)
                XCTAssertEqual(parsed.diagnostics, [], name)
                XCTAssertEqual(parsed.segmentationType, .labelmap, name)
                XCTAssertEqual(parsed.referencedSeriesInstanceUIDs, [Self.sourceSeriesUID], name)
                XCTAssertEqual(parsed.frames.count, volume.planes, name)

                let read = try XCTUnwrap(parsed.labelVolume(), name)
                XCTAssertEqual(read.columns, volume.columns, name)
                XCTAssertEqual(read.rows, volume.rows, name)
                XCTAssertEqual(read.planes, volume.planes, name)
                XCTAssertEqual(read.labels, volume.labels, name)
                XCTAssertEqual(read.labels.bitsAllocated, wide ? 16 : 8, name)
                XCTAssertEqual(read.geometry, volume.geometry, name)
                XCTAssertEqual(read.sourceImages.map { $0.map(\.referencedSOPInstanceUID) },
                               volume.sourceImages.map { $0.map(\.referencedSOPInstanceUID) }, name)
                XCTAssertEqual(read.sourceImages.map { $0.map(\.referencedSOPClassUID) },
                               volume.sourceImages.map { $0.map(\.referencedSOPClassUID) }, name)
                XCTAssertEqual(read.diagnostics, [], name)
            }
        }
    }

    func test_labelVolumeThatCannotBeALabelMap_namesWhy() {
        let volume = Self.volume(wide: false)
        func error(_ volume: DicomLabelVolume, segments: [DicomSegment]) -> DicomLabelVolumeError? {
            do {
                _ = try volume.labelMapSegmentation(segments: segments, frameOfReferenceUID: Self.frameOfReferenceUID)
                return nil
            } catch {
                return error as? DicomLabelVolumeError
            }
        }
        let segments = Self.segments(lesion: 2)
        XCTAssertNil(error(volume, segments: segments))
        // The background label is stored too, so it needs its segment.
        XCTAssertEqual(error(volume, segments: Array(segments.dropFirst())), .labelWithoutSegment(0))
        XCTAssertEqual(error(volume, segments: Array(segments.dropLast())), .labelWithoutSegment(2))
        var changed = volume
        changed.geometry = nil
        XCTAssertEqual(error(changed, segments: segments), .geometryMissing)
        changed = volume
        changed.planes = 3
        XCTAssertEqual(error(changed, segments: segments), .labelCountMismatch(expected: 105, actual: 140))
        changed = volume
        changed.geometry?.spacingBetweenPlanes = 0
        XCTAssertEqual(error(changed, segments: segments), .invalidPlaneSpacing)
        changed = volume
        changed.sourceImages.removeLast()
        XCTAssertEqual(error(changed, segments: segments), .sourceImageCountMismatch(planes: 4, actual: 3))
    }

    // MARK: - Objects to a volume

    /// Two BINARY segments over the same two planes, stored out of order: the frames merge into labels on sorted
    /// planes, and a voxel both segments claim keeps the higher number.
    func test_binarySegmentsThatOverlap_mergeIntoLabelsAndCountTheOverlap() throws {
        let frames: [(segment: Int, z: Double, mask: [UInt8])] = [
            (2, 12, [0, 0, 0, 0, 1, 1]),
            (1, 10, [1, 1, 0, 0, 0, 0]),
            (1, 12, [0, 0, 0, 1, 1, 1]),
            (2, 10, [0, 1, 1, 0, 0, 0])
        ]
        let model = DicomSegmentation(
            frameOfReferenceUID: Self.frameOfReferenceUID, segmentationType: .binary, rows: 2, columns: 3,
            referencedSeriesInstanceUIDs: [Self.sourceSeriesUID], segments: Array(Self.segments(lesion: 2).dropFirst()),
            frames: frames.enumerated().map { index, frame in
                DicomSegmentationFrame(index: index, segmentNumber: frame.segment,
                                       geometry: Self.geometry(frame: index, z: frame.z, spacing: 2),
                                       sourceImageReferences: [Self.sourceImage(Int(frame.z))],
                                       pixelData: .binary(frame.mask))
            },
            segmentsOverlap: .yes)
        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(
            fromPart10: Self.part10(model, encoding: .native)))
        XCTAssertEqual(parsed.frames.map(\.segmentNumber), [2, 1, 1, 2])

        let volume = try XCTUnwrap(parsed.labelVolume())
        XCTAssertEqual(volume.planes, 2)
        XCTAssertEqual(volume.labels, .uint8([1, 2, 2, 0, 0, 0, 0, 0, 0, 1, 2, 2]))
        XCTAssertEqual(volume.labels.bitsAllocated, 8)
        XCTAssertEqual(volume.diagnostics, [.overlappingSegments(voxelCount: 3)])
        XCTAssertEqual(volume.geometry, DicomLabelVolumeGeometry(
            origin: SIMD3<Double>(-10, -20, 10), orientation: Self.orientation, pixelSpacing: SIMD2<Double>(0.75, 0.5),
            spacingBetweenPlanes: 2))
        // Each plane names its source image once, though two frames reference it.
        XCTAssertEqual(volume.sourceImages.map { $0.map(\.referencedSOPInstanceUID) },
                       [[Self.sourceInstanceUID(10)], [Self.sourceInstanceUID(12)]])
    }

    /// A segment number above 255 needs 16-bit labels.
    func test_binarySegmentNumberAbove255_givesSixteenBitLabels() throws {
        let model = DicomSegmentation(
            segmentationType: .binary, rows: 1, columns: 2, segments: [Self.segment(300, "Lesion")],
            frames: [DicomSegmentationFrame(index: 0, segmentNumber: 300, geometry: Self.geometry(frame: 0, z: 0, spacing: 1),
                                            pixelData: .binary([0, 1]))])
        let volume = try XCTUnwrap(model.labelVolume())
        XCTAssertEqual(volume.labels, .uint16([0, 300]))
        XCTAssertEqual(volume.labels.bitsAllocated, 16)
        XCTAssertEqual(volume.planes, 1)
        XCTAssertEqual(volume.geometry?.spacingBetweenPlanes, 1)
    }

    /// A Label Map whose file stores its planes out of order, and skips one, reads as a sorted volume with the
    /// skipped plane as background.
    func test_labelMapFramesOutOfOrder_sortAlongTheNormal_andAMissingPlaneIsBackground() throws {
        let planes: [(z: Double, labels: [UInt8])] = [(5, [3, 3]), (0, [1, 0]), (7.5, [0, 2]), (2.5, [1, 1])]
        func model(_ planes: [(z: Double, labels: [UInt8])]) -> DicomSegmentation {
            DicomSegmentation(
                frameOfReferenceUID: Self.frameOfReferenceUID, segmentationType: .labelmap, rows: 1, columns: 2,
                segments: [Self.segment(0, "Background"), Self.segment(1, "Liver"), Self.segment(2, "Lesion"),
                           Self.segment(3, "Spleen")],
                frames: planes.enumerated().map { index, plane in
                    DicomSegmentationFrame(index: index, segmentNumber: 0,
                                           geometry: Self.geometry(frame: index, z: plane.z, spacing: 2.5),
                                           pixelData: .labelmap(.uint8(plane.labels)), segmentAttribution: .unattributed)
                },
                pixelPaddingValue: 0)
        }
        let sorted = try XCTUnwrap(DicomSegmentationReader.segmentation(
            fromPart10: Self.part10(model(planes), encoding: .rleLossless))?.labelVolume())
        XCTAssertEqual(sorted.planes, 4)
        XCTAssertEqual(sorted.labels, .uint8([1, 0, 1, 1, 3, 3, 0, 2]))
        XCTAssertEqual(sorted.geometry?.origin, SIMD3<Double>(-10, -20, 0))
        XCTAssertEqual(sorted.geometry?.spacingBetweenPlanes, 2.5)
        XCTAssertEqual(sorted.sourceImages, [])
        XCTAssertEqual(sorted.diagnostics, [])

        // Without the plane at 2.5 the volume keeps its place.
        let filled = try XCTUnwrap(DicomSegmentationReader.segmentation(
            fromPart10: Self.part10(model(Array(planes.dropLast())), encoding: .native))?.labelVolume())
        XCTAssertEqual(filled.planes, 4)
        XCTAssertEqual(filled.labels, .uint8([1, 0, 0, 0, 3, 3, 0, 2]))
        XCTAssertEqual(filled.geometry?.spacingBetweenPlanes, 2.5)
        XCTAssertEqual(filled.diagnostics, [.missingPlanesFilled(count: 1)])

        // Distances that are not multiples of one spacing are reported, and nothing is filled in.
        let uneven = try XCTUnwrap(model([(0, [1, 0]), (2.5, [0, 2]), (1, [1, 1])]).labelVolume())
        XCTAssertEqual(uneven.planes, 3)
        XCTAssertEqual(uneven.labels, .uint8([1, 0, 1, 1, 0, 2]))
        XCTAssertEqual(uneven.geometry?.spacingBetweenPlanes, 1.25)
        XCTAssertEqual(uneven.diagnostics, [.planesNotEvenlySpaced(minimum: 1, maximum: 1.5)])

        // Frames that do not say where they are keep the order of the object.
        let unplaced = DicomSegmentation(
            segmentationType: .labelmap, rows: 1, columns: 2, segments: [Self.segment(0, "Background")],
            frames: [DicomSegmentationFrame(index: 0, segmentNumber: 0, pixelData: .labelmap(.uint8([0, 0])),
                                            segmentAttribution: .unattributed)])
        let volume = try XCTUnwrap(unplaced.labelVolume())
        XCTAssertNil(volume.geometry)
        XCTAssertEqual(volume.diagnostics, [.frameGeometryMissing])
    }

    func test_fractionalObject_isMadeBinaryAtHalfTheMaximum_andSaysSo() throws {
        let model = DicomSegmentation(
            segmentationType: .fractional, fractionalType: .probability, maximumFractionalValue: 200, rows: 1, columns: 4,
            segments: [Self.segment(5, "Liver")],
            frames: [DicomSegmentationFrame(index: 0, segmentNumber: 5, geometry: Self.geometry(frame: 0, z: 0, spacing: 1),
                                            pixelData: .fractional(values: [0, 99, 100, 200], maximumFractionalValue: 200))])
        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(
            fromPart10: Self.part10(model, encoding: .deflatedFrames)))
        let volume = try XCTUnwrap(parsed.labelVolume())
        XCTAssertEqual(volume.labels, .uint8([0, 0, 5, 5]))
        XCTAssertEqual(volume.diagnostics, [.fractionalBinarized(threshold: 100)])
    }

    // MARK: - Fixtures

    /// Four planes of 5 rows by 7 columns holding labels 0, 1 and 2, or 300 when `wide`; the last plane is empty.
    private static func volume(wide: Bool) -> DicomLabelVolume {
        let lesion: UInt16 = wide ? 300 : 2
        let labels = (0..<(4 * 35)).map { voxel -> UInt16 in
            voxel >= 3 * 35 ? 0 : [0, 1, lesion, 1, 0][(voxel + voxel / 35) % 5]
        }
        return DicomLabelVolume(
            columns: 7, rows: 5, planes: 4, labels: wide ? .uint16(labels) : .uint8(labels.map { UInt8($0) }),
            geometry: DicomLabelVolumeGeometry(origin: SIMD3<Double>(-120.5, -98.25, 12.5), orientation: orientation,
                                               pixelSpacing: SIMD2<Double>(0.75, 0.5), spacingBetweenPlanes: 2.5),
            sourceImages: (0..<4).map { [sourceImage($0)] })
    }

    private static func segments(lesion: Int) -> [DicomSegment] {
        [segment(0, "Background"), segment(1, "Liver"), segment(lesion, "Lesion")]
    }

    private static func segment(_ number: Int, _ label: String) -> DicomSegment {
        DicomSegment(
            number: number, label: label, algorithmType: "AUTOMATIC", algorithmName: "Model 1",
            propertyCategory: DicomCodedConcept(codeValue: "123037004", codingSchemeDesignator: "SCT",
                                                codeMeaning: "Anatomical Structure"),
            propertyType: number == 0
                ? DicomCodedConcept(codeValue: "125040", codingSchemeDesignator: "DCM", codeMeaning: "Background")
                : DicomCodedConcept(codeValue: "10200004", codingSchemeDesignator: "SCT", codeMeaning: "Liver"))
    }

    private static func geometry(frame: Int, z: Double, spacing: Double) -> DicomFrameGeometry {
        DicomFrameGeometry(
            frameIndex: frame, imagePositionPatient: SIMD3<Double>(-10, -20, z), imageOrientationPatient: orientation,
            pixelMeasures: DicomPixelMeasures(pixelSpacing: SIMD2<Double>(0.75, 0.5), sliceThickness: spacing,
                                              spacingBetweenSlices: spacing))
    }

    private static func sourceInstanceUID(_ slice: Int) -> String { "2.25.800.\(slice + 1)" }

    private static func sourceImage(_ slice: Int) -> DicomSourceImageReference {
        DicomSourceImageReference(referencedSOPClassUID: ctImageStorage, referencedSOPInstanceUID: sourceInstanceUID(slice))
    }

    private static func part10(_ model: DicomSegmentation, encoding: DicomSegmentationPixelEncoding) throws -> Data {
        let encoded = try DicomSegmentationBuilder.encodedDataSet(
            from: model, studyInstanceUID: "2.25.701", seriesInstanceUID: "2.25.702", sopInstanceUID: "2.25.703",
            encoding: encoding, options: DicomSegmentationBuildOptions(patientName: "Doe^Jane", patientID: "P-1"))
        return try DicomDataSetWriter.part10Data(from: encoded.dataSet, options: DicomPart10WriterOptions(
            transferSyntax: encoded.transferSyntax,
            mediaStorageSOPClassUID: model.segmentationType == .labelmap
                ? DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID
                : DicomSegmentationBuilder.segmentationStorageSOPClassUID,
            mediaStorageSOPInstanceUID: "2.25.703"))
    }
}
