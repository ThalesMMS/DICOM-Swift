//
//  DicomWebSearchParametersTests.swift
//  DicomWebClientTests
//
//  Checks person-name and UID lists, reserved query characters, and UTF-8 percent encoding.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomData
import Foundation
import XCTest
@testable import DicomWebClient

final class DicomWebSearchParametersTests: XCTestCase {
    func test_queryRoundTrip_preservesPNUIDListsAndReservedCharacters() throws {
        let parameters = DicomWebSearchParameters(level: .instance, studyInstanceUID: "1.2", seriesInstanceUID: "1.3",
            matches: [.init("PatientName", vr: .PN, values: ["José^A=B&C,#[]+"]),
                      .init("SOPInstanceUID", vr: .UI, values: ["1.4", "1.5"])],
            fuzzyMatching: true, includeFields: ["PatientID", "0020000D"], limit: 20, offset: 40)
        let url = try parameters.url(relativeTo: URL(string: "https://archive.example/dicom-web")!)
        XCTAssertEqual(url.path, "/dicom-web/studies/1.2/series/1.3/instances")
        XCTAssertTrue(url.absoluteString.contains("%2C"))
        XCTAssertTrue(url.absoluteString.contains("%26"))
        let parsed = try DicomWebSearchParameters.parse(queryItems: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!,
            level: .instance, studyInstanceUID: "1.2", seriesInstanceUID: "1.3",
            vrForAttribute: { $0 == "PatientName" ? .PN : .UI })
        XCTAssertEqual(parsed, parameters)
    }
    /// Issue #2888: non-ASCII values are percent-encoded as UTF-8 bytes; "*" stays a literal wildcard, a "," inside
    /// a value is encoded and UID lists keep working.
    func test_nonASCIIValues_encodeAsUTF8PercentBytes() throws {
        let parameters = DicomWebSearchParameters(level: .study,
            matches: [.init("PatientName", vr: .PN, values: ["José*"]),
                      .init("StudyDescription", vr: .LO, values: ["Crânio, ção"]),
                      .init("StudyInstanceUID", vr: .UI, values: ["1.2", "1.3"])])
        let url = try parameters.url(relativeTo: URL(string: "http://127.0.0.1:8042/dicom-web")!)
        let query = try XCTUnwrap(url.query(percentEncoded: true))
        XCTAssertTrue(query.contains("PatientName=Jos%C3%A9*"), query)
        XCTAssertTrue(query.contains("StudyDescription=Cr%C3%A2nio%2C%20%C3%A7%C3%A3o"), query)
        XCTAssertTrue(query.contains("StudyInstanceUID=1.2,1.3"), query)
        XCTAssertTrue(query.unicodeScalars.allSatisfy(\.isASCII), query)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "PatientName" }?.value, "José*")
    }

    func test_invalidParameters_rejectDuplicateMatchNegativePagingAndAllMix() throws {
        for items in [
            [URLQueryItem(name: "limit", value: "-1")],
            [.init(name: "PatientID", value: "a"), .init(name: "PatientID", value: "b")],
            [.init(name: "includefield", value: "all"), .init(name: "includefield", value: "PatientID")],
            [.init(name: "fuzzymatching", value: "yes")]
        ] {
            XCTAssertThrowsError(try DicomWebSearchParameters.parse(queryItems: items, vrForAttribute: { _ in .LO }))
        }
        XCTAssertThrowsError(try DicomWebSearchParameters(matches: [.init("ModalitiesInStudy", vr: .CS, values: ["CT", ""])]).queryItems())
    }

    /// The "," between the values of one key is the QIDO-RS separator and stays literal for every VR; dcm4chee reads
    /// "%2C" as part of a single value. A "," inside a value is data and stays encoded.
    func test_multipleValues_keepLiteralCommaSeparatorAndEncodeCommaInsideValue() throws {
        let parameters = DicomWebSearchParameters(level: .study,
            matches: [.init("ModalitiesInStudy", vr: .CS, values: ["CT", "MR"]),
                      .init("StudyInstanceUID", vr: .UI, values: ["1.2.3", "1.2.4"]),
                      .init("StudyDescription", vr: .LO, values: ["Head, neck"]),
                      .init("ReferringPhysicianName", vr: .PN, values: ["A,B", "C"])],
            includeFields: ["PatientAge", "00081030"])
        let url = try parameters.url(relativeTo: URL(string: "http://127.0.0.1:8080/dcm4chee-arc/aets/DCM4CHEE/rs")!)
        let query = try XCTUnwrap(url.query(percentEncoded: true))
        XCTAssertEqual(query, "ModalitiesInStudy=CT,MR&StudyInstanceUID=1.2.3,1.2.4&StudyDescription=Head%2C%20neck"
                       + "&ReferringPhysicianName=A%2CB,C&includefield=PatientAge,00081030")
        XCTAssertEqual(try parameters.queryItems().first?.value, "CT,MR")
    }

    /// Issue #3410: the two matching switches of PS3.18 8.3.4.1 travel as query parameters when set, and only then.
    func test_emptyAndMultipleValueMatching_travelAsQueryParametersOnlyWhenSet() throws {
        let base = URL(string: "https://archive.example/dicom-web")!
        let unset = DicomWebSearchParameters(matches: [.init("PatientID", vr: .LO, values: ["A"])], includeFields: [])
        XCTAssertEqual(try unset.url(relativeTo: base).query(percentEncoded: true), "PatientID=A")

        var parameters = unset
        parameters.emptyValueMatching = true
        parameters.multipleValueMatching = false
        XCTAssertEqual(try parameters.url(relativeTo: base).query(percentEncoded: true),
                       "PatientID=A&emptyvaluematching=true&multiplevaluematching=false")
        XCTAssertEqual(try parameters.queryItems().map(\.name), ["PatientID", "emptyvaluematching", "multiplevaluematching"])
        XCTAssertEqual(DicomWebSearchParameters(emptyValueMatching: false, multipleValueMatching: true).multipleValueMatching, true)
    }

    func test_matchNamedAsMatchingSwitch_isRejected() {
        for name in ["emptyvaluematching", "multiplevaluematching"] {
            XCTAssertThrowsError(try DicomWebSearchParameters(matches: [.init(name, vr: .LO, values: ["true"])]).queryItems(), name)
        }
    }

    /// Issue #3410: the count of further results is read from the 299 warning that announces them.
    func test_remainingCount_readsTheNumberBeforeAdditionalResults() {
        func page(_ warning: String?) -> DicomWebSearchPage {
            DicomWebSearchPage(dataSets: [], statusCode: 200, contentType: nil, warning: warning, offset: 0, limit: nil)
        }
        XCTAssertEqual(page("299 archive \"There are 3 additional results that can be requested\"").remainingCount, 3)
        XCTAssertEqual(page("299 http://127.0.0.1:8042/dicom-web: There are 120 additional results that can be requested")
            .remainingCount, 120)
        XCTAssertEqual(page("199 archive \"x\", 299 archive \"7 Additional Results\"").remainingCount, 7)
        XCTAssertNil(page("299 archive \"There are additional results that can be requested\"").remainingCount)
        XCTAssertNil(page("299 archive:8042 \"The results were truncated\"").remainingCount)
        XCTAssertNil(page("199 archive \"There are 3 additional results\"").remainingCount)
        XCTAssertNil(page("299 archive \"Page v2.5 additional results\"").remainingCount)
        XCTAssertNil(page(nil).remainingCount)
        XCTAssertTrue(page("299 archive \"There are 3 additional results that can be requested\"").hasMore)
    }
}
