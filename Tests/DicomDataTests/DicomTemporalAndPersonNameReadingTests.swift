//
//  DicomTemporalAndPersonNameReadingTests.swift
//  DicomDataTests
//
//  Reads the retired ACR-NEMA date and time forms, DT at reduced precision and a Person Name with its
//  three component groups, and keeps the written forms strict (issue #3391).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomData

final class DicomTemporalAndPersonNameReadingTests: XCTestCase {
    func test_acrNemaDate_isReadAndHeldInTheCurrentForm() throws {
        let date = try XCTUnwrap(DicomDate("1990.01.31"))
        XCTAssertEqual([date.year, date.month, date.day], [1990, 1, 31])
        XCTAssertEqual(date.rawValue, "19900131")
        XCTAssertEqual(date, DicomDate("19900131"))
        for malformed in ["1990.1.31", "1990-01-31", "1990.01.3", "19.900.131", "1990.13.01"] {
            XCTAssertNil(DicomDate(malformed), malformed)
        }
    }

    func test_acrNemaTime_isReadAndHeldInTheCurrentForm() throws {
        let time = try XCTUnwrap(DicomTime("12:30:00"))
        XCTAssertEqual(time.hour, 12)
        XCTAssertEqual(time.minute, 30)
        XCTAssertEqual(time.second, 0)
        XCTAssertEqual(time.rawValue, "123000")
        XCTAssertEqual(DicomTime("12:30")?.rawValue, "1230")
        let fractional = try XCTUnwrap(DicomTime("12:30:05.250"))
        XCTAssertEqual(fractional.rawValue, "123005.250")
        XCTAssertEqual(fractional.fractionalSeconds ?? .nan, 0.25, accuracy: 1e-9)
        for malformed in ["12:3", "1:30:00", "12:30:", "123:000", "12:30:00:00", "25:00:00"] {
            XCTAssertNil(DicomTime(malformed), malformed)
        }
    }

    func test_dateTimeAtReducedPrecision_isReadWithTheComponentsPresent() throws {
        let year = try XCTUnwrap(DicomDateTime("1990"))
        XCTAssertEqual(year.year, 1990)
        XCTAssertNil(year.month)
        XCTAssertNil(year.date)
        XCTAssertNil(year.time)

        let month = try XCTUnwrap(DicomDateTime("199001+0100"))
        XCTAssertEqual(month.month, 1)
        XCTAssertNil(month.date)
        XCTAssertEqual(month.timeZoneOffsetMinutes, 60)

        let day = try XCTUnwrap(DicomDateTime("19900131"))
        XCTAssertEqual(day.date, DicomDate("19900131"))
        XCTAssertNil(day.time)

        let hour = try XCTUnwrap(DicomDateTime("1990013112"))
        XCTAssertEqual(hour.time?.hour, 12)
        XCTAssertNil(hour.time?.minute)

        let full = try XCTUnwrap(DicomDateTime("19900131123000.5-0300"))
        XCTAssertEqual(full.year, 1990)
        XCTAssertEqual(full.month, 1)
        XCTAssertEqual(full.date?.day, 31)
        XCTAssertEqual(full.time?.second, 0)
        XCTAssertEqual(full.timeZoneOffsetMinutes, -180)

        for malformed in ["199", "19901", "199013", "1990013", "1990.01.31", "1990013112:30:00"] {
            XCTAssertNil(DicomDateTime(malformed), malformed)
        }
    }

    func test_personNameWithThreeGroups_separatesAlphabeticIdeographicAndPhonetic() throws {
        let name = try XCTUnwrap(DicomPersonName("Yamada^Tarou=山田^太郎=やまだ^たろう"))
        XCTAssertEqual(name.alphabetic, "Yamada^Tarou")
        XCTAssertEqual(name.ideographic, "山田^太郎")
        XCTAssertEqual(name.phonetic, "やまだ^たろう")
        XCTAssertEqual(name.familyName, "Yamada")
        XCTAssertEqual(name.givenName, "Tarou")

        let withoutAlphabetic = try XCTUnwrap(DicomPersonName("=山田^太郎=やまだ^たろう"))
        XCTAssertEqual(withoutAlphabetic.alphabetic, "")
        XCTAssertEqual(withoutAlphabetic.ideographic, "山田^太郎")
        XCTAssertEqual(withoutAlphabetic.phonetic, "やまだ^たろう")
        XCTAssertNil(withoutAlphabetic.familyName)
    }

    func test_parsedDataSet_readsTheToleratedFormsThroughTheTypedAccessors() throws {
        let source = DicomDataSet(elements: [
            .init(tag: DicomTag.specificCharacterSet.rawValue, vr: .CS, value: .strings(["ISO_IR 192"])),
            .init(tag: DicomTag.studyDate.rawValue, vr: .DA, value: .strings(["1990.01.31"])),
            .init(tag: DicomTag.studyTime.rawValue, vr: .TM, value: .strings(["12:30:00"])),
            .init(tag: 0x0008_002A, vr: .DT, value: .strings(["199001"])),
            .init(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["Yamada^Tarou=山田^太郎=やまだ^たろう"]))
        ])
        let parsed = try DicomDataSetParser.dataSet(from: DicomDataSetWriter.dataSetData(from: source))

        XCTAssertEqual(parsed.date(for: .studyDate)?.rawValue, "19900131")
        XCTAssertEqual(parsed.time(for: .studyTime)?.rawValue, "123000")
        XCTAssertEqual(parsed.dateTime(for: 0x0008_002A)?.month, 1)
        XCTAssertEqual(parsed.personName(for: .patientName)?.ideographic, "山田^太郎")
        // The element keeps what the file holds; only the typed reading interprets it.
        XCTAssertEqual(parsed.string(for: DicomTag.studyDate.rawValue), "1990.01.31")
    }

    func test_validatedWrite_stillRefusesTheAcrNemaForms() {
        XCTAssertFalse(DicomTemporalValueValidator.valid("1990.01.31", vr: .DA, query: false))
        XCTAssertFalse(DicomTemporalValueValidator.valid("12:30:00", vr: .TM, query: false))
        XCTAssertTrue(DicomTemporalValueValidator.valid("199001", vr: .DT, query: false))
        for (tag, vr, value) in [(DicomTag.studyDate.rawValue, DicomVR.DA, "1990.01.31"),
                                 (DicomTag.studyTime.rawValue, .TM, "12:30:00")] {
            let source = DicomDataSet(elements: [.init(tag: tag, vr: vr, value: .strings([value]))])
            XCTAssertThrowsError(try DicomDataSetWriter.dataSetData(from: source, purpose: .instance), value)
        }
    }
}
