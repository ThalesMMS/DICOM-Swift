//
//  DicomVolumeSemanticsTests.swift
//  DicomCoreTests
//
//  Issue #3037: the loaders report the units, VOI and geometry provenance of a volume, and decoded
//  frames carry the rescale, Rescale Type, Modality LUT and spacing attributes that apply to them.
//  Synthetic objects only.
//
//  Thales Matheus Mendonça Santos — October 2026
//

@testable import DicomCore
import Foundation
import XCTest

/// Issue #3037: the loaders report the units, VOI and geometry provenance of a volume, and decoded frames carry the
/// rescale, Rescale Type, Modality LUT and spacing attributes that apply to them. Synthetic objects only.
final class DicomVolumeSemanticsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("volume-semantics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func test_classicSeries_reportsUnitsVOIAndMeasuredGeometryProvenance() throws {
        let lut: [UInt16] = [0, 500, 1_000]
        for slice in 0..<3 {
            try write(name: "slice-\(slice)", elements: [
                text(.modality, .CS, ["PT"]), text(.units, .CS, ["BQML"]), text(.instanceNumber, .IS, ["\(3 - slice)"]),
                decimals(.imagePositionPatient, [0, 0, 4 * Double(slice)]),
                decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0]), decimals(.pixelSpacing, [2, 3]),
                decimals(.sliceThickness, [9]), lutSequence(.voiLUTSequence, lut)
            ])
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual(volume.units, "BQML")
        XCTAssertEqual(volume.geometryProvenance, DicomSeriesVolumeGeometryProvenance(
            sliceOrdering: .imagePositionPatient, sliceSpacingSource: .imagePositionPatient,
            isInPlaneSpacingCalibrated: true, hasDeclaredOrientation: true
        ))
        XCTAssertEqual(volume.spacing, SIMD3(3, 2, 4))
        XCTAssertEqual(volume.sliceVOIs.count, 3)
        XCTAssertEqual(volume.sliceVOIs.map { $0?.voiLUTs.first?.data }, [lut, lut, lut])
    }

    func test_classicSeriesWithoutGeometry_reportsGuessedOrderHeaderIntervalAndDefaultSpacing() throws {
        for slice in 0..<3 {
            try write(name: "slice-\(slice)", elements: [
                text(.instanceNumber, .IS, ["\(slice + 1)"]), decimals(.sliceThickness, [3]), decimals(.sliceSpacing, [3.5])
            ])
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertNil(volume.units)
        XCTAssertEqual(volume.geometryProvenance, DicomSeriesVolumeGeometryProvenance(
            sliceOrdering: .instanceNumber, sliceSpacingSource: .spacingBetweenSlices,
            isInPlaneSpacingCalibrated: false, hasDeclaredOrientation: false
        ))
        XCTAssertEqual(volume.spacing.z, 3.5)
        XCTAssertEqual(volume.sliceVOIs, [nil, nil, nil])
    }

    func test_singleValuedPixelSpacing_appliesToBothAxes() throws {
        for (name, values) in [("one", ["0.5"]), ("trailing", ["0.5", ""])] {
            let url = try write(name: name, elements: [text(.pixelSpacing, .DS, values)])
            let decoder = try DCMDecoder(contentsOf: url)
            XCTAssertEqual(decoder.pixelWidth, 0.5, name)
            XCTAssertEqual(decoder.pixelHeight, 0.5, name)
            XCTAssertTrue(DicomSeriesLoader().hasDeclaredPixelSpacing(decoder), name)
        }
    }

    func test_nonPositiveOrNonFiniteSpacing_leavesTheDefaultsWithTheirProvenance() throws {
        // Control: the raw element reaches the decoder like a DS one.
        let control = try DCMDecoder(contentsOf: write(name: "control", elements: [raw(.pixelSpacing, "2\\3"), raw(.sliceSpacing, "4")]))
        XCTAssertEqual([control.pixelWidth, control.pixelHeight, control.pixelDepth], [3, 2, 4])
        try FileManager.default.removeItem(at: directory.appendingPathComponent("control.dcm"))
        for (index, spacing) in [["0", "0.5"], ["-1", "-1"], ["nan", "nan"], ["inf"], ["0"]].enumerated() {
            let url = try write(name: "bad-\(index)", elements: [
                raw(.pixelSpacing, spacing.joined(separator: "\\")), text(.sliceThickness, .DS, ["0"]), text(.sliceSpacing, .DS, ["-1"])
            ])
            let decoder = try DCMDecoder(contentsOf: url)
            XCTAssertEqual([decoder.pixelWidth, decoder.pixelHeight, decoder.pixelDepth], [1, 1, 1], "\(spacing)")
            try? FileManager.default.removeItem(at: url)
        }
        for slice in 0..<2 {
            try write(name: "slice-\(slice)", elements: [
                text(.instanceNumber, .IS, ["\(slice + 1)"]), raw(.pixelSpacing, "nan\\nan"),
                text(.sliceThickness, .DS, ["0"]), text(.sliceSpacing, .DS, ["-1"])
            ])
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual(volume.spacing, SIMD3(1, 1, 1))
        XCTAssertEqual(volume.geometryProvenance?.sliceSpacingSource, .defaultValue)
        XCTAssertEqual(volume.geometryProvenance?.isInPlaneSpacingCalibrated, false)
    }

    func test_invalidSpacingBetweenSlices_keepsAValidSliceThickness() throws {
        let url = try write(name: "thickness", elements: [decimals(.sliceThickness, [2.5]), raw(.sliceSpacing, "nan")])
        let decoder = try DCMDecoder(contentsOf: url)
        XCTAssertEqual(decoder.pixelDepth, 2.5)
        XCTAssertEqual(DicomSeriesLoader().headerSliceSpacingSource(decoder), .sliceThickness)
    }

    func test_enhancedFrameWithNonPositiveSliceInterval_usesTheNextValidValueOrTheDefault() {
        func interval(_ spacing: Double?, _ thickness: Double?) -> Double {
            DicomSeriesLoader.headerSliceInterval(
                DicomPixelMeasures(pixelSpacing: nil, sliceThickness: thickness, spacingBetweenSlices: spacing))
        }
        XCTAssertEqual(interval(-1, 0), 1)
        XCTAssertEqual(interval(.nan, 2.5), 2.5)
        XCTAssertEqual(interval(3, 2.5), 3)
        XCTAssertEqual(interval(nil, .infinity), 1)
        XCTAssertEqual(DicomSeriesLoader.headerSliceInterval(nil), 1)
    }

    // MARK: - Issue #3324

    func test_directionCosinesRoundedToThreeDecimals_areTheSameOrientation() throws {
        // A plane tilted by one degree: exact cosines on one slice, three decimals on the others, as GE MR writes.
        let exact = ["0.9998477", "0.0174524", "0", "-0.0174524", "0.9998477", "0"]
        let rounded = ["1.000", "0.017", "0.000", "-0.017", "1.000", "0.000"]
        for (slice, orientation) in [exact, rounded, rounded].enumerated() {
            try write(name: "slice-\(slice)", elements: [
                text(.instanceNumber, .IS, ["\(slice + 1)"]), decimals(.imagePositionPatient, [0, 0, 2 * Double(slice)]),
                text(.imageOrientationPatient, .DS, orientation)
            ])
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual(volume.depth, 3)
        XCTAssertEqual(volume.spacing.z, 2, accuracy: 1e-9)

        // Half a degree more is another orientation.
        try write(name: "slice-tilted", elements: [
            text(.instanceNumber, .IS, ["4"]), decimals(.imagePositionPatient, [0, 0, 6]),
            text(.imageOrientationPatient, .DS, ["0.9996573", "0.0261769", "0", "-0.0261769", "0.9996573", "0"])
        ])
        XCTAssertThrowsError(try DicomSeriesLoader().loadSeries(in: directory)) {
            guard case DicomSeriesLoaderError.inconsistentOrientation = $0 else { return XCTFail("\($0)") }
        }
    }

    func test_sliceReadBeforeTheFirstOrientation_isProjectedLikeTheOthers() throws {
        // "a" is listed first and has a position but no orientation; Instance Numbers run against the positions.
        for (name, z, instance, oriented) in [("a", 2.0, 1, false), ("b", 0.0, 2, true), ("c", 1.0, 3, true)] {
            try write(name: name, elements: [
                text(.instanceNumber, .IS, ["\(instance)"]), decimals(.imagePositionPatient, [0, 0, z])
            ] + (oriented ? [decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0])] : []))
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual(volume.geometryProvenance?.sliceOrdering, .imagePositionPatient)
        XCTAssertEqual(volume.imageInstances.map(\.instanceNumber), [2, 3, 1], "ordered along the normal")
        XCTAssertEqual(volume.spacing.z, 1)
    }

    func test_sliceWithoutPosition_ordersTheWholeSeriesByInstanceNumber() throws {
        for (name, z, instance) in [("a", Optional(2.0), 1), ("b", nil, 2), ("c", Optional(0.0), 3)] {
            try write(name: name, elements: [
                text(.instanceNumber, .IS, ["\(instance)"]), decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0])
            ] + (z.map { [decimals(.imagePositionPatient, [0, 0, $0])] } ?? []))
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual(volume.geometryProvenance?.sliceOrdering, .instanceNumber)
        XCTAssertEqual(volume.imageInstances.map(\.instanceNumber), [1, 2, 3])
    }

    func test_objectsWithoutRowsColumnsOrPixelData_areSkipped() throws {
        // Listed before the slices: it used to become the reference for the series' dimensions.
        let structureSet = DicomDataSet(elements: [
            text(.sopClassUID, .UI, ["1.2.840.10008.5.1.4.1.1.481.3"]), text(.sopInstanceUID, .UI, ["2.25.33240"]),
            text(.modality, .CS, ["RTSTRUCT"]), text(.seriesInstanceUID, .UI, ["2.25.30379"])
        ])
        try DicomDataSetWriter.part10Data(from: structureSet).write(to: directory.appendingPathComponent("0-rtstruct.dcm"))
        let directoryRecord = DicomDataSet(elements: [
            text(.sopClassUID, .UI, ["1.2.840.10008.1.3.10"]), text(.sopInstanceUID, .UI, ["2.25.33241"])
        ])
        try DicomDataSetWriter.part10Data(from: directoryRecord).write(to: directory.appendingPathComponent("1-dicomdir.dcm"))
        for slice in 0..<2 {
            try write(name: "slice-\(slice)", elements: [
                text(.instanceNumber, .IS, ["\(slice + 1)"]), decimals(.imagePositionPatient, [0, 0, Double(slice)]),
                decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0])
            ])
        }
        let volume = try DicomSeriesLoader().loadSeries(in: directory)
        XCTAssertEqual([volume.width, volume.height, volume.depth], [4, 2, 2])
    }

    func test_sopClassGeometry_reportsWhereItsSpacingCameFrom() throws {
        let scanned = try XCTUnwrap(DicomSOPClassGeometry(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0018_2010, vr: .DS, value: .strings(["0.25", "0.3"])),
            DicomDataElement(tag: 0x0018_0050, vr: .DS, value: .strings(["2"]))
        ]), sopClassUID: DicomSOPClassGeometry.secondaryCaptureSOPClassUID))
        XCTAssertTrue(scanned.isInPlaneSpacingCalibrated)
        XCTAssertEqual(scanned.frameStepSource, .sliceThickness)
        let bare = try XCTUnwrap(DicomSOPClassGeometry(dataSet: DicomDataSet(elements: []),
                                                       sopClassUID: DicomSOPClassGeometry.nuclearMedicineSOPClassUID))
        XCTAssertFalse(bare.isInPlaneSpacingCalibrated)
        XCTAssertEqual(bare.frameStepSource, .defaultValue)
    }

    func test_classicMultiframe_reportsStoredOrderAndItsFrameStep() throws {
        let url = try write(name: "nm", sopClassUID: DicomSOPClassGeometry.nuclearMedicineSOPClassUID, frames: 3, elements: [
            text(.modality, .CS, ["NM"]), text(.units, .CS, ["CNTS"]), decimals(.pixelSpacing, [4, 4]),
            decimals(.sliceSpacing, [4.5])
        ])
        let volume = try DicomSeriesLoader().loadClassicMultiframeVolume(at: url)
        XCTAssertEqual(volume.units, "CNTS")
        // Without an Image Type the object does not say that its frames are slices.
        XCTAssertEqual(volume.geometryProvenance, DicomSeriesVolumeGeometryProvenance(
            sliceOrdering: .undeclaredFrames, sliceSpacingSource: .spacingBetweenSlices,
            isInPlaneSpacingCalibrated: true, hasDeclaredOrientation: false
        ))
    }

    func test_enhancedFrames_resolveTheirOwnRescaleAndRescaleType_andTheVolumeReportsItsProvenance() throws {
        let url = try writeEnhanced()
        let volume = try DicomSeriesLoader().loadEnhancedMultiframeVolume(at: url)
        XCTAssertEqual(volume.units, "BQML")
        XCTAssertEqual(volume.geometryProvenance, DicomSeriesVolumeGeometryProvenance(
            sliceOrdering: .imagePositionPatient, sliceSpacingSource: .imagePositionPatient,
            isInPlaneSpacingCalibrated: true, hasDeclaredOrientation: true
        ))
        XCTAssertEqual(volume.sliceRescaleParameters.map(\.intercept), [-1000, -1024], "spatial order: the per-frame group's frame lies first")

        let reader = try DicomDecodedFrameReader(contentsOf: url)
        let first = try reader.frame(at: 0).metadata
        XCTAssertEqual(first.rescaleParameters, RescaleParameters(intercept: -1024, slope: 1), "shared group")
        XCTAssertEqual(first.rescaleType, "HU", "shared group")
        XCTAssertEqual(first.pixelSpacing, [0.5, 0.75], "Pixel Measures as row, column")
        let second = try reader.frame(at: 1).metadata
        XCTAssertEqual(second.rescaleParameters, RescaleParameters(intercept: -1000, slope: 2), "per-frame group")
        XCTAssertEqual(second.rescaleType, "HU", "the per-frame group declares no type: the shared one stands")
    }

    func test_classicFrame_carriesModalityLUTAndProjectionSpacingAttributes() throws {
        let lut: [UInt16] = [7, 8, 9, 10]
        let url = try write(name: "projection", sopClassUID: DicomSOPClassGeometry.secondaryCaptureSOPClassUID, elements: [
            lutSequence(.modalityLUTSequence, lut, type: "OD"),
            DicomDataElement(tag: 0x0018_1164, vr: .DS, value: .strings(["0.2", "0.3"])),
            DicomDataElement(tag: 0x0018_2010, vr: .DS, value: .strings(["0.4", "0.5"])),
            DicomDataElement(tag: 0x0018_1114, vr: .DS, value: .strings(["1.25"])),
            text(.rescaleType, .LO, ["US"]),
            DicomDataElement(tag: 0x0028_0A02, vr: .CS, value: .strings(["GEOMETRY"])),
            DicomDataElement(tag: 0x0028_0034, vr: .IS, value: .strings(["4", "3"]))
        ])
        let metadata = try DicomDecodedFrameReader(contentsOf: url).frame(at: 0).metadata
        XCTAssertEqual(metadata.modalityLUTs.first?.data, lut)
        XCTAssertEqual(metadata.modalityLUTs.first?.lutType, "OD")
        XCTAssertEqual(metadata.pixelSpacing, [])
        XCTAssertEqual(metadata.imagerPixelSpacing, [0.2, 0.3])
        XCTAssertEqual(metadata.nominalScannedPixelSpacing, [0.4, 0.5])
        XCTAssertEqual(metadata.pixelSpacingCalibrationType, "GEOMETRY")
        XCTAssertEqual(metadata.estimatedRadiographicMagnificationFactor, 1.25)
        XCTAssertEqual(metadata.pixelAspectRatio, [4, 3])
        XCTAssertEqual(metadata.rescaleType, "US")
    }

    /// Issue #4444: a Rescale Slope of 0 in a functional group, shared or of one frame, is read as 1 as it is in a classic
    /// object, with the declared intercept. The other frame keeps its own, in the 2D and in the volume.
    func test_enhancedRescaleSlopeZero_isReadAsOne() throws {
        let cases: [(shared: Double, frame: Double, slopes: [Double])] = [(0, 2, [1, 2]), (1.5, 0, [1.5, 1])]
        for (shared, frame, slopes) in cases {
            let url = try writeEnhanced(sharedSlope: shared, frameSlope: frame)
            let reader = try DicomDecodedFrameReader(contentsOf: url)
            let rescales = try (0..<2).map { try reader.frame(at: $0).metadata.rescaleParameters }
            XCTAssertEqual(rescales.map(\.slope), slopes)
            XCTAssertEqual(rescales.map(\.intercept), [-1024, -1000])
            let volume = try DicomSeriesLoader().loadEnhancedMultiframeVolume(at: url)
            XCTAssertEqual(volume.sliceRescaleParameters.map(\.slope), slopes.reversed(), "The second frame lies first")
            XCTAssertEqual(volume.sliceRescaleParameters.map(\.intercept), [-1000, -1024])
        }
    }

    /// Issue #3032: MONOCHROME1 voxels are the values written, as GDCM and the own stream deliver them; the inversion
    /// is a display step after the modality rescale and VOI. Native and RLE classic slices, and a classic multi-frame.
    func test_monochrome1Volumes_keepTheStoredSamples() throws {
        for bitsStored in [16, 12] {
            let series = directory.appendingPathComponent("mono1-\(bitsStored)")
            try FileManager.default.createDirectory(at: series, withIntermediateDirectories: true)
            for slice in 0..<2 {
                let url = try write(name: "mono1-\(bitsStored)/slice-\(slice)", photometric: "MONOCHROME1",
                                    bitsStored: bitsStored, elements: [
                    decimals(.imagePositionPatient, [0, 0, Double(slice)]), decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0])
                ])
                if slice == 1 {
                    try DicomTranscoder().transcode(contentsOf: url, to: .rleLossless).write(to: url)
                }
            }
            let volume = try DicomSeriesLoader().loadSeries(in: series)
            XCTAssertEqual(Self.int16(volume.voxels), (0..<16).map { Int16($0 % 8) }, "\(bitsStored)-bit classic series")

            let multiframe = try write(name: "mono1-nm-\(bitsStored)", sopClassUID: DicomSOPClassGeometry.nuclearMedicineSOPClassUID,
                                       frames: 2, photometric: "MONOCHROME1", bitsStored: bitsStored, elements: [])
            let frames = try DicomSeriesLoader().loadClassicMultiframeVolume(at: multiframe)
            XCTAssertEqual(Self.int16(frames.voxels), (0..<16).map(Int16.init), "\(bitsStored)-bit classic multi-frame")
        }
    }

    // MARK: - Fixtures

    private static func int16(_ data: Data) -> [Int16] {
        data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    /// One 4 × 2 unsigned 16-bit object (CT unless named), `frames` frames.
    @discardableResult
    private func write(name: String, sopClassUID: String = "1.2.840.10008.5.1.4.1.1.2", frames: Int = 1,
                       photometric: String = "MONOCHROME2", bitsStored: Int = 16,
                       elements extra: [DicomDataElement]) throws -> URL {
        var pixels = Data()
        for value in 0..<(8 * frames) { pixels.append(UInt8(value)); pixels.append(0) }
        var elements = [
            text(.sopClassUID, .UI, [sopClassUID]), text(.sopInstanceUID, .UI, ["2.25.3037\(abs(name.hashValue) % 100_000)"]),
            text(.seriesInstanceUID, .UI, ["2.25.30371"]), text(.studyInstanceUID, .UI, ["2.25.30372"]),
            unsigned(.samplesPerPixel, 1), text(.photometricInterpretation, .CS, [photometric]),
            unsigned(.rows, 2), unsigned(.columns, 4), unsigned(.bitsAllocated, 16), unsigned(.bitsStored, UInt(bitsStored)),
            unsigned(.highBit, UInt(bitsStored - 1)), unsigned(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(pixels))
        ] + extra
        if frames > 1 { elements.append(text(.numberOfFrames, .IS, ["\(frames)"])) }
        let url = directory.appendingPathComponent("\(name).dcm")
        try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: elements)).write(to: url)
        return url
    }

    /// Two frames 2 mm apart: the shared Pixel Value Transformation (-1024, HU) and a per-frame one on the second
    /// stored frame (slope 2, intercept -1000, no type), which lies first along the normal.
    private func writeEnhanced(sharedSlope: Double = 1, frameSlope: Double = 2) throws -> URL {
        let shared = DicomDataSet(elements: [
            sequence(.pixelMeasuresSequence, [DicomDataSet(elements: [decimals(.pixelSpacing, [0.5, 0.75])])]),
            sequence(.planeOrientationSequence, [DicomDataSet(elements: [
                decimals(.imageOrientationPatient, [1, 0, 0, 0, 1, 0])
            ])]),
            sequence(.pixelValueTransformationSequence, [DicomDataSet(elements: [
                decimals(.rescaleIntercept, [-1024]), decimals(.rescaleSlope, [sharedSlope]), text(.rescaleType, .LO, ["HU"])
            ])])
        ])
        let perFrame = [
            DicomDataSet(elements: [sequence(.planePositionSequence, [DicomDataSet(elements: [
                decimals(.imagePositionPatient, [0, 0, 2])
            ])])]),
            DicomDataSet(elements: [
                sequence(.planePositionSequence, [DicomDataSet(elements: [decimals(.imagePositionPatient, [0, 0, 0])])]),
                sequence(.pixelValueTransformationSequence, [DicomDataSet(elements: [
                    decimals(.rescaleIntercept, [-1000]), decimals(.rescaleSlope, [frameSlope])
                ])])
            ])
        ]
        return try write(name: "enhanced", sopClassUID: "1.2.840.10008.5.1.4.1.1.128.1", frames: 2, elements: [
            text(.units, .CS, ["BQML"]),
            sequence(.sharedFunctionalGroupsSequence, [shared]), sequence(.perFrameFunctionalGroupsSequence, perFrame)
        ])
    }

    private func lutSequence(_ tag: DicomTag, _ entries: [UInt16], type: String? = nil) -> DicomDataElement {
        var table = Data()
        for entry in entries { table.append(UInt8(entry & 0xFF)); table.append(UInt8(entry >> 8)) }
        var elements = [
            DicomDataElement(tag: DicomTag.lutDescriptor.rawValue, vr: .US,
                             value: .unsignedIntegers([UInt(entries.count), 0, 16])),
            DicomDataElement(tag: DicomTag.lutData.rawValue, vr: .OW, value: .bytes(table))
        ]
        if let type { elements.append(text(.modalityLUTType, .LO, [type])) }
        return sequence(tag, [DicomDataSet(elements: elements)])
    }

    private func text(_ tag: DicomTag, _ vr: DicomVR, _ values: [String]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings(values))
    }

    /// A DS element with bytes the writer's grammar check would refuse.
    private func raw(_ tag: DicomTag, _ value: String) -> DicomDataElement {
        let padded = value.utf8.count % 2 == 0 ? value : value + " "
        return DicomDataElement(tag: tag.rawValue, vr: .UN, value: .bytes(Data(padded.utf8)))
    }

    private func decimals(_ tag: DicomTag, _ values: [Double]) -> DicomDataElement {
        text(tag, .DS, values.map { "\($0)" })
    }

    private func unsigned(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
    }

    private func sequence(_ tag: DicomTag, _ items: [DicomDataSet]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .SQ, value: .sequence(items.map(DicomSequenceItem.init(dataSet:))))
    }
}
