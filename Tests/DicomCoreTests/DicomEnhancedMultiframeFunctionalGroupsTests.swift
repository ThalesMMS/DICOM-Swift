//
//  DicomEnhancedMultiframeFunctionalGroupsTests.swift
//  DicomCoreTests
//
//  Checks shared and per-frame geometry, private dimensions, and concatenation metadata without
//  pixel decoding.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import simd
import XCTest
@testable import DicomCore

final class DicomEnhancedMultiframeFunctionalGroupsTests: XCTestCase {
    func test_privateDimensionAndConcatenationMetadata_parseWithoutDecodingPixels() throws {
        let fixture = Self.enhancedStorageFixtures[0]
        var dataSet = enhancedDataSet(fixture: fixture)
        dataSet.set(sequence(.dimensionOrganizationSequence, [.init(elements: [
            .init(tag: DicomTag.dimensionOrganizationUID.rawValue, vr: .UI, value: .strings(["1.2.3"]))
        ])]))
        dataSet.set(sequence(.dimensionIndexSequence, [.init(elements: [
            .init(tag: DicomTag.dimensionOrganizationUID.rawValue, vr: .UI, value: .strings(["1.2.3"])),
            .init(tag: DicomTag.dimensionIndexPointer.rawValue, vr: .AT, value: .unsignedIntegers([0x0019_1010])),
            .init(tag: DicomTag.functionalGroupPointer.rawValue, vr: .AT, value: .unsignedIntegers([0x0019_1020])),
            .init(tag: 0x0020_9213, vr: .LO, value: .strings(["TEST ATTRIBUTE"])),
            .init(tag: 0x0020_9238, vr: .LO, value: .strings(["TEST GROUP"])),
            .init(tag: 0x0020_9421, vr: .LO, value: .strings(["Parameter"]))
        ])]))
        dataSet.set(.init(tag: 0x0020_9161, vr: .UI, value: .strings(["1.2.8"])))
        dataSet.set(.init(tag: 0x0020_0242, vr: .UI, value: .strings(["1.2.9"])))
        dataSet.set(.init(tag: 0x0020_9162, vr: .US, value: .unsignedIntegers([2])))
        dataSet.set(.init(tag: 0x0020_9163, vr: .US, value: .unsignedIntegers([3])))
        dataSet.set(.init(tag: 0x0020_9228, vr: .UL, value: .unsignedIntegers([3])))
        let decoder = try open(dataSet: dataSet, fixture: fixture)
        let source = try DicomEnhancedFrameSource(decoder: decoder)
        let axis = try XCTUnwrap(source.groups.dimensionOrganization?.indexes.first)
        XCTAssertEqual(axis.dimensionIndexPrivateCreator, "TEST ATTRIBUTE")
        XCTAssertEqual(axis.functionalGroupPrivateCreator, "TEST GROUP")
        XCTAssertEqual(axis.descriptionLabel, "Parameter")
        XCTAssertEqual(source.concatenation?.sourceSOPInstanceUID, "1.2.9")
        XCTAssertEqual(source.concatenation?.number, 2)
        XCTAssertEqual(source.concatenation?.totalNumber, 3)
        XCTAssertEqual(source.concatenation?.frameOffset, 3)
        XCTAssertEqual(source.groups.declaredFrameCount, 3)
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    func testEnhancedFunctionalGroupsResolveSharedAndPerFrameGeometry() throws {
        for fixture in Self.enhancedStorageFixtures {
            let decoder = try openEnhancedFixture(transferSyntax: .explicitVRLittleEndian, fixture: fixture)
            try assertEnhancedFunctionalGroups(on: decoder, referencedSOPClassUID: fixture.sopClassUID)
        }
    }

    func testEnhancedFunctionalGroupsParseImplicitVRLittleEndian() throws {
        let decoder = try openEnhancedFixture(transferSyntax: .implicitVRLittleEndian, fixture: Self.enhancedStorageFixtures[0])
        let groups = try XCTUnwrap(decoder.enhancedMultiframeFunctionalGroups)

        XCTAssertEqual(groups.frameCount, 3)
        XCTAssertEqual(groups.geometry(forFrame: 1)?.imagePositionPatient, SIMD3<Double>(0, 0, 1.5))
        XCTAssertEqual(groups.framesInSpatialOrder.map(\.index), [2, 1, 0])
        XCTAssertEqual(groups.framesInTemporalOrder.map(\.index), [1, 0, 2])
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    func testEnhancedFunctionalGroupsReturnNilWhenSequencesAreAbsent() throws {
        let dataSet = baseImageDataSet(elements: [], fixture: Self.enhancedStorageFixtures[0])
        let decoder = try open(dataSet: dataSet, fixture: Self.enhancedStorageFixtures[0])

        XCTAssertNil(decoder.enhancedMultiframeFunctionalGroups)
        XCTAssertNil(decoder.enhancedFrameGeometry(at: 0))
    }

    func test_declaredFramesBeyondThePixelData_areNotResolvedWithoutAnItemOfTheirOwn() throws {
        let fixture = Self.enhancedStorageFixtures[0]
        for declared in ["4", "3000000000", "999999999999"] {
            var dataSet = enhancedDataSet(fixture: fixture)
            dataSet.set(string(.numberOfFrames, vr: .IS, declared))
            let withItems = try XCTUnwrap(open(dataSet: dataSet, fixture: fixture).enhancedMultiframeFunctionalGroups)
            XCTAssertEqual(withItems.declaredFrameCount, Int(declared))
            XCTAssertEqual(withItems.perFrame.count, 3)
            XCTAssertEqual(withItems.frames.map(\.index), [0, 1, 2])
            XCTAssertEqual(withItems.geometry(forFrame: 1)?.imagePositionPatient, SIMD3<Double>(0, 0, 1.5))

            // The Pixel Data holds three 16-bit frames of one pixel.
            dataSet.remove(.perFrameFunctionalGroupsSequence)
            let sharedOnly = try XCTUnwrap(open(dataSet: dataSet, fixture: fixture).enhancedMultiframeFunctionalGroups)
            XCTAssertEqual(sharedOnly.declaredFrameCount, Int(declared))
            XCTAssertEqual(sharedOnly.frameCount, 3)

            // Of the two encapsulated fragments, each holds one frame.
            dataSet.set(bytes(.pixelData, vr: .OB, Data([
                0xFE, 0xFF, 0x00, 0xE0, 0, 0, 0, 0, 0xFE, 0xFF, 0x00, 0xE0, 2, 0, 0, 0, 1, 1,
                0xFE, 0xFF, 0x00, 0xE0, 2, 0, 0, 0, 2, 2, 0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0
            ])))
            let encapsulated = try open(dataSet: dataSet, transferSyntax: .rleLossless, fixture: fixture)
            XCTAssertEqual(encapsulated.enhancedMultiframeFunctionalGroups?.frameCount, 2)
        }
    }

    func test_storedFramesWithoutItemsOfTheirOwn_takeTheSharedGroups() throws {
        let fixture = Self.enhancedStorageFixtures[0]
        var dataSet = enhancedDataSet(fixture: fixture)
        dataSet.remove(.perFrameFunctionalGroupsSequence)
        let groups = try XCTUnwrap(open(dataSet: dataSet, fixture: fixture).enhancedMultiframeFunctionalGroups)

        XCTAssertEqual(groups.frames.map(\.index), [0, 1, 2])
        XCTAssertTrue(groups.frames.allSatisfy {
            $0.functionalGroups.pixelMeasures?.pixelSpacing == SIMD2<Double>(0.5, 0.75)
        })
    }

    /// Issue #4486: an Enhanced XA has them in macros of its own, and a frame's win over the shared ones.
    func test_imagerSpacingAndDisplayShutter_ofAFrame_comeFromItsGroupsThenTheSharedOnesThenTheImage() throws {
        let fixture = EnhancedStorageFixture(modality: "XA", sopClassUID: "1.2.840.10008.5.1.4.1.1.12.1.1")
        func macros(radius: Int?, spacing: [String]?) -> DicomDataSet {
            var elements: [DicomDataElement] = []
            if let radius {
                elements.append(.init(tag: 0x0018_9472, vr: .SQ, value: .sequence([.init(dataSet: .init(elements: shutter(radius)))])))
            }
            if let spacing {
                elements.append(.init(tag: 0x0028_9443, vr: .SQ, value: .sequence([.init(dataSet: .init(elements: [
                    .init(tag: 0x0018_1164, vr: .DS, value: .strings(spacing))
                ]))])))
            }
            return DicomDataSet(elements: elements)
        }
        func shutter(_ radius: Int) -> [DicomDataElement] {
            [
                string(.shutterShape, vr: .CS, "CIRCULAR"),
                .init(tag: DicomTag.centerOfCircularShutter.rawValue, vr: .IS, value: .strings(["1", "2"])),
                string(.radiusOfCircularShutter, vr: .IS, String(radius)),
                us(.shutterPresentationValue, radius)
            ]
        }
        let perFrame = sequence(.perFrameFunctionalGroupsSequence, [
            macros(radius: nil, spacing: nil), macros(radius: 7, spacing: ["0.3", "0.4"]), macros(radius: nil, spacing: nil)
        ])
        let shared = sequence(.sharedFunctionalGroupsSequence, [macros(radius: 5, spacing: ["0.1", "0.2"])])
        let image: [DicomDataElement] = shutter(9) + [.init(tag: 0x0018_1164, vr: .DS, value: .strings(["0.5", "0.6"]))]
        let cases: [(elements: [DicomDataElement], radii: [Int?], spacings: [[Double]])] = [
            ([shared, perFrame] + image, [5, 7, 5], [[0.1, 0.2], [0.3, 0.4], [0.1, 0.2]]),
            ([perFrame] + image, [9, 7, 9], [[0.5, 0.6], [0.3, 0.4], [0.5, 0.6]]),
            ([perFrame], [nil, 7, nil], [[], [0.3, 0.4], []]),
            (image, [9, 9, 9], [[0.5, 0.6], [0.5, 0.6], [0.5, 0.6]])
        ]
        for (index, value) in cases.enumerated() {
            for syntax in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian] {
                let decoder = try open(
                    dataSet: baseImageDataSet(elements: value.elements, fixture: fixture), transferSyntax: syntax, fixture: fixture
                )
                let dataSet = decoder.dataSetWithoutPixelData
                for frame in 0..<3 {
                    let (shutters, presentationValue) = decoder.displayShutter(forFrame: frame, in: dataSet)
                    let expected: [DicomPresentationShutter] = value.radii[frame].map {
                        [DicomPresentationShutter.circular(center: SIMD2<Int32>(1, 2), radius: Int32($0))]
                    } ?? []
                    XCTAssertEqual(shutters, expected, "case \(index), frame \(frame)")
                    XCTAssertEqual(presentationValue, value.radii[frame], "case \(index), frame \(frame)")
                    let metadata = try DicomDecodedFrameReader(decoder: decoder).metadata(forFrame: frame)
                    XCTAssertEqual(metadata.imagerPixelSpacing, value.spacings[frame], "case \(index), frame \(frame)")
                }
            }
        }
    }

    /// Issue #4388: functional groups written as UN give the same geometry.
    func test_functionalGroupsWrittenAsUN_giveTheSameGeometry() throws {
        let fixture = Self.enhancedStorageFixtures[0]
        let tags: Set<Int> = [DicomTag.sharedFunctionalGroupsSequence.rawValue, DicomTag.perFrameFunctionalGroupsSequence.rawValue]
        let expected = try open(dataSet: enhancedDataSet(fixture: fixture), fixture: fixture)
        for undefinedLength in [false, true] {
            let opaque = try enhancedDataSet(fixture: fixture).givingSequencesAsUN(tags, undefinedLength: undefinedLength)
            XCTAssertEqual(opaque.elements.filter { $0.vr == .UN }.count, 2)
            let decoder = try open(dataSet: opaque, fixture: fixture)
            try assertEnhancedFunctionalGroups(on: decoder, referencedSOPClassUID: fixture.sopClassUID)
            for frame in 0..<3 {
                XCTAssertNotNil(decoder.enhancedFrameGeometry(at: frame))
                XCTAssertEqual(decoder.enhancedFrameGeometry(at: frame), expected.enhancedFrameGeometry(at: frame))
            }
        }
    }

    private func assertEnhancedFunctionalGroups(
        on decoder: DCMDecoder,
        referencedSOPClassUID: String
    ) throws {
        let groups = try XCTUnwrap(decoder.enhancedMultiframeFunctionalGroups)

        XCTAssertTrue(decoder.pixelsNotLoaded)
        XCTAssertEqual(groups.frameCount, 3)
        XCTAssertEqual(groups.shared?.pixelMeasures?.pixelSpacing, SIMD2<Double>(0.5, 0.75))
        XCTAssertEqual(groups.shared?.pixelMeasures?.sliceThickness, 1.25)
        XCTAssertEqual(groups.shared?.pixelMeasures?.spacingBetweenSlices, 1.5)
        XCTAssertEqual(groups.shared?.frameVOI?.voiLUTs.first?.data, [0, 85, 170, 255])
        XCTAssertEqual(groups.frames[0].functionalGroups.frameVOI?.voiLUTs.first?.descriptor.firstMappedValue, 10)
        XCTAssertEqual(groups.frames[1].functionalGroups.frameVOI?.voiLUTs.first?.descriptor.firstMappedValue, 0)

        let first = try XCTUnwrap(groups.geometry(forFrame: 0))
        XCTAssertEqual(first.imagePositionPatient, SIMD3<Double>(0, 0, 3))
        XCTAssertEqual(first.imageOrientationPatient?.row, SIMD3<Double>(1, 0, 0))
        XCTAssertEqual(first.imageOrientationPatient?.column, SIMD3<Double>(0, 1, 0))
        XCTAssertEqual(first.positionAlongNormal, 3)
        XCTAssertEqual(first.frameContent?.dimensionIndexValues, [2, 3])
        XCTAssertEqual(first.frameContent?.stackID, "A")
        XCTAssertEqual(first.frameContent?.inStackPositionNumber, 3)
        XCTAssertEqual(first.frameContent?.temporalPositionIndex, 2)
        XCTAssertEqual(first.frameContent?.frameAcquisitionNumber, 20)

        let sourceReference = try XCTUnwrap(first.sourceImageReferences.first)
        XCTAssertEqual(sourceReference.referencedSOPClassUID, referencedSOPClassUID)
        XCTAssertEqual(sourceReference.referencedSOPInstanceUID, "1.2.826.0.1.3680043.10.221.1")
        XCTAssertEqual(sourceReference.referencedFrameNumbers, [7])
        XCTAssertEqual(sourceReference.referencedSegmentNumbers, [2, 4])
        XCTAssertEqual(sourceReference.referencedWaveformChannels, [1, 3])

        XCTAssertEqual(groups.framesInSpatialOrder.map(\.index), [2, 1, 0])
        XCTAssertEqual(groups.framesInTemporalOrder.map(\.index), [1, 0, 2])
        XCTAssertEqual(decoder.enhancedFrameGeometry(at: 2)?.imagePositionPatient, SIMD3<Double>(0, 0, 0))
        XCTAssertNil(decoder.enhancedFrameGeometry(at: 3))
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    private func openEnhancedFixture(
        transferSyntax: DicomTransferSyntax,
        fixture: EnhancedStorageFixture
    ) throws -> DCMDecoder {
        try open(dataSet: enhancedDataSet(fixture: fixture), transferSyntax: transferSyntax, fixture: fixture)
    }

    private func open(
        dataSet: DicomDataSet,
        transferSyntax: DicomTransferSyntax = .explicitVRLittleEndian,
        fixture: EnhancedStorageFixture
    ) throws -> DCMDecoder {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("enhanced_multiframe_\(UUID().uuidString).dcm")
        let data = try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: transferSyntax,
                mediaStorageSOPClassUID: fixture.sopClassUID
            )
        )
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DCMDecoder(contentsOf: url)
    }

