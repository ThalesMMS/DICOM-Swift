//
//  DicomLocalDateTimeTests.swift
//  DicomCoreTests
//
//  The creation date and time of a new object are local time, and those of its source are kept.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import XCTest
@testable import DicomCore

final class DicomLocalDateTimeTests: XCTestCase {
    func test_values_nearMidnightUTC_areOfTheTimeZoneAndNotOfUTC() throws {
        let brasilia = try XCTUnwrap(TimeZone(secondsFromGMT: -3 * 3_600))
        let tokyo = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3_600))
        // 2026-03-05 00:30:15 UTC.
        let instant = Date(timeIntervalSince1970: 1_772_670_615)

        let west = DicomLocalDateTime.values(of: instant, in: brasilia)
        XCTAssertEqual(west.date, "20260304")
        XCTAssertEqual(west.time, "213015")
        let east = DicomLocalDateTime.values(of: instant, in: tokyo)
        XCTAssertEqual(east.date, "20260305")
        XCTAssertEqual(east.time, "093015")
    }

    func test_objectsWithoutACreationDate_stateTheLocalOne() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        let brasilia = try XCTUnwrap(TimeZone(secondsFromGMT: -3 * 3_600))
        NSTimeZone.default = brasilia

        func assertLocalCreation(
            _ name: String, date: DicomTag, time: DicomTag, _ make: () throws -> DicomDataSet, line: UInt = #line
        ) throws {
            let before = DicomLocalDateTime.values(of: Date(), in: brasilia)
            let dataSet = try make()
            let after = DicomLocalDateTime.values(of: Date(), in: brasilia)
            let stated = try XCTUnwrap(dataSet.string(for: date), name) + XCTUnwrap(dataSet.string(for: time), name)
            XCTAssertTrue((before.date + before.time ... after.date + after.time).contains(stated), "\(name): \(stated)", line: line)
            XCTAssertEqual(dataSet.string(for: .studyDate), "20260304", name, line: line)
            XCTAssertEqual(dataSet.string(for: .studyTime), "101500", name, line: line)
            XCTAssertNil(dataSet[0x0008_0201], "\(name): an offset would move Study Date and Time", line: line)
        }

        var presentation = DicomPresentationStateBuildOptions()
        presentation.studyDate = "20260304"
        presentation.studyTime = "101500"
        try assertLocalCreation("presentation state", date: .presentationCreationDate, time: .presentationCreationTime) {
            try DicomGrayscalePresentationStateBuilder.dataSet(
                referencedSeries: [], graphicAnnotations: [], options: presentation)
        }
        var document = DicomEncapsulatedDocumentBuildOptions(studyDate: "20260304", studyTime: "101500")
        let pdf = Data("%PDF-1.4\n".utf8)
        try assertLocalCreation("PDF", date: .contentDate, time: .contentTime) {
            try DicomEncapsulatedDocumentBuilder.dataSet(documentData: pdf, options: document)
        }
        let pixels = try DicomSecondaryCapturePixelData(
            data: Data([0]), columns: 1, rows: 1, samplesPerPixel: 1, photometricInterpretation: "MONOCHROME2",
            bitsAllocated: 8, bitsStored: 8, highBit: 7)
        try assertLocalCreation("secondary capture", date: .contentDate, time: .contentTime) {
            DicomSecondaryCaptureBuilder.dataSet(
                pixelData: pixels, options: .init(studyDate: "20260304", studyTime: "101500"))
        }

        presentation.presentationCreationDate = "20260102"
        presentation.presentationCreationTime = "030405"
        let explicitState = try DicomGrayscalePresentationStateBuilder.dataSet(
            referencedSeries: [], graphicAnnotations: [], options: presentation)
        XCTAssertEqual(explicitState.string(for: .presentationCreationDate), "20260102")
        XCTAssertEqual(explicitState.string(for: .presentationCreationTime), "030405")
        document.contentDate = "20260102"
        document.contentTime = "030405"
        let explicitDocument = try DicomEncapsulatedDocumentBuilder.dataSet(documentData: pdf, options: document)
        XCTAssertEqual(explicitDocument.string(for: .contentDate), "20260102")
        XCTAssertEqual(explicitDocument.string(for: .contentTime), "030405")
    }
}
