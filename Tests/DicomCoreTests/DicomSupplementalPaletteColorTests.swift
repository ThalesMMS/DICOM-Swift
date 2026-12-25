//
//  DicomSupplementalPaletteColorTests.swift
//  DicomCoreTests
//
//  Issue #3427: a MONOCHROME2 image with Pixel Presentation COLOR or MIXED shows the stored values
//  from its supplemental palette's first mapped value up in the palette's colours, and the values
//  below it in the gray of its own window.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import XCTest
@testable import DicomCore

/// Issue #3427: a MONOCHROME2 image with Pixel Presentation COLOR or MIXED shows the stored values from its
/// supplemental palette's first mapped value up in the palette's colours, and the values below it in the gray of
/// its own window.
final class DicomSupplementalPaletteColorTests: XCTestCase {
    func test_mixedFrame_takesThePaletteFromTheFirstMappedValueAndTheWindowGrayBelowIt() throws {
        let decoder = try DCMDecoder(data: try part10(image(
            pixels: [0, 100, 199, 200, 201, 250], pixelPresentation: "MIXED", window: (center: 100, width: 201)
        )))
        let frame = try DicomDecodedFrameReader(decoder: decoder).frame(at: 0)

        XCTAssertNotNil(decoder.supplementalPaletteColorLookupTable)
        XCTAssertEqual(try decoder.displayRGB8(decodedFrame: frame), Data([
            0, 0, 0,        // 0: bottom of the window
            128, 128, 128,  // 100: the window's centre
            254, 254, 254,  // 199: last grayscale value
            255, 0, 0,      // 200: first palette entry
            0, 255, 0,      // 201: second palette entry
            0, 255, 0       // 250: past the table, its last entry
        ]))
    }

    /// Issue #4257: the film showed the stored values of such an image as grays.
    func test_preprocessor_keepsThePaletteAndAppliesTheSelectedWindowToTheGrayPart() throws {
        let decoder = try DCMDecoder(data: try part10(image(
            pixels: [0, 100, 199, 200, 201, 250], pixelPresentation: "MIXED", window: (center: 100, width: 201)
        )))
        let palette: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 255, 0]

        let own = try DicomImagePreprocessor().render(decoder: decoder)
        XCTAssertEqual(own.rgbData, Data([0, 0, 0, 128, 128, 128, 254, 254, 254] + palette))
        let narrow = DicomImagePreprocessOptions(displaySelection: .customWindow(WindowSettings(center: 50, width: 11)))
        let selected = try DicomImagePreprocessor().render(decoder: decoder, options: narrow)
        XCTAssertEqual(selected.rgbData, Data([0, 0, 0, 255, 255, 255, 255, 255, 255] + palette))