    private func enhancedDataSet(fixture: EnhancedStorageFixture) -> DicomDataSet {
        baseImageDataSet(elements: [
            sequence(.sharedFunctionalGroupsSequence, [
                DicomDataSet(elements: [
                    sequence(.pixelMeasuresSequence, [
                        DicomDataSet(elements: [
                            ds(.pixelSpacing, ["0.5", "0.75"]),
                            ds(.sliceThickness, ["1.25"]),
                            ds(.sliceSpacing, ["1.5"])
                        ])
                    ]),
                    sequence(.planeOrientationSequence, [
                        DicomDataSet(elements: [
                            ds(.imageOrientationPatient, ["1", "0", "0", "0", "1", "0"])
                        ])
                    ]),
                    sequence(.frameVOILUTSequence, [
                        DicomDataSet(elements: [
                            sequence(.voiLUTSequence, [voiLUTDataSet(firstMappedValue: 0)])
                        ])
                    ])
                ])
            ]),
            sequence(.perFrameFunctionalGroupsSequence, [
                perFrameDataSet(
                    z: 3,
                    dimensionIndexValues: [2, 3],
                    inStackPositionNumber: 3,
                    temporalPositionIndex: 2,
                    frameAcquisitionNumber: 20,
                    sourceFrame: 7,
                    fixture: fixture
                ),
                perFrameDataSet(
                    z: 1.5,
                    dimensionIndexValues: [1, 2],
                    inStackPositionNumber: 2,
                    temporalPositionIndex: 1,
                    frameAcquisitionNumber: 10,
                    sourceFrame: nil,
                    fixture: fixture
                ),
                perFrameDataSet(
                    z: 0,
                    dimensionIndexValues: [3, 1],
                    inStackPositionNumber: 1,
                    temporalPositionIndex: 3,
                    frameAcquisitionNumber: 30,
                    sourceFrame: nil,
                    fixture: fixture
                )
            ])
        ], fixture: fixture)
    }

