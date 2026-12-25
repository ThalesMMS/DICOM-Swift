//
//  DicomDisplayTransformTests.swift
//  DicomCoreTests
//
//  Checks byte and word lookup tables and clamps presentation values to their declared bit depth.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import XCTest
@testable import DicomCore

final class DicomDisplayTransformTests: XCTestCase {
    func test_storedPixelValues_enforcesOutputByteBudget() throws {
        let url = try makeTemporaryDICOM(pixelValues: [0, 100, 1024, 2048], extraElements: [])
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try DCMDecoder(contentsOf: url)
        let requiredBytes = 4 * MemoryLayout<Int>.stride
        XCTAssertNil(decoder.storedPixelValues(maximumOutputBytes: requiredBytes - 1))
        XCTAssertNil(decoder.storedPixelValues(maximumOutputBytes: -1))
        XCTAssertEqual(decoder.storedPixelValues(maximumOutputBytes: requiredBytes), [0, 100, 1024, 2048])
        XCTAssertNil(decoder.storedPixelValues(frame: 1, maximumOutputBytes: requiredBytes))
        XCTAssertNil(decoder.storedPixelValues(sample: 1, maximumOutputBytes: requiredBytes))
    }

    func test_eightBitLookupTable_acceptsByteAndWordEntries() throws {
        for (bytes, littleEndian): ([UInt8], Bool) in [
            ([1, 64, 128, 255], true), ([1, 0, 64, 0, 128, 0, 255, 0], true),
            ([0, 1, 0, 64, 0, 128, 0, 255], false)
        ] {
            let dataSet = DicomDataSet(elements: [us(.lutDescriptor, [4, 0, 8]), self.bytes(.lutData, vr: .OW, Data(bytes))])
            let table = try XCTUnwrap(DicomLookupTableParser.lookupTable(from: dataSet, typeTag: nil, littleEndian: littleEndian))
            XCTAssertEqual(table.data, [1, 64, 128, 255])
        }
    }

