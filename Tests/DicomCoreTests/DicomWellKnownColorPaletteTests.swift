//
//  DicomWellKnownColorPaletteTests.swift
//  DicomCoreTests
//
//  Issue #3403: the well-known color palettes of PS3.6 annex B, and objects that name one by UID
//  without carrying its tables.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore

/// Issue #3403: the well-known color palettes of PS3.6 annex B, and objects that name one by UID without carrying
/// its tables.
final class DicomWellKnownColorPaletteTests: XCTestCase {
    func test_everyPalette_has256EightBitEntriesFromZero() {
        XCTAssertEqual(DicomWellKnownColorPalette.allCases.map(\.uid), (1...8).map { "1.2.840.10008.1.5.\($0)" })
        for palette in DicomWellKnownColorPalette.allCases {
            let table = palette.lookupTable
            XCTAssertEqual([table.red.count, table.green.count, table.blue.count], [256, 256, 256], palette.name)
            XCTAssertEqual(table.redDescriptor.entryCount, 256)
            XCTAssertEqual(table.redDescriptor.firstMappedValue, 0)
            XCTAssertEqual(table.redDescriptor.bitsPerEntry, 8)
            XCTAssertEqual(table.greenDescriptor, table.redDescriptor)
            XCTAssertEqual(table.blueDescriptor, table.redDescriptor)
        }
    }

    /// Entries of PS3.6 tables B.1.1.2-2 to B.1.8.2-1.
    func test_palettes_holdTheEntriesOfTheStandard() {
        func entry(_ palette: DicomWellKnownColorPalette, _ index: Int) -> [UInt8] {
            let table = palette.lookupTable
            return [table.red[index], table.green[index], table.blue[index]]
        }
        XCTAssertEqual(entry(.hotIron, 0), [0, 0, 0])
        XCTAssertEqual(entry(.hotIron, 64), [128, 0, 0])
        XCTAssertEqual(entry(.hotIron, 128), [255, 0, 0])
        XCTAssertEqual(entry(.hotIron, 192), [255, 128, 4])
        XCTAssertEqual(entry(.hotIron, 255), [255, 255, 255])
        XCTAssertEqual(entry(.pet, 0), [0, 0, 0])
        XCTAssertEqual(entry(.pet, 63), [0, 128, 125])
        XCTAssertEqual(entry(.pet, 128), [128, 0, 255])
        XCTAssertEqual(entry(.pet, 192), [255, 128, 0])
        XCTAssertEqual(entry(.pet, 255), [255, 255, 255])
        XCTAssertEqual(entry(.hotMetalBlue, 0), [0, 0, 0])
        XCTAssertEqual(entry(.hotMetalBlue, 85), [0, 0, 167])
        XCTAssertEqual(entry(.hotMetalBlue, 170), [255, 96, 0])
        XCTAssertEqual(entry(.hotMetalBlue, 255), [255, 255, 255])
        XCTAssertEqual(entry(.pet20Step, 0), [0, 0, 0])
        XCTAssertEqual(entry(.pet20Step, 13), [96, 0, 80])
        XCTAssertEqual(entry(.pet20Step, 102), [48, 96, 48])
        XCTAssertEqual(entry(.pet20Step, 230), [255, 0, 0])
        XCTAssertEqual(entry(.pet20Step, 243), [255, 255, 255])
        XCTAssertEqual(entry(.pet20Step, 255), [255, 255, 255])
        XCTAssertEqual(entry(.spring, 0), [255, 0, 255])
        XCTAssertEqual(entry(.spring, 128), [255, 128, 127])
        XCTAssertEqual(entry(.spring, 255), [255, 255, 0])
        XCTAssertEqual(entry(.summer, 0), [0, 255, 0])
        XCTAssertEqual(entry(.summer, 127), [0, 192, 0])
        XCTAssertEqual(entry(.summer, 128), [0, 191, 2])
        XCTAssertEqual(entry(.summer, 255), [0, 128, 254])
        XCTAssertEqual(entry(.fall, 0), [255, 255, 0])
        XCTAssertEqual(entry(.fall, 128), [255, 127, 0])
        XCTAssertEqual(entry(.fall, 255), [255, 0, 0])
        XCTAssertEqual(entry(.winter, 0), [0, 0, 255])
        XCTAssertEqual(entry(.winter, 127), [0, 127, 192])
        XCTAssertEqual(entry(.winter, 128), [1, 128, 191])
        XCTAssertEqual(entry(.winter, 255), [127, 255, 128])
    }

    func test_uidLookup_ignoresPaddingAndRejectsOtherUIDs() {
        XCTAssertEqual(DicomWellKnownColorPalette(uid: "1.2.840.10008.1.5.1"), .hotIron)
        XCTAssertEqual(DicomWellKnownColorPalette(uid: "1.2.840.10008.1.5.8\0"), .winter)
        XCTAssertEqual(DicomWellKnownColorPalette(uid: " 1.2.840.10008.1.5.2 "), .pet)
        XCTAssertNil(DicomWellKnownColorPalette(uid: "1.2.840.10008.1.5.9"))
        XCTAssertNil(DicomWellKnownColorPalette(uid: ""))
        XCTAssertEqual(DicomWellKnownColorPalette.hotMetalBlue.contentLabel, "HOT_METAL_BLUE")
        XCTAssertEqual(DicomWellKnownColorPalette.pet20Step.name, "PET 20 Step")
    }