    private func perFrameDataSet(
        z: Double,
        dimensionIndexValues: [Int],
        inStackPositionNumber: Int,
        temporalPositionIndex: Int,
        frameAcquisitionNumber: Int,
        sourceFrame: Int?,
        fixture: EnhancedStorageFixture
    ) -> DicomDataSet {
        var elements = [
            sequence(.frameContentSequence, [
                DicomDataSet(elements: [
                    ul(.dimensionIndexValues, dimensionIndexValues),
                    string(.stackID, vr: .SH, "A"),
                    ul(.inStackPositionNumber, [inStackPositionNumber]),
                    ul(.temporalPositionIndex, [temporalPositionIndex]),
                    ul(.frameAcquisitionNumber, [frameAcquisitionNumber])
                ])
            ]),
            sequence(.planePositionSequence, [
                DicomDataSet(elements: [
                    ds(.imagePositionPatient, ["0", "0", String(z)])
                ])
            ])
        ]

        if let sourceFrame {
            elements.append(sequence(.frameVOILUTSequence, [
                DicomDataSet(elements: [
                    sequence(.voiLUTSequence, [voiLUTDataSet(firstMappedValue: 10)])
                ])
            ]))
            elements.append(sequence(.derivationImageSequence, [
                DicomDataSet(elements: [
                    sequence(.sourceImageSequence, [
                        DicomDataSet(elements: [
                            string(.referencedSOPClassUID, vr: .UI, fixture.sopClassUID),
                            string(.referencedSOPInstanceUID, vr: .UI, "1.2.826.0.1.3680043.10.221.1"),
                            string(.referencedFrameNumber, vr: .IS, String(sourceFrame)),
                            .init(tag: 0x0062000B, vr: .US, value: .unsignedIntegers([2, 4])),
                            .init(tag: 0x0040A0B0, vr: .US, value: .unsignedIntegers([1, 3]))
                        ])
                    ])
                ])
            ]))
        }

        return DicomDataSet(elements: elements)
    }

