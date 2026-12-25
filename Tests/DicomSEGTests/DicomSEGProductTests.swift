//
//  DicomSEGProductTests.swift
//  DicomSEGTests
//
//  Writes and reads Segmentation and Label Map Segmentation objects through the standalone segmentation product,
//  without the file decoder of DicomCore.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import DicomObjects
import DicomSEG
import Foundation
import XCTest

final class DicomSEGProductTests: XCTestCase {
    private static let studyUID = "2.25.401"
    private static let seriesUID = "2.25.402"
    private static let instanceUID = "2.25.403"
    private static let frameOfReferenceUID = "2.25.404"
    private static let sourceSeriesUID = "2.25.405"
    private static let ctImageStorage = "1.2.840.10008.5.1.4.1.1.2"
    private static let rows = 5
    private static let columns = 7
    private static let sliceCount = 3

    // MARK: - Round trips

    func test_binarySegmentation_roundTripsInEveryEncoding() throws {
        let model = binary()
        for encoding in DicomSegmentationPixelEncoding.allCases {
            let name = "BINARY \(encoding.rawValue)"
            let written = try part10(model, encoding: encoding)
            // Annex G has no one-bit samples: a BINARY segmentation asked in RLE stays native.
            XCTAssertEqual(written.transferSyntax, encoding == .rleLossless ? .explicitVRLittleEndian : encoding.transferSyntax, name)
            let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: written.bytes), name)
            XCTAssertEqual(parsed.segmentationType, .binary, name)
            XCTAssertEqual(parsed.frames.map(\.pixelData), model.frames.map(\.pixelData), name)
            XCTAssertEqual(parsed.frames.map(\.segmentNumber), [1, 1, 1, 2, 2, 2], name)
            XCTAssertTrue(parsed.frames.allSatisfy { $0.segmentAttribution == .declared }, name)
            assertDescription(of: parsed, equals: model, name)
            assertGeometry(of: parsed, slices: [0, 1, 2, 0, 1, 2],
                           dimensionIndexValues: [[1, 1], [1, 2], [1, 3], [2, 1], [2, 2], [2, 3]], name)
            XCTAssertEqual(parsed.labelmap(forSegment: 2)?.binarized(threshold: 1),
                           model.frames[3...].flatMap { $0.pixelData.storedValues.map { UInt16($0) * 2 } }, name)
        }
    }

    /// A segment keeps codes of more than 16 characters and codes given as a URN without a scheme.
    func test_segmentCodesInLongAndURNForm_roundTrip() throws {
        let segment = DicomSegment(
            number: 1, label: "Lesion", algorithmType: "MANUAL",
            propertyCategory: DicomCodedConcept(codeValue: "urn:oid:2.16.840.1.113883.6.96", codingSchemeDesignator: "URN",
                                                codeMeaning: "Category"),
            propertyType: DicomCodedConcept(codeValue: "10190041000119107", codingSchemeDesignator: "SCT", codeMeaning: "Lesion"),
            recommendedDisplayCIELabValue: [35_000, 60_000, 30_000],
            anatomicRegion: DicomCodedConcept(codeValue: "10190041000119108", codingSchemeDesignator: "SCT", codeMeaning: "Region"))
        let frame = DicomSegmentationFrame(
            index: 0, segmentNumber: 1, geometry: Self.geometry(frame: 0, slice: 0),
            sourceImageReferences: [Self.sourceImage(0)],
            pixelData: .binary([UInt8](repeating: 1, count: Self.rows * Self.columns)))
        let written = try part10(segmentation(.binary, segments: [segment], frames: [frame]), encoding: .native)

        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: written.bytes))

        XCTAssertEqual(parsed.segments, [segment])
    }

    func test_fractionalSegmentation_roundTripsInEveryEncoding() throws {
        let model = fractional()
        for encoding in DicomSegmentationPixelEncoding.allCases {
            let name = "FRACTIONAL \(encoding.rawValue)"
            let written = try part10(model, encoding: encoding)
            XCTAssertEqual(written.transferSyntax, encoding.transferSyntax, name)
            let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: written.bytes), name)
            XCTAssertEqual(parsed.segmentationType, .fractional, name)
            XCTAssertEqual(parsed.fractionalType, .occupancy, name)
            XCTAssertEqual(parsed.maximumFractionalValue, 200, name)
            XCTAssertEqual(parsed.frames.map(\.pixelData), model.frames.map(\.pixelData), name)
            assertDescription(of: parsed, equals: model, name)
            assertGeometry(of: parsed, slices: [0, 1, 2], dimensionIndexValues: [[1, 1], [1, 2], [1, 3]], name)
            XCTAssertEqual(parsed.labelmap(forSegment: 1)?.fractionalVoxels, model.frames.flatMap(\.pixelData.storedValues), name)
        }
    }

    func test_labelMap_roundTripsAtEightAndSixteenBitsInEveryEncoding() throws {
        for wide in [false, true] {
            let model = labelMap(wide: wide)
            for encoding in DicomSegmentationPixelEncoding.allCases {
                let name = "LABELMAP \(wide ? 16 : 8) \(encoding.rawValue)"
                let written = try part10(model, encoding: encoding)
                XCTAssertEqual(written.transferSyntax, encoding.transferSyntax, name)
                XCTAssertEqual(written.mediaStorageSOPClassUID,
                               DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID, name)
                let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: written.bytes), name)
                XCTAssertEqual(parsed.segmentationType, .labelmap, name)
                XCTAssertEqual(parsed.frames.map(\.pixelData), model.frames.map(\.pixelData), name)
                XCTAssertEqual(parsed.frames.map { $0.pixelData.labelmapPlane?.bitsAllocated }, [wide ? 16 : 8, wide ? 16 : 8, wide ? 16 : 8], name)
                XCTAssertTrue(parsed.frames.allSatisfy { $0.segmentAttribution == .unattributed && $0.segmentNumber == 0 }, name)
                XCTAssertEqual(parsed.maximumLabelValue, wide ? 300 : 2, name)
                XCTAssertEqual(parsed.pixelPaddingValue, 0, name)
                XCTAssertEqual(parsed.backgroundSegmentNumber, 0, name)
                XCTAssertEqual(parsed.segmentsOverlap, .no, name)
                assertDescription(of: parsed, equals: model, name)
                // A label map has no segment dimension: the position is its only dimension index.
                assertGeometry(of: parsed, slices: [0, 1, 2], dimensionIndexValues: [[1], [2], [3]], name)
                let label: UInt16 = wide ? 300 : 2
                XCTAssertEqual(parsed.labelmap(forSegment: Int(label))?.binarized(threshold: 1),
                               model.frames.flatMap { $0.pixelData.labelmapValues ?? [] }.map { $0 == label ? $0 : 0 }, name)
            }
        }
    }

    /// Macros every frame shares are written once, in the Shared Functional Groups, and still resolve per frame.
    func test_sharedFunctionalGroups_resolveForEveryFrame() throws {
        let source = labelMap(wide: false)
        let model = DicomSegmentation(
            frameOfReferenceUID: source.frameOfReferenceUID, segmentationType: .labelmap, rows: source.rows,
            columns: source.columns, referencedSeriesInstanceUIDs: source.referencedSeriesInstanceUIDs,
            segments: source.segments, frames: source.frames,
            sharedFunctionalGroups: [.pixelMeasures, .planeOrientation], pixelPaddingValue: 0)
        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(
            fromPart10: part10(model, encoding: .rleLossless).bytes))
        XCTAssertEqual(parsed.sharedFunctionalGroups, [.pixelMeasures, .planeOrientation])
        assertGeometry(of: parsed, slices: [0, 1, 2], dimensionIndexValues: [[1], [2], [3]], "shared groups")
        XCTAssertEqual(parsed.diagnostics, [])
    }

    // MARK: - Files

    func test_fileOnDisk_readsItsSegmentationAndItsReferencedSeries() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DicomSEGProductTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("labelmap.dcm")
        let model = labelMap(wide: true)
        let bytes = try part10(model, encoding: .deflatedFrames).bytes
        try bytes.write(to: url)

        XCTAssertEqual(try DicomSegmentationReader.referencedSeriesInstanceUIDs(contentsOf: url), [Self.sourceSeriesUID])
        XCTAssertEqual(try DicomSegmentationReader.referencedSeriesInstanceUIDs(fromPart10: bytes), [Self.sourceSeriesUID])
        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(contentsOf: url))
        XCTAssertEqual(parsed.frames.map(\.pixelData), model.frames.map(\.pixelData))
        XCTAssertEqual(parsed.sopInstanceUID, Self.instanceUID)
    }

    func test_objectThatIsNotASegmentation_readsAsNil_andBytesThatAreNotPart10Throw() throws {
        let image = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([Self.ctImageStorage])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([Self.instanceUID])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["CT"])),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([2])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([8])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data([0, 1, 2, 3])))
        ])
        let bytes = try DicomDataSetWriter.part10Data(from: image, options: DicomPart10WriterOptions(
            mediaStorageSOPClassUID: Self.ctImageStorage, mediaStorageSOPInstanceUID: Self.instanceUID))
        XCTAssertNil(try DicomSegmentationReader.segmentation(fromPart10: bytes))
        XCTAssertEqual(try DicomSegmentationReader.referencedSeriesInstanceUIDs(fromPart10: bytes), [])
        XCTAssertThrowsError(try DicomSegmentationReader.segmentation(fromPart10: Data("not a DICOM file".utf8)))
    }

    /// Frames in an encapsulated transfer syntax this product does not decode are refused, not read as native
    /// bytes: the object keeps its segments and names the refusal.
    func test_framesOfAnotherCompressedSyntax_keepTheSegmentsAndNameTheRefusal() throws {
        let model = labelMap(wide: false)
        let encoded = try DicomSegmentationBuilder.encodedDataSet(
            from: model, studyInstanceUID: Self.studyUID, seriesInstanceUID: Self.seriesUID, encoding: .rleLossless)
        let bytes = try DicomDataSetWriter.part10Data(from: encoded.dataSet, options: DicomPart10WriterOptions(
            transferSyntax: .jpegLSLossless,
            mediaStorageSOPClassUID: DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID,
            mediaStorageSOPInstanceUID: Self.instanceUID))
        let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: bytes))
        XCTAssertTrue(parsed.frames.isEmpty)
        XCTAssertEqual(parsed.segments, model.segments)
        XCTAssertEqual(parsed.diagnostics.first?.code, .unsupportedTransferSyntax)
        XCTAssertEqual(parsed.diagnostics.first?.transferSyntaxUID, DicomTransferSyntax.jpegLSLossless.rawValue)
    }

    // MARK: - Description without the frames

    /// The description is read from bytes that end at the Pixel Data element, where the frames cannot be read.
    func test_description_readsTheHeaderOfAFileCutAtItsPixelData() throws {
        let cases: [(DicomSegmentation, DicomSegmentationPixelEncoding, segmentNumbers: [Int])] = [
            (binary(), .native, [1, 1, 1, 2, 2, 2]),
            (labelMap(wide: true), .native, [0, 0, 0]),
            (labelMap(wide: false), .rleLossless, [0, 0, 0]),
            (fractional(), .deflatedFrames, [1, 1, 1])
        ]
        for (model, encoding, segmentNumbers) in cases {
            let name = "\(model.segmentationType.rawValue) \(encoding.rawValue)"
            let written = try part10(model, encoding: encoding)
            let whole = try XCTUnwrap(DicomSegmentationReader.description(fromPart10: written.bytes), name)
            let parsed = try XCTUnwrap(DicomSegmentationReader.segmentation(fromPart10: written.bytes), name)

            XCTAssertEqual(whole.sopInstanceUID, Self.instanceUID, name)
            XCTAssertEqual(whole.transferSyntaxUID, written.transferSyntax.rawValue, name)
            XCTAssertEqual(whole.segmentationType, model.segmentationType, name)
            XCTAssertEqual(whole.fractionalType, model.fractionalType, name)
            XCTAssertEqual(whole.maximumFractionalValue, model.maximumFractionalValue, name)
            XCTAssertEqual(whole.rows, Self.rows, name)
            XCTAssertEqual(whole.columns, Self.columns, name)
            XCTAssertEqual(whole.numberOfFrames, model.frames.count, name)
            XCTAssertEqual(whole.bitsAllocated, model.segmentationType == .binary ? 1 : (encoding == .native ? 16 : 8), name)
            XCTAssertEqual(whole.frameOfReferenceUID, Self.frameOfReferenceUID, name)
            XCTAssertEqual(whole.referencedSeriesInstanceUIDs, [Self.sourceSeriesUID], name)
            XCTAssertEqual(whole.referencedInstancesBySeries, parsed.referencedInstancesBySeries, name)
            XCTAssertEqual(whole.segments, model.segments, name)
            XCTAssertEqual(whole.contentLabel, "LIVER_LESIONS", name)
            XCTAssertEqual(whole.diagnostics, [], name)
            XCTAssertEqual(whole.frames.map(\.segmentNumber), segmentNumbers, name)
            XCTAssertEqual(whole.frames.map(\.index), parsed.frames.map(\.index), name)
            XCTAssertEqual(whole.frames.map(\.segmentAttribution), parsed.frames.map(\.segmentAttribution), name)
            XCTAssertEqual(whole.frames.map(\.geometry), parsed.frames.map(\.geometry), name)
            XCTAssertEqual(whole.frames.map(\.sourceImageReferences), parsed.frames.map(\.sourceImageReferences), name)

            // (7FE0,0010) with a 12-byte explicit VR header: the bytes end before it, and then right after it.
            let tag = Data([0xE0, 0x7F, 0x10, 0x00])
            let header = try XCTUnwrap(written.bytes.range(of: tag, options: .backwards), name).lowerBound
            for end in [header, header + 12] {
                let cut = Data(written.bytes.prefix(end))
                XCTAssertEqual(try DicomSegmentationReader.description(fromPart10: cut), whole, "\(name) cut at \(end)")
                XCTAssertNil((try? DicomSegmentationReader.segmentation(fromPart10: cut))?.frames.first, "\(name) cut at \(end)")
            }
        }
    }

    func test_description_ofAFile_ofADeflatedDataSet_ofAnotherSyntax_andOfAnotherObject() throws {
        let model = labelMap(wide: false)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DicomSEGProductTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("labelmap.dcm")
        let bytes = try part10(model, encoding: .deflatedFrames).bytes
        try bytes.write(to: url)
        let description = try XCTUnwrap(DicomSegmentationReader.description(contentsOf: url))
        XCTAssertEqual(description, try DicomSegmentationReader.description(fromPart10: bytes))
        XCTAssertEqual(description.segments, model.segments)

        // A data set deflated as a whole is inflated to be read.
        let deflated = try XCTUnwrap(DicomSegmentationReader.description(
            fromPart10: part10(model, encoding: .deflatedDataSet).bytes))
        XCTAssertEqual(deflated.frames, description.frames)
        XCTAssertEqual(deflated.transferSyntaxUID, DicomTransferSyntax.deflatedExplicitVRLittleEndian.rawValue)

        // Frames this product does not decode are still described; the transfer syntax tells them apart.
        let encoded = try DicomSegmentationBuilder.encodedDataSet(
            from: model, studyInstanceUID: Self.studyUID, seriesInstanceUID: Self.seriesUID, encoding: .rleLossless)
        let other = try XCTUnwrap(DicomSegmentationReader.description(
            fromPart10: DicomDataSetWriter.part10Data(from: encoded.dataSet, options: DicomPart10WriterOptions(
                transferSyntax: .jpegLSLossless,
                mediaStorageSOPClassUID: DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID,
                mediaStorageSOPInstanceUID: Self.instanceUID))))
        XCTAssertEqual(other.transferSyntaxUID, DicomTransferSyntax.jpegLSLossless.rawValue)
        XCTAssertEqual(other.frames.count, Self.sliceCount)
        XCTAssertEqual(other.diagnostics, [])

        let image = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([Self.ctImageStorage])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["CT"]))
        ])
        XCTAssertNil(try DicomSegmentationReader.description(fromPart10: DicomDataSetWriter.part10Data(
            from: image, options: DicomPart10WriterOptions(
                mediaStorageSOPClassUID: Self.ctImageStorage, mediaStorageSOPInstanceUID: Self.instanceUID))))
    }

    // MARK: - Assertions

    /// Identification, the Frame of Reference, the referenced series and every segment's label, colour and codes.
    private func assertDescription(of parsed: DicomSegmentation, equals model: DicomSegmentation, _ name: String,
                                   line: UInt = #line) {
        XCTAssertEqual(parsed.sopInstanceUID, Self.instanceUID, name, line: line)
        XCTAssertEqual(parsed.frameOfReferenceUID, Self.frameOfReferenceUID, name, line: line)
        XCTAssertEqual(parsed.referencedSeriesInstanceUIDs, [Self.sourceSeriesUID], name, line: line)
        XCTAssertEqual(parsed.rows, Self.rows, name, line: line)
        XCTAssertEqual(parsed.columns, Self.columns, name, line: line)
        XCTAssertEqual(parsed.contentLabel, "LIVER_LESIONS", name, line: line)
        XCTAssertEqual(parsed.contentDescription, "Liver and lesion", name, line: line)
        XCTAssertEqual(parsed.segments, model.segments, name, line: line)
        XCTAssertEqual(parsed.diagnostics, [], name, line: line)
        XCTAssertEqual(parsed.referencedInstancesBySeries[Self.sourceSeriesUID]?.map(\.referencedSOPInstanceUID),
                       (0..<Self.sliceCount).map(Self.sourceInstanceUID), name, line: line)
    }

    /// Each frame's plane position, orientation, pixel measures, dimension indexes and source image.
    private func assertGeometry(of parsed: DicomSegmentation, slices: [Int], dimensionIndexValues: [[Int]],
                                _ name: String, line: UInt = #line) {
        XCTAssertEqual(parsed.frames.count, slices.count, name, line: line)
        for (frame, slice) in zip(parsed.frames, slices) {
            let geometry = frame.geometry
            XCTAssertEqual(geometry?.frameIndex, frame.index, name, line: line)
            XCTAssertEqual(geometry?.imagePositionPatient, Self.position(slice), name, line: line)
            XCTAssertEqual(geometry?.imageOrientationPatient, Self.orientation, name, line: line)
            XCTAssertEqual(geometry?.pixelMeasures, Self.pixelMeasures, name, line: line)
            XCTAssertEqual(geometry?.frameContent?.dimensionIndexValues, dimensionIndexValues[frame.index], name, line: line)
            XCTAssertEqual(frame.sourceImageReferences.map(\.referencedSOPInstanceUID), [Self.sourceInstanceUID(slice)],
                           name, line: line)
            XCTAssertEqual(frame.sourceImageReferences.map(\.referencedSOPClassUID), [Self.ctImageStorage], name, line: line)
        }
        // The frames of one segment stack along the plane normal in slice order.
        XCTAssertEqual(parsed.frames.prefix(Self.sliceCount).compactMap { $0.geometry?.positionAlongNormal },
                       (0..<Self.sliceCount).map { 12.5 + 2.5 * Double($0) }, name, line: line)
    }

    // MARK: - Fixtures

    private func part10(_ model: DicomSegmentation, encoding: DicomSegmentationPixelEncoding) throws
        -> (bytes: Data, transferSyntax: DicomTransferSyntax, mediaStorageSOPClassUID: String?) {
        var options = DicomSegmentationBuildOptions(patientName: "Doe^Jane", patientID: "P-1", seriesNumber: 7)
        options.seriesDescription = "Segmentation"
        let encoded = try DicomSegmentationBuilder.encodedDataSet(
            from: model, studyInstanceUID: Self.studyUID, seriesInstanceUID: Self.seriesUID,
            sopInstanceUID: Self.instanceUID, encoding: encoding, options: options)
        let sopClassUID = model.segmentationType == .labelmap
            ? DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID
            : DicomSegmentationBuilder.segmentationStorageSOPClassUID
        let bytes = try DicomDataSetWriter.part10Data(from: encoded.dataSet, options: DicomPart10WriterOptions(
            transferSyntax: encoded.transferSyntax, mediaStorageSOPClassUID: sopClassUID,
            mediaStorageSOPInstanceUID: Self.instanceUID))
        let meta = try DicomPart10FileMetaParser.parse(bytes)
        XCTAssertEqual(meta.transferSyntaxUID, encoded.transferSyntax.rawValue)
        return (bytes, encoded.transferSyntax, meta.mediaStorageSOPClassUID)
    }

    private static let liver = DicomSegment(
        number: 1, label: "Liver", description: "Whole liver", algorithmType: "AUTOMATIC", algorithmName: "Model 1",
        propertyCategory: DicomCodedConcept(codeValue: "123037004", codingSchemeDesignator: "SCT", codeMeaning: "Anatomical Structure"),
        propertyType: DicomCodedConcept(codeValue: "10200004", codingSchemeDesignator: "SCT", codeMeaning: "Liver"),
        trackingID: "liver", trackingUID: "2.25.501", recommendedDisplayCIELabValue: [41_000, 53_000, 49_000],
        anatomicRegion: DicomCodedConcept(codeValue: "818983003", codingSchemeDesignator: "SCT", codeMeaning: "Abdomen"))

    private static func lesion(number: Int) -> DicomSegment {
        DicomSegment(
            number: number, label: "Lesion", algorithmType: "MANUAL",
            propertyCategory: DicomCodedConcept(codeValue: "49755003", codingSchemeDesignator: "SCT",
                                                codeMeaning: "Morphologically Altered Structure"),
            propertyType: DicomCodedConcept(codeValue: "4147007", codingSchemeDesignator: "SCT", codeMeaning: "Mass"),
            recommendedDisplayCIELabValue: [35_000, 60_000, 30_000])
    }

    /// Two segments over the same three planes: 35 pixels per frame, so native frames share bytes.
    private func binary() -> DicomSegmentation {
        let frames = (0..<6).map { index in
            let segment = index / Self.sliceCount + 1, slice = index % Self.sliceCount
            return DicomSegmentationFrame(
                index: index, segmentNumber: segment, geometry: Self.geometry(frame: index, slice: slice),
                sourceImageReferences: [Self.sourceImage(slice)],
                pixelData: .binary((0..<(Self.rows * Self.columns)).map { UInt8(($0 + index) % (segment + 2) == 0 ? 1 : 0) }))
        }
        return segmentation(.binary, segments: [Self.liver, Self.lesion(number: 2)], frames: frames)
    }

    private func fractional() -> DicomSegmentation {
        let frames = (0..<Self.sliceCount).map { slice in
            DicomSegmentationFrame(
                index: slice, segmentNumber: 1, geometry: Self.geometry(frame: slice, slice: slice),
                sourceImageReferences: [Self.sourceImage(slice)],
                pixelData: .fractional(values: (0..<(Self.rows * Self.columns)).map { UInt8(($0 * 11 + slice) % 201) },
                                       maximumFractionalValue: 200))
        }
        return segmentation(.fractional, fractionalType: .occupancy, maximumFractionalValue: 200,
                            segments: [Self.liver], frames: frames)
    }

    /// Labels 0 (the declared background), 1 and 2, or 300 when `wide`, which needs 16-bit planes.
    private func labelMap(wide: Bool) -> DicomSegmentation {
        let lesionLabel = wide ? 300 : 2
        let background = DicomSegment(
            number: 0, label: "Background",
            propertyCategory: DicomCodedConcept(codeValue: "123037004", codingSchemeDesignator: "SCT", codeMeaning: "Anatomical Structure"),
            propertyType: DicomCodedConcept(codeValue: "125040", codingSchemeDesignator: "DCM", codeMeaning: "Background"))
        let frames = (0..<Self.sliceCount).map { slice in
            let labels = (0..<(Self.rows * Self.columns)).map { pixel -> UInt16 in
                [0, 1, UInt16(lesionLabel), 1, 0][(pixel + slice) % 5]
            }
            return DicomSegmentationFrame(
                index: slice, segmentNumber: 0, geometry: Self.geometry(frame: slice, slice: slice),
                sourceImageReferences: [Self.sourceImage(slice)],
                pixelData: .labelmap(wide ? .uint16(labels) : .uint8(labels.map { UInt8($0) })),
                segmentAttribution: .unattributed)
        }
        return segmentation(.labelmap, segments: [background, Self.liver, Self.lesion(number: lesionLabel)],
                            frames: frames, pixelPaddingValue: 0)
    }

    private func segmentation(_ type: DicomSegmentationType, fractionalType: DicomSegmentationFractionalType? = nil,
                              maximumFractionalValue: Int = 255, segments: [DicomSegment],
                              frames: [DicomSegmentationFrame], pixelPaddingValue: UInt16? = nil) -> DicomSegmentation {
        DicomSegmentation(
            frameOfReferenceUID: Self.frameOfReferenceUID, segmentationType: type, fractionalType: fractionalType,
            maximumFractionalValue: maximumFractionalValue, rows: Self.rows, columns: Self.columns,
            referencedSeriesInstanceUIDs: [Self.sourceSeriesUID], segments: segments, frames: frames,
            contentLabel: "LIVER_LESIONS", contentDescription: "Liver and lesion", pixelPaddingValue: pixelPaddingValue)
    }

    private static let orientation = DicomPlaneOrientation(row: SIMD3<Double>(1, 0, 0), column: SIMD3<Double>(0, 1, 0))
    private static let pixelMeasures = DicomPixelMeasures(pixelSpacing: SIMD2<Double>(0.75, 0.5), sliceThickness: 2.5,
                                                          spacingBetweenSlices: 2.5)

    private static func position(_ slice: Int) -> SIMD3<Double> {
        SIMD3<Double>(-120.5, -98.25, 12.5 + 2.5 * Double(slice))
    }

    private static func geometry(frame: Int, slice: Int) -> DicomFrameGeometry {
        DicomFrameGeometry(frameIndex: frame, imagePositionPatient: position(slice), imageOrientationPatient: orientation,
                           pixelMeasures: pixelMeasures)
    }

    private static func sourceInstanceUID(_ slice: Int) -> String { "2.25.600.\(slice + 1)" }

    private static func sourceImage(_ slice: Int) -> DicomSourceImageReference {
        DicomSourceImageReference(referencedSOPClassUID: ctImageStorage, referencedSOPInstanceUID: sourceInstanceUID(slice))
    }
}