        let monochrome = try DCMDecoder(data: try part10(image(pixels: [0, 200], pixelPresentation: "MONOCHROME", window: (center: 100, width: 201))))
        XCTAssertEqual(try DicomImagePreprocessor().render(decoder: monochrome).rgbData, Data([0, 0, 0, 255, 255, 255]))
    }

    func test_preprocessor_rendersAPaletteColorImageThroughItsPalette() throws {
        let decoder = try DCMDecoder(data: try part10(image(
            pixels: [0, 200, 201, 250], pixelPresentation: "COLOR", window: nil, photometric: "PALETTE COLOR"
        )))
        let expected = Data([255, 0, 0, 255, 0, 0, 0, 255, 0, 0, 255, 0])
        XCTAssertEqual(try DicomImagePreprocessor().render(decoder: decoder).rgbData, expected)
        // The indices have no order, so a window has nothing to act on.
        let window = DicomImagePreprocessOptions(displaySelection: .customWindow(WindowSettings(center: 50, width: 11)))
        XCTAssertEqual(try DicomImagePreprocessor().render(decoder: decoder, options: window).rgbData, expected)
    }

    func test_colorFrameWithoutAWindow_showsTheGrayOfTheStoredRange() throws {
        let decoder = try DCMDecoder(data: try part10(image(pixels: [0, 51, 200, 201], pixelPresentation: "COLOR", window: nil)))
        let frame = try DicomDecodedFrameReader(decoder: decoder).frame(at: 0)

        XCTAssertEqual(try decoder.displayRGB8(decodedFrame: frame), Data([
            0, 0, 0, 51, 51, 51, 255, 0, 0, 0, 255, 0
        ]))
    }

    func test_monochromePixelPresentation_declaresNoSupplementalPalette() throws {
        let dataSet = image(pixels: [0, 200], pixelPresentation: "MONOCHROME", window: nil)
        let decoder = try DCMDecoder(data: try part10(dataSet))
        let frame = try DicomDecodedFrameReader(decoder: decoder).frame(at: 0)

        XCTAssertFalse(DicomSupplementalPaletteColor.isDeclared(in: dataSet))
        XCTAssertNil(decoder.supplementalPaletteColorLookupTable)
        XCTAssertThrowsError(try decoder.displayRGB8(decodedFrame: frame))
    }

    /// Issue #3433: in a MIXED object each frame says in its frame type functional group whether it is COLOR or
    /// MONOCHROME; a MONOCHROME frame is not shown through the palette, and a frame without one follows the object.
    func test_mixedObject_frameDeclaredMonochromeInItsFunctionalGroup_isNotShownThroughThePalette() throws {
        func frameType(_ presentation: String) -> DicomSequenceItem {
            // MR Image Frame Type Sequence (0018,9226) with the frame's Pixel Presentation.
            DicomSequenceItem(dataSet: DicomDataSet(elements: [element(0x0018_9226, .SQ, .sequence([
                DicomSequenceItem(dataSet: DicomDataSet(elements: [element(0x0008_9205, .CS, .strings([presentation]))]))
            ]))]))
        }
        let dataSet = image(pixels: [0, 200, 0, 200], pixelPresentation: "MIXED", window: nil, frames: 2, additional: [
            element(0x5200_9230, .SQ, .sequence([frameType("COLOR"), frameType("MONOCHROME")]))
        ])
        let decoder = try DCMDecoder(data: try part10(dataSet))
        let reader = DicomDecodedFrameReader(decoder: decoder)

        XCTAssertTrue(DicomSupplementalPaletteColor.isDeclared(in: dataSet))
        XCTAssertTrue(DicomSupplementalPaletteColor.isDeclared(in: dataSet, frameIndex: 0))
        XCTAssertFalse(DicomSupplementalPaletteColor.isDeclared(in: dataSet, frameIndex: 1))
        XCTAssertEqual(try decoder.displayRGB8(decodedFrame: try reader.frame(at: 0)), Data([0, 0, 0, 255, 0, 0]))
        XCTAssertThrowsError(try decoder.displayRGB8(decodedFrame: try reader.frame(at: 1)))

        let shared = image(pixels: [0, 200], pixelPresentation: "MIXED", window: nil, additional: [
            element(0x5200_9229, .SQ, .sequence([frameType("MONOCHROME")]))
        ])
        XCTAssertFalse(DicomSupplementalPaletteColor.isDeclared(in: shared, frameIndex: 0))
        XCTAssertTrue(DicomSupplementalPaletteColor.isDeclared(
            in: image(pixels: [0, 200], pixelPresentation: "MIXED", window: nil), frameIndex: 0
        ))
    }

    /// Rows of 8-bit MONOCHROME2 samples, one per frame, with a two-entry palette (red, green) mapped from stored
    /// value 200.
    private func image(
        pixels: [UInt8], pixelPresentation: String, window: (center: Double, width: Double)?, frames: Int = 1,
        photometric: String = "MONOCHROME2", additional: [DicomDataElement] = []
    ) -> DicomDataSet {
        let descriptor = DicomDataValue.unsignedIntegers([2, 200, 16])
        var elements = [
            element(DicomTag.sopClassUID.rawValue, .UI,
                    .strings([DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID])),
            element(DicomTag.sopInstanceUID.rawValue, .UI, .strings(["2.25.342700"])),
            element(0x0008_9205, .CS, .strings([pixelPresentation])),
            element(DicomTag.rows.rawValue, .US, .unsignedIntegers([1])),
            element(DicomTag.columns.rawValue, .US, .unsignedIntegers([UInt(pixels.count / frames)])),
            element(DicomTag.samplesPerPixel.rawValue, .US, .unsignedIntegers([1])),
            element(DicomTag.photometricInterpretation.rawValue, .CS, .strings([photometric])),
            element(DicomTag.bitsAllocated.rawValue, .US, .unsignedIntegers([8])),
            element(DicomTag.bitsStored.rawValue, .US, .unsignedIntegers([8])),
            element(DicomTag.highBit.rawValue, .US, .unsignedIntegers([7])),
            element(DicomTag.pixelRepresentation.rawValue, .US, .unsignedIntegers([0])),
            element(0x0028_1101, .US, descriptor),
            element(0x0028_1102, .US, descriptor),
            element(0x0028_1103, .US, descriptor),
            element(0x0028_1201, .OW, .bytes(Data([0x00, 0xFF, 0x00, 0x00]))),
            element(0x0028_1202, .OW, .bytes(Data([0x00, 0x00, 0x00, 0xFF]))),
            element(0x0028_1203, .OW, .bytes(Data([0x00, 0x00, 0x00, 0x00]))),
            element(DicomTag.pixelData.rawValue, .OB, .bytes(Data(pixels + (pixels.count.isMultiple(of: 2) ? [] : [0]))))
        ]
        if let window {
            elements.append(element(DicomTag.windowCenter.rawValue, .DS, .strings([String(window.center)])))
            elements.append(element(DicomTag.windowWidth.rawValue, .DS, .strings([String(window.width)])))
        }
        if frames > 1 { elements.append(element(DicomTag.numberOfFrames.rawValue, .IS, .strings([String(frames)]))) }
        return DicomDataSet(elements: elements + additional)
    }

    private func part10(_ dataSet: DicomDataSet) throws -> Data {
        try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.342700"
            )
        )
    }

    private func element(_ tag: Int, _ vr: DicomVR, _ value: DicomDataValue) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: value)
    }
}