    private func voiLUTDataSet(firstMappedValue: Int) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(
                tag: DicomTag.lutDescriptor.rawValue,
                vr: .US,
                value: .unsignedIntegers([4, UInt(firstMappedValue), 8])
            ),
            string(.lutExplanation, vr: .LO, "Enhanced LUT"),
            bytes(.lutData, vr: .OW, Data([0, 85, 170, 255]))
        ])
    }

    private func baseImageDataSet(
        elements extraElements: [DicomDataElement],
        fixture: EnhancedStorageFixture
    ) -> DicomDataSet {
        DicomDataSet(elements: [
            string(0x00080016, vr: .UI, fixture.sopClassUID),
            string(.sopInstanceUID, vr: .UI, "1.2.826.0.1.3680043.10.221.221"),
            string(.modality, vr: .CS, fixture.modality),
            us(.samplesPerPixel, 1),
            string(.photometricInterpretation, vr: .CS, "MONOCHROME2"),
            string(.numberOfFrames, vr: .IS, "3"),
            us(.rows, 1),
            us(.columns, 1),
            us(.bitsAllocated, 16),
            us(.bitsStored, 16),
            us(.highBit, 15),
            us(.pixelRepresentation, 0),
            bytes(.pixelData, vr: .OW, Data([1, 0, 2, 0, 3, 0]))
        ] + extraElements)
    }

    private func sequence(_ tag: DicomTag, _ dataSets: [DicomDataSet]) -> DicomDataElement {
        DicomDataElement(
            tag: tag.rawValue,
            vr: .SQ,
            value: .sequence(dataSets.map { DicomSequenceItem(dataSet: $0) })
        )
    }

    private func string(_ tag: DicomTag, vr: DicomVR, _ value: String) -> DicomDataElement {
        string(tag.rawValue, vr: vr, value)
    }

    private func string(_ tag: Int, vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }

    private func ds(_ tag: DicomTag, _ values: [String]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .DS, value: .strings(values))
    }

    private func us(_ tag: DicomTag, _ value: Int) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([UInt(value)]))
    }

    private func ul(_ tag: DicomTag, _ values: [Int]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .UL, value: .unsignedIntegers(values.map(UInt.init)))
    }

    private func bytes(_ tag: DicomTag, vr: DicomVR, _ value: Data) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .bytes(value))
    }

    private struct EnhancedStorageFixture {
        let modality: String
        let sopClassUID: String
    }

    private static let enhancedStorageFixtures = [
        EnhancedStorageFixture(modality: "CT", sopClassUID: "1.2.840.10008.5.1.4.1.1.2.1"),
        EnhancedStorageFixture(modality: "MR", sopClassUID: "1.2.840.10008.5.1.4.1.1.4.1"),
        EnhancedStorageFixture(modality: "PT", sopClassUID: "1.2.840.10008.5.1.4.1.1.130")
    ]
}
