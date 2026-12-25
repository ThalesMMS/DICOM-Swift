//
//  DicomInheritedIdentificationTests.swift
//  DicomCoreTests
//
//  Identification copied from another object fits the new one, and an identifier is never shortened.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import XCTest
@testable import DicomCore

final class DicomInheritedIdentificationTests: XCTestCase {
    func test_identifiers_areWholeOrEmpty() {
        let sixteen = "HSP-2026-0001234"
        XCTAssertEqual([sixteen, sixteen + "5", sixteen + " ", "A\\B", "", nil].map(DicomInheritedIdentification.shortIdentifier),
                       [sixteen, "", sixteen, "", "", ""])
        let sixtyFour = String(repeating: "7", count: 64)
        XCTAssertEqual([sixtyFour, sixtyFour + "8", " 12 "].map(DicomInheritedIdentification.longIdentifier),
                       [sixtyFour, "", " 12 "])
    }

    func test_description_isShortenedToAWholeCharacter() {
        let fits = String(repeating: "a", count: 64)
        XCTAssertEqual(DicomInheritedIdentification.description(fits), fits)
        XCTAssertEqual(DicomInheritedIdentification.description(fits + "b"), fits)
        // The accent of the last character is a scalar of its own.
        let accented = String(repeating: "a", count: 63) + "e\u{301}"
        XCTAssertEqual(DicomInheritedIdentification.description(accented), String(repeating: "a", count: 63))
        XCTAssertEqual(DicomInheritedIdentification.description(nil), "")
    }

    /// Component groups past 64 characters, more than five components and more than three groups.
    func test_personName_isShortenedToWhatItsAttributeHolds() {
        let long = String(repeating: "a", count: 70)
        let cases = [
            ("DOE^JANE", "DOE^JANE"), ("SILVA^\(long)", "SILVA^" + String(repeating: "a", count: 58)),
            ("\(long)=山田", String(repeating: "a", count: 63) + "=山田"),
            ("A^B^C^D^E^F^^G", "A^B^C^D^E F G"), ("A=B=C=D", "A=B=C"), ("A\\B", ""), ("A\u{1B}B", ""), ("", "")
        ]
        for (name, expected) in cases {
            XCTAssertEqual(DicomInheritedIdentification.personName(name), expected)
            let dataSet = DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings([expected]))
            ])
            var options = DicomPart10WriterOptions()
            options.validationPurpose = .instance
            XCTAssertNoThrow(try DicomDataSetWriter.part10Data(fromNewObject: dataSet, options: options), name)
        }
        XCTAssertEqual(DicomInheritedIdentification.personName(nil), "")
    }

    func test_datesAndTimes_ofTheOlderForm_areConverted() {
        XCTAssertEqual(["19980102", "1998.01.02", "1998-01-02", "1998.13.02", "1998.1.2", "unknown", ""]
            .map(DicomInheritedIdentification.date), ["19980102", "19980102", "19980102", "", "", "", ""])
        XCTAssertEqual(["102030.5", "1020", "10:20:30", "10:20:30.5", "10:20:30.12345678", "1:20:30", "25:00:00", nil]
            .map(DicomInheritedIdentification.time), ["102030.5", "1020", "102030", "102030.5", "102030", "", "", ""])
    }

    func test_type2AttributesOfASource_holdOnlyWhatFits() throws {
        func string(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        let source = try DCMDecoder(data: DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            string(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.88.11"), string(.sopInstanceUID, .UI, "2.25.4188.1"),
            string(.studyInstanceUID, .UI, "2.25.4188.2"), string(.seriesInstanceUID, .UI, "2.25.4188.3"),
            string(.modality, .CS, "SR"), string(.patientName, .PN, "A^B^C^D^E^F"), string(.patientID, .LO, "4188"),
            string(.accessionNumber, .SH, "HSP-2026-0001234567"), string(.studyID, .SH, "STUDY-2026-0001234567"),
            string(.studyDate, .DA, "1998.01.02"), string(.studyTime, .TM, "10:20:30")
        ]), options: DicomPart10WriterOptions(
            mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.88.11", mediaStorageSOPInstanceUID: "2.25.4188.1"
        )))

        let attributes = DicomMediaAttachmentType2Attributes(from: source, manufacturer: "Test")
        XCTAssertEqual(attributes.patientName, "A^B^C^D^E F")
        XCTAssertEqual(attributes.patientID, "4188")
        XCTAssertEqual([attributes.accessionNumber, attributes.studyID], ["", ""])
        XCTAssertEqual([attributes.studyDate, attributes.studyTime], ["19980102", "102030"])
        let document = DicomEncapsulatedDocumentBuildOptions.preservingClinicalContext(from: source)
        XCTAssertEqual(document.patientName, "A^B^C^D^E F")
        XCTAssertNil(document.accessionNumber)
        XCTAssertNil(document.studyID)
        XCTAssertEqual(document.studyDate, "19980102")
        let capture = DicomSecondaryCaptureBuildOptions.preservingClinicalContext(from: source)
        XCTAssertEqual(capture.patientName, "A^B^C^D^E F")
        XCTAssertNil(capture.studyID)
        XCTAssertEqual(capture.studyDate, "19980102")
    }
}