    /// A PALETTE COLOR image that names Hot Iron by UID and carries no tables is shown through Hot Iron.
    func test_paletteColorImageWithOnlyTheUID_isShownThroughTheWellKnownPalette() throws {
        var dataSet = paletteImage(pixels: [0, 128, 255])
        dataSet.set(element(0x0028_1199, .UI, .strings([DicomWellKnownColorPalette.hotIron.uid])))
        let decoder = try DCMDecoder(data: try part10(dataSet))

        XCTAssertEqual(decoder.nativeColorMetadata.paletteColorLookupTable, DicomWellKnownColorPalette.hotIron.lookupTable)
        XCTAssertEqual(try decoder.displayRGBPixelBuffer().rgbData, Data([0, 0, 0, 255, 0, 0, 255, 255, 255]))
    }

    func test_paletteColorImageWithoutTablesOrAKnownUID_hasNoPalette() throws {
        var dataSet = paletteImage(pixels: [0, 128, 255])
        dataSet.set(element(0x0028_1199, .UI, .strings(["2.25.3403"])))
        let decoder = try DCMDecoder(data: try part10(dataSet))

        XCTAssertNil(decoder.nativeColorMetadata.paletteColorLookupTable)
        XCTAssertThrowsError(try decoder.displayRGBPixelBuffer())
    }

    /// A Pseudo-Color presentation state that names PET by UID and carries no tables resolves to PET.
    func test_pseudoColorStateWithOnlyTheUID_resolvesTheWellKnownPalette() throws {
        let references = try [DicomPresentationReferencedSeries(seriesInstanceUID: "2.25.340301", images: [
            DicomPresentationReferencedImage(referencedSOPClassUID: "1.2.840.10008.5.1.4.1.1.2",
                                             referencedSOPInstanceUID: "2.25.340302")
        ])]
        let descriptor = try XCTUnwrap(DicomLUTDescriptor(storedEntryCount: 3, firstMappedValue: 0, bitsPerEntry: 8))
        let own = DicomPaletteColorLookupTable(redDescriptor: descriptor, greenDescriptor: descriptor,
            blueDescriptor: descriptor, red: [0, 128, 255], green: [255, 64, 0], blue: [10, 20, 30])
        var dataSet = try DicomGrayscalePresentationStateBuilder.dataSet(
            referencedSeries: references, graphicAnnotations: [],
            options: DicomPresentationStateBuildOptions(kind: .pseudoColor, paletteColorLookupTable: own))
        dataSet.set(element(0x0028_1199, .UI, .strings([DicomWellKnownColorPalette.pet.uid])))

        let withTables = try XCTUnwrap(try DCMDecoder(data: try DicomDataSetWriter.part10Data(from: dataSet))
            .grayscalePresentationState)
        XCTAssertEqual(withTables.paletteColorLookupTable, own, "the object's own tables come first")

        for tag in [DicomTag.redPaletteDescriptor, .greenPaletteDescriptor, .bluePaletteDescriptor,
                    .redPalette, .greenPalette, .bluePalette] {
            dataSet.remove(tag)
        }
        let byUID = try XCTUnwrap(try DCMDecoder(data: try DicomDataSetWriter.part10Data(from: dataSet))
            .grayscalePresentationState)
        XCTAssertEqual(byUID.kind, .pseudoColor)
        XCTAssertEqual(byUID.paletteColorLookupTable, DicomWellKnownColorPalette.pet.lookupTable)
        XCTAssertFalse(byUID.diagnostics.contains { $0.code == "invalid-pseudo-color-palette" })
    }

    private func paletteImage(pixels: [UInt8]) -> DicomDataSet {
        DicomDataSet(elements: [
            element(DicomTag.sopClassUID.rawValue, .UI,
                    .strings([DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID])),
            element(DicomTag.sopInstanceUID.rawValue, .UI, .strings(["2.25.340300"])),
            element(DicomTag.rows.rawValue, .US, .unsignedIntegers([1])),
            element(DicomTag.columns.rawValue, .US, .unsignedIntegers([UInt(pixels.count)])),
            element(DicomTag.samplesPerPixel.rawValue, .US, .unsignedIntegers([1])),
            element(DicomTag.photometricInterpretation.rawValue, .CS, .strings(["PALETTE COLOR"])),
            element(DicomTag.bitsAllocated.rawValue, .US, .unsignedIntegers([8])),
            element(DicomTag.bitsStored.rawValue, .US, .unsignedIntegers([8])),
            element(DicomTag.highBit.rawValue, .US, .unsignedIntegers([7])),
            element(DicomTag.pixelRepresentation.rawValue, .US, .unsignedIntegers([0])),
            element(DicomTag.pixelData.rawValue, .OB, .bytes(Data(pixels + (pixels.count.isMultiple(of: 2) ? [] : [0]))))
        ])
    }

    private func part10(_ dataSet: DicomDataSet) throws -> Data {
        try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                mediaStorageSOPInstanceUID: "2.25.340300"
            )
        )
    }

    private func element(_ tag: Int, _ vr: DicomVR, _ value: DicomDataValue) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: value)
    }
}