    func test_presentationTable_clampsEntriesToDescriptorBitDepth() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 0, bitsPerEntry: 8))
        let table = DicomLookupTable(descriptor: descriptor, explanation: nil, lutType: nil,
                                    data: [0, 128, 256, UInt16.max])
        let profile = DicomDisplayTransformProfile(presentationLUT: table)
        let selection = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 4))
        XCTAssertEqual([0.0, 1, 2, 3].map {
            profile.displayValue(forStoredPixelValue: $0, selection: selection)
        }, [0, 128, 255, 255])
    }

    func test_linearWindowAndInversion_quantizesExactBytes() {
        let selection = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 4))
        let profile = DicomDisplayTransformProfile()
        let inverse = DicomDisplayTransformProfile(presentationLUTShape: .inverse)
        // lower = 0, denominator = 3: floor([0, 1/3, 2/3, 1] * 255).
        XCTAssertEqual([0.0, 1, 2, 3].map { profile.displayValue(forStoredPixelValue: $0, selection: selection) },
                       [0, 85, 170, 255])
        XCTAssertEqual(inverse.displayValue(forStoredPixelValue: 0.5, selection: selection), 213)
        let threshold = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 1))
        XCTAssertEqual(profile.displayValue(forStoredPixelValue: 1.5, selection: threshold), 0)
        XCTAssertEqual(profile.displayValue(forStoredPixelValue: 1.5001, selection: threshold), 255)
    }

    func test_presentationTable_appliesAfterMonochromeInversionAndIgnoresShape() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 7, bitsPerEntry: 8))
        let table = DicomLookupTable(descriptor: descriptor, explanation: "Presentation", lutType: nil,
                                    data: [0, 32, 128, 255])
        let profile = DicomDisplayTransformProfile(presentationLUTShape: .inverse,
                                                   photometricInterpretation: "MONOCHROME1", presentationLUT: table)
        let selection = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 4))
        XCTAssertEqual([0.0, 1, 2, 3].map { profile.displayValue(forStoredPixelValue: $0, selection: selection) },
                       [255, 128, 32, 0])
    }

    func test_presentationTable_indexesFullVOIRangeAndTruncatesOutput() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 7, bitsPerEntry: 16))
        let table = DicomLookupTable(descriptor: descriptor, explanation: nil, lutType: nil,
                                    data: [0, 10000, 40000, 65535])
        let selection = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 4))
        for (photometric, expected): (String, [UInt8]) in [
            ("MONOCHROME2", [0, 38, 155, 255, 255]),
            ("MONOCHROME1", [255, 255, 155, 38, 0])
        ] {
            let profile = DicomDisplayTransformProfile(presentationLUTShape: .inverse,
                photometricInterpretation: photometric, presentationLUT: table)
            XCTAssertEqual([0.0, 0.5, 1.5, 2.5, 3].map {
                profile.displayValue(forStoredPixelValue: $0, selection: selection)
            }, expected.map(Optional.some))
        }
    }

    func test_presentationTable_preservesAdjacentTwelveBitInputs() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4096, firstMappedValue: 0, bitsPerEntry: 8))
        let table = DicomLookupTable(descriptor: descriptor, explanation: nil, lutType: nil,
                                    data: (0..<4096).map { $0.isMultiple(of: 2) ? 0 : 255 })
        let profile = DicomDisplayTransformProfile(presentationLUT: table)
        let selection = DicomDisplaySelection.customWindow(WindowSettings(center: 2048, width: 4096))
        XCTAssertEqual([1000.0, 1001, 1002, 1003].map {
            profile.displayValue(forStoredPixelValue: $0, selection: selection)
        }, [0, 255, 0, 255])
    }

    func testRawAndModalityValuesUseDecoderDisplayProfile() throws {
        let url = try makeTemporaryDICOM(
            pixelValues: [0, 100, 1024, 2048],
            extraElements: [
                ds(.rescaleIntercept, ["-1024"]),
                ds(.rescaleSlope, ["1"]),
                string(.rescaleType, vr: .LO, "HU")
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let profile = decoder.displayTransformProfile

        XCTAssertEqual(decoder.storedPixelValue(at: 0), 0)
        XCTAssertEqual(decoder.storedPixelValue(at: 2), 1024)
        XCTAssertEqual(decoder.modalityPixelValue(at: 2), 0)
        XCTAssertEqual(profile.rescaleParameters, RescaleParameters(intercept: -1024, slope: 1))
        XCTAssertEqual(profile.rescaleType, "HU")
        XCTAssertEqual(
            decoder.calculatePercentileWindow(lower: 0, upper: 1),
            WindowSettings(center: 0, width: 2048)
        )
        XCTAssertTrue(decoder.pixelsNotLoaded)
    }

    func testStoredModalityAndPercentileValuesUsePlanarRGBLayout() throws {
        let url = try makeTemporaryRGBDICOM(
            pixelBytes: Data([10, 20, 30, 40, 50, 60]),
            extraElements: [
                ds(.rescaleIntercept, ["1"]),
                ds(.rescaleSlope, ["2"])
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)

        XCTAssertEqual(decoder.storedPixelValue(at: 0, sample: 0), 10)
        XCTAssertEqual(decoder.storedPixelValue(at: 0, sample: 1), 30)
        XCTAssertEqual(decoder.storedPixelValue(at: 0, sample: 2), 50)
        XCTAssertEqual(decoder.storedPixelValue(at: 1, sample: 0), 20)
        XCTAssertEqual(decoder.storedPixelValue(at: 1, sample: 1), 40)
        XCTAssertEqual(decoder.storedPixelValue(at: 1, sample: 2), 60)
        XCTAssertEqual(decoder.modalityPixelValue(at: 0, sample: 1), 61)
        XCTAssertEqual(
            decoder.calculatePercentileWindow(lower: 0, upper: 1),
            WindowSettings(center: 31, width: 20)
        )
    }

    func testMultipleWindowsArePairedWithExplanations() throws {
        let url = try makeTemporaryDICOM(
            pixelValues: [0],
            extraElements: [
                ds(.windowCenter, ["40", "80"]),
                ds(.windowWidth, ["400", "2000"]),
                string(.windowCenterWidthExplanation, vr: .LO, ["Soft Tissue", "Lung"])
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let profile = decoder.displayTransformProfile

        XCTAssertEqual(decoder.windowSettingsV2, WindowSettings(center: 80, width: 2000))
        XCTAssertEqual(decoder.info(for: .windowCenter), "40\\80")
        XCTAssertEqual(profile.windows.count, 2)
        XCTAssertEqual(profile.windows[0].settings, WindowSettings(center: 40, width: 400))
        XCTAssertEqual(profile.windows[0].explanation, "Soft Tissue")
        XCTAssertEqual(profile.windows[1].settings, WindowSettings(center: 80, width: 2000))
        XCTAssertEqual(profile.windows[1].explanation, "Lung")
    }

    func testVOILUTSequenceAppliesDisplaySelection() throws {
        let url = try makeTemporaryDICOM(
            pixelValues: [0, 1, 2, 3],
            extraElements: [
                sequence(.voiLUTSequence, [
                    DicomDataSet(elements: [
                        us(.lutDescriptor, [4, 0, 8]),
                        string(.lutExplanation, vr: .LO, "VOI ramp"),
                        us(.lutData, [0, 64, 128, 255])
                    ])
                ])
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoder = try DCMDecoder(contentsOf: url)
        let profile = decoder.displayTransformProfile

        XCTAssertEqual(profile.voiLUTs.count, 1)
        XCTAssertEqual(profile.voiLUTs[0].explanation, "VOI ramp")
        XCTAssertEqual(profile.displayValue(forStoredPixelValue: 0, selection: .voiLUT(index: 0)), 0)
        XCTAssertEqual(profile.displayValue(forStoredPixelValue: 2, selection: .voiLUT(index: 0)), 128)
        XCTAssertEqual(profile.displayValue(forStoredPixelValue: 3, selection: .voiLUT(index: 0)), 255)
    }

    /// Issue #4388: a VOI LUT Sequence written as UN reaches the frame the 2D viewer shows.
    func test_voiLUTSequenceWrittenAsUN_reachesTheFrame() async throws {
        let table = sequence(.voiLUTSequence, [
            DicomDataSet(elements: [us(.lutDescriptor, [4, 0, 8]), us(.lutData, [0, 64, 128, 255])])
        ])
        for undefinedLength in [false, true] {
            let opaque = try DicomDataSet(elements: [table]).givingSequencesAsUN([table.tag], undefinedLength: undefinedLength)
            let url = try makeTemporaryDICOM(pixelValues: [0, 1, 2, 3], extraElements: opaque.elements)
            defer { try? FileManager.default.removeItem(at: url) }

            let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: Data(contentsOf: url)))
            let frame = try await session.frame(at: 0)
            await session.close()
            XCTAssertEqual(frame.metadata.voiLUTs.map(\.data), [[0, 64, 128, 255]], "undefined length: \(undefinedLength)")
            let decoder = try await DCMDecoder(contentsOf: url)
            XCTAssertEqual(decoder.displayTransformProfile.voiLUTs.map(\.data), [[0, 64, 128, 255]])
        }
    }

    func test_voiLUT_nonFiniteOrOutOfRangeModalityValue_yieldsNoResultInsteadOfTrapping() throws {
        let lut = DicomLookupTable(
            descriptor: try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 1, bitsPerEntry: 8)),
            explanation: nil, lutType: nil, data: [0, 64, 128, 255])
        for slope in [Double.infinity, -.infinity, .nan, 1e300] {
            let profile = DicomDisplayTransformProfile(
                rescaleParameters: RescaleParameters(intercept: 0, slope: slope), voiLUTs: [lut])
            XCTAssertNil(profile.displayValue(forStoredPixelValue: 2, selection: .voiLUT(index: 0)), "slope \(slope)")
        }
        let modality = DicomDisplayTransformProfile(modalityLUTs: [lut], voiLUTs: [lut])
        XCTAssertNil(modality.displayValue(forStoredPixelValue: 1e300, selection: .voiLUT(index: 0)))
        // The largest representable inputs clamp to the table ends instead of overflowing the index.
        XCTAssertEqual(lut.value(for: .min), 0)
        XCTAssertEqual(lut.value(for: .max), 255)
    }

    /// Issue #3651: `inf` and `1e400` parse as infinity, and an infinite width made the display value NaN.
    func test_nonFiniteWindow_yieldsNoResultInsteadOfTrapping() throws {
        for (center, width) in [(40, .infinity), (40, .nan), (.infinity, 400), (-.infinity, 400), (.nan, 400),
                                (.infinity, .infinity)] as [(Double, Double)] {
            let settings = WindowSettings(center: center, width: width)
            let stored = DicomDisplayTransformProfile(windows: [.init(settings: settings, explanation: nil, source: .dicom(index: 0))])
            XCTAssertNil(stored.displayValue(forStoredPixelValue: 100), "\(center)/\(width)")
            XCTAssertNil(DicomDisplayTransformProfile().displayValue(forStoredPixelValue: 100, selection: .customWindow(settings)))
        }
    }

    /// Issue #3651: the window is dropped like one of zero width, so the image is rendered with the next valid
    /// window of the object or, without one, with the percentile window.
    func test_nonFiniteWindowInTheObject_isIgnoredAndTheImageStillRenders() throws {
        func rendered(centers: [String], widths: [String]) throws -> (windows: [WindowSettings], pixels: Data) {
            // The writer refuses these values, so a finite one of the same length is replaced in the file.
            let unwritable = ["inf": "777", "nan": "888", "1e400": "99999"]
            let url = try makeTemporaryDICOM(pixelValues: [0, 100, 1024, 2048], extraElements: [
                ds(.windowCenter, centers.map { unwritable[$0] ?? $0 }), ds(.windowWidth, widths.map { unwritable[$0] ?? $0 })
            ])
            defer { try? FileManager.default.removeItem(at: url) }
            var file = try Data(contentsOf: url)
            for (text, placeholder) in unwritable where (centers + widths).contains(text) {
                file.replaceSubrange(try XCTUnwrap(file.range(of: Data(placeholder.utf8))), with: Data(text.utf8))
            }
            try file.write(to: url)
            let decoder = try DCMDecoder(contentsOf: url)
            XCTAssertEqual(decoder.dataSet.strings(for: .windowWidth), widths)
            return (decoder.displayTransformProfile.windows.map(\.settings), try DicomImagePreprocessor().render(decoder: decoder).rgbData)
        }
        let zeroWidth = try rendered(centers: ["40"], widths: ["0"])
        XCTAssertTrue(zeroWidth.windows.isEmpty)
        for (center, width) in [("40", "inf"), ("40", "1e400"), ("40", "nan"), ("inf", "400"), ("nan", "400")] {
            let result = try rendered(centers: [center], widths: [width])
            XCTAssertTrue(result.windows.isEmpty, "\(center)/\(width)")
            XCTAssertEqual(result.pixels, zeroWidth.pixels, "\(center)/\(width)")
        }
        let valid = try rendered(centers: ["1024"], widths: ["2048"])
        XCTAssertEqual(valid.windows, [WindowSettings(center: 1024, width: 2048)])
        let second = try rendered(centers: ["40", "1024"], widths: ["inf", "2048"])
        XCTAssertEqual(second.windows, valid.windows)
        XCTAssertEqual(second.pixels, valid.pixels)
    }

    func testMonochromeAndPresentationShapeInvertDisplayValue() throws {
        let monochromeURL = try makeTemporaryDICOM(
            pixelValues: [0, 50, 100],
            photometricInterpretation: "MONOCHROME1",
            extraElements: [
                ds(.windowCenter, ["50"]),
                ds(.windowWidth, ["100"]),
                string(.presentationLUTShape, vr: .CS, "IDENTITY")
            ]
        )
        defer { try? FileManager.default.removeItem(at: monochromeURL) }

        let monochromeProfile = try DCMDecoder(contentsOf: monochromeURL).displayTransformProfile
        XCTAssertTrue(monochromeProfile.isMonochrome1)
        XCTAssertTrue(monochromeProfile.isPresentationInverted)
        XCTAssertEqual(monochromeProfile.presentationLUTShape, .identity)
        XCTAssertEqual(monochromeProfile.displayValue(forStoredPixelValue: 0, selection: .window(index: 0)), 255)
        XCTAssertEqual(monochromeProfile.displayValue(forStoredPixelValue: 100, selection: .window(index: 0)), 0)

        let inverseURL = try makeTemporaryDICOM(
            pixelValues: [0, 100],
            extraElements: [
                ds(.windowCenter, ["50"]),
                ds(.windowWidth, ["100"]),
                string(.presentationLUTShape, vr: .CS, "INVERSE")
            ]
        )
        defer { try? FileManager.default.removeItem(at: inverseURL) }

        let inverseProfile = try DCMDecoder(contentsOf: inverseURL).displayTransformProfile
        XCTAssertEqual(inverseProfile.presentationLUTShape, .inverse)
        XCTAssertTrue(inverseProfile.isPresentationInverted)
        XCTAssertEqual(inverseProfile.displayValue(forStoredPixelValue: 0, selection: .window(index: 0)), 255)
    }

    /// Issue #4254: MONOCHROME1 with INVERSE, the pair the standard requires in an image, cancelled out. Under a
    /// presentation state only its shape inverts.
    func test_photometricAndShape_invertOnceInAnImageAndByTheShapeUnderAState() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 0, bitsPerEntry: 8))
        let ramp = DicomLookupTable(descriptor: descriptor, explanation: nil, lutType: nil, data: [0, 85, 170, 255])
        let window = DicomDisplaySelection.customWindow(WindowSettings(center: 2, width: 4))
        let shapes: [DicomPresentationLUTShape?] = [nil, .identity, .inverse]
        for photometric in ["MONOCHROME1", "MONOCHROME2"] {
            for shape in shapes {
                for state in [false, true] {
                    func dark(at stored: Double, table: DicomLookupTable?) -> UInt8? {
                        DicomDisplayTransformProfile(
                            presentationLUTShape: shape, photometricInterpretation: photometric,
                            presentationLUT: table, presentationStateApplied: state
                        ).displayValue(forStoredPixelValue: stored, selection: window)
                    }
                    let inverted = shape == .inverse || (photometric == "MONOCHROME1" && !state)
                    let name = "\(photometric), \(String(describing: shape)), state \(state)"
                    XCTAssertEqual(dark(at: 0, table: nil), inverted ? 255 : 0, name)
                    XCTAssertEqual(dark(at: 3, table: nil), inverted ? 0 : 255, name)
                    // A Presentation LUT Sequence takes the place of the shape.
                    XCTAssertEqual(dark(at: 0, table: ramp), photometric == "MONOCHROME1" && !state ? 255 : 0, name)
                }
            }
        }
    }

    /// Issue #4255: the rescale and the window of an Enhanced frame were not read, and one percentile window was
    /// taken over every frame of the object.
    func test_multiframe_rendersEachFrameWithItsOwnRescaleAndWindow() throws {
        func groups(intercept: String, center: String) -> [DicomDataElement] {
            [sequence(.pixelValueTransformationSequence, [DicomDataSet(elements: [
                ds(.rescaleIntercept, [intercept]), ds(.rescaleSlope, ["1"])
             ])]),
             sequence(.frameVOILUTSequence, [DicomDataSet(elements: [ds(.windowCenter, [center]), ds(.windowWidth, ["400"])])])]
        }
        let first = groups(intercept: "-1024", center: "40"), second = groups(intercept: "-200", center: "90")
        let ramp: [UInt8] = [0, 85, 170, 255]
        // -160, -27, 106 and 239 HU under the first rescale; -110, 23, 156 and 289 HU under the second.
        let firstValues: [UInt16] = [864, 997, 1130, 1263], secondValues: [UInt16] = [90, 223, 356, 489]
        func grays(_ values: [UInt16], _ extra: [DicomDataElement], frame: Int,
                   selection: DicomDisplaySelection? = nil) throws -> [UInt8] {
            let url = try makeTemporaryDICOM(pixelValues: values, frames: 2, extraElements: extra)
            defer { try? FileManager.default.removeItem(at: url) }
            let bitmap = try DicomImagePreprocessor().render(
                decoder: DCMDecoder(contentsOf: url), options: .init(frameIndex: frame, displaySelection: selection)
            )
            return stride(from: 0, to: bitmap.rgbData.count, by: 3).map { bitmap.rgbData[$0] }
        }

        let perFrame = [sequence(.perFrameFunctionalGroupsSequence, [DicomDataSet(elements: first), DicomDataSet(elements: second)])]
        XCTAssertEqual(try grays(firstValues + secondValues, perFrame, frame: 0), ramp)
        XCTAssertEqual(try grays(firstValues + secondValues, perFrame, frame: 1), ramp)
        let typed = DicomDisplaySelection.customWindow(WindowSettings(center: 40, width: 400))
        XCTAssertEqual(try grays(firstValues + secondValues, perFrame, frame: 0, selection: typed), ramp, "a window in HU")

        let shared = [sequence(.sharedFunctionalGroupsSequence, [DicomDataSet(elements: first)])]
        let topLevel = [ds(.rescaleIntercept, ["-1024"]), ds(.rescaleSlope, ["1"]),
                        ds(.windowCenter, ["40"]), ds(.windowWidth, ["400"])]
        for extra in [shared, topLevel] {
            for frame in 0...1 {
                XCTAssertEqual(try grays(firstValues + firstValues, extra, frame: frame), ramp)
            }
        }

        // Without a window, the range of the printed frame alone.
        for frame in 0...1 {
            XCTAssertEqual(try grays([0, 10, 20, 30, 1000, 1010, 1020, 1030], [], frame: frame), [0, 87, 175, 255])
        }
    }

    /// Issue #4255: the values are counted, not sorted, and the window stays the one of the sorted values.
    func test_automaticWindow_countedValuesGiveTheWindowOfTheSortedOnes() throws {
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 4, firstMappedValue: 0, bitsPerEntry: 16))
        let table = DicomLookupTable(descriptor: descriptor, explanation: nil, lutType: nil, data: [900, 20, 500, 20])
        let profiles: [DicomDisplayTransformProfile] = [
            .identity, .init(rescaleParameters: .init(intercept: -1024, slope: 1)),
            .init(rescaleParameters: .init(intercept: 7, slope: -0.5)), .init(modalityLUTs: [table])
        ]
        let samples: [[Int]] = [
            [5], [3, 3, 3], [0, 1, 2, 3], (0..<1_000).map { ($0 * 7_919) % 4_096 - 2_048 }, (0..<250).map { ($0 * $0) % 13 },
            [-32_768, 32_767, 0], [-2_000_000_000, 5, 2_000_000_000]
        ]
        for profile in profiles {
            for values in samples {
                let sorted = values.map { profile.modalityValue(forStoredPixelValue: Double($0)) }.sorted()
                let low = sorted[Int((Double(sorted.count - 1) * 0.01).rounded(.down))]
                let high = sorted[Int((Double(sorted.count - 1) * 0.99).rounded(.up))]
                XCTAssertEqual(DCMDecoder.percentileWindow(ofStoredValues: values, profile: profile),
                               WindowSettings(center: (low + high) / 2, width: max(high - low, 1)))
            }
        }
        XCTAssertNil(DCMDecoder.percentileWindow(ofStoredValues: [], profile: .identity))
    }

    private func makeTemporaryDICOM(
        pixelValues: [UInt16],
        frames: Int = 1,
        photometricInterpretation: String = "MONOCHROME2",
        extraElements: [DicomDataElement] = []
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("display_transform_\(UUID().uuidString).dcm")
        let dataSet = DicomDataSet(elements: [
            string(0x00080016, vr: .UI, DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID),
            string(.sopInstanceUID, vr: .UI, "1.2.826.0.1.3680043.10.222.\(Int.random(in: 1...999999))"),
            string(.modality, vr: .CS, "CT"),
            us(.samplesPerPixel, 1),
            string(.photometricInterpretation, vr: .CS, photometricInterpretation),
            us(.rows, 1),
            us(.columns, pixelValues.count / frames),
            us(.bitsAllocated, 16),
            us(.bitsStored, 16),
            us(.highBit, 15),
            us(.pixelRepresentation, 0),
            bytes(.pixelData, vr: .OW, Data(littleEndianBytes(values: pixelValues)))
        ] + (frames > 1 ? [string(.numberOfFrames, vr: .IS, "\(frames)")] : []) + extraElements)

        let data = try DicomDataSetWriter.part10Data(from: dataSet)
        try data.write(to: url)
        return url
    }

    private func makeTemporaryRGBDICOM(
        pixelBytes: Data,
        extraElements: [DicomDataElement] = []
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("display_transform_rgb_\(UUID().uuidString).dcm")
        let dataSet = DicomDataSet(elements: [
            string(0x00080016, vr: .UI, DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID),
            string(.sopInstanceUID, vr: .UI, "1.2.826.0.1.3680043.10.222.\(Int.random(in: 1...999999))"),
            string(.modality, vr: .CS, "OT"),
            us(.samplesPerPixel, 3),
            string(.photometricInterpretation, vr: .CS, "RGB"),
            us(.planarConfiguration, 1),
            us(.rows, 1),
            us(.columns, 2),
            us(.bitsAllocated, 8),
            us(.bitsStored, 8),
            us(.highBit, 7),
            us(.pixelRepresentation, 0),
            bytes(.pixelData, vr: .OB, pixelBytes)
        ] + extraElements)

        let data = try DicomDataSetWriter.part10Data(from: dataSet)
        try data.write(to: url)
        return url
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

    private func string(_ tag: DicomTag, vr: DicomVR, _ values: [String]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings(values))
    }

    private func string(_ tag: Int, vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }

    private func ds(_ tag: DicomTag, _ values: [String]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .DS, value: .strings(values))
    }

    private func us(_ tag: DicomTag, _ value: Int) -> DicomDataElement {
        us(tag, [value])
    }

    private func us(_ tag: DicomTag, _ values: [Int]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers(values.map(UInt.init)))
    }

    private func bytes(_ tag: DicomTag, vr: DicomVR, _ value: Data) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .bytes(value))
    }

    private func littleEndianBytes(values: [UInt16]) -> [UInt8] {
        values.flatMap { value in
            withUnsafeBytes(of: value.littleEndian) { Array($0) }
        }
    }
}
