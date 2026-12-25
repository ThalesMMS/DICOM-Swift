//
//  DicomWebSearchValueMatchingTests.swift
//  DicomCoreTests
//
//  Checks the QIDO-RS server side of emptyvaluematching and multiplevaluematching, and the count of
//  further results in its Warning 299.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomWebSearchValueMatchingTests: XCTestCase {
    private static let serviceURL = "https://server.example/dicom-web"

    /// `""` as the value of a key matches the study whose attribute is absent, only when the request asks for it.
    func test_emptyValueMatching_matchesTheStudyWithoutTheAttributeOnlyWhenRequested() async throws {
        let server = try Self.server()
        let requested = try await Self.studies(server, "AccessionNumber=%22%22&emptyvaluematching=true")
        XCTAssertEqual(requested.uids, ["2.25.34192"])
        XCTAssertNil(requested.response.headers["Warning"])
        for query in ["AccessionNumber=%22%22", "AccessionNumber=%22%22&emptyvaluematching=false"] {
            let literal = try await Self.studies(server, query)
            XCTAssertEqual(literal.response.statusCode, 204, query)
        }
    }

    /// Under Multiple Value Matching every listed value has to be in the attribute; without it a code string list
    /// matches any of its values and any other key is one literal value.
    func test_multipleValueMatching_matchesTheStudyThatHoldsEveryListedValue() async throws {
        let server = try Self.server()
        let cases: [(query: String, studies: Set<String>)] = [
            ("ModalitiesInStudy=CT,MR", ["2.25.34191", "2.25.34192"]),
            ("ModalitiesInStudy=CT,MR&multiplevaluematching=true", ["2.25.34191"]),
            ("ModalitiesInStudy=CT&ModalitiesInStudy=MR&multiplevaluematching=true", ["2.25.34191"]),
            ("ModalitiesInStudy=CT,MR&multiplevaluematching=false", ["2.25.34191", "2.25.34192"]),
            ("SoftwareVersions=A1,B2&multiplevaluematching=true", ["2.25.34191"]),
            ("SoftwareVersions=A1&SoftwareVersions=B2&multiplevaluematching=true", ["2.25.34191"]),
            ("SoftwareVersions=A1&multiplevaluematching=true", ["2.25.34191", "2.25.34192"])
        ]
        for (query, expected) in cases {
            let found = try await Self.studies(server, query)
            XCTAssertEqual(found.response.statusCode, 200, query)
            XCTAssertEqual(Set(found.uids), expected, query)
            XCTAssertNil(found.response.headers["Warning"], query)
        }
        let literal = try await Self.studies(server, "SoftwareVersions=A1,B2")
        XCTAssertEqual(literal.response.statusCode, 204, "without the parameter the comma is part of one value")
    }

    func test_valueMatchingParameters_invalidValuesAndWildcardListsAreRefused() async throws {
        let server = try Self.server()
        for query in ["emptyvaluematching=yes", "multiplevaluematching=1", "emptyvaluematching=true&emptyvaluematching=true",
                      "SoftwareVersions=A*,B2&multiplevaluematching=true", "SoftwareVersions=A1&SoftwareVersions=B2"] {
            let refused = try await Self.studies(server, query)
            XCTAssertEqual(refused.response.statusCode, 400, query)
        }
    }

    /// The count is given when the provider page that filled the limit was the provider's last, and left out when
    /// the scan stopped at the first result past the limit.
    func test_warning_givesTheCountOfFurtherResultsWhenTheScanReachedTheEnd() async throws {
        let server = try Self.server(studies: 5)
        let counted = try await Self.studies(server, "limit=2&offset=2")
        XCTAssertEqual(counted.uids.count, 2)
        XCTAssertEqual(counted.response.headers["Warning"],
                       "299 \(Self.serviceURL) \"There are 1 additional results that can be requested\"")
        let uncounted = try await Self.studies(server, "limit=2")
        XCTAssertEqual(uncounted.uids.count, 2)
        XCTAssertEqual(uncounted.response.headers["Warning"],
                       "299 \(Self.serviceURL) \"There are additional results that can be requested\"")
        let last = try await Self.studies(server, "limit=2&offset=3")
        XCTAssertEqual(last.uids.count, 2)
        XCTAssertNil(last.response.headers["Warning"])
    }

    func test_capabilities_declareEmptyAndMultipleValueMatching() async throws {
        let response = try await Self.server().send(.init(method: .get, url: URL(string: Self.serviceURL)!,
                                                           headers: ["Accept": "application/json"]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        XCTAssertEqual(object["emptyValueMatching"] as? Bool, true)
        XCTAssertEqual(object["multipleValueMatching"] as? Bool, true)
    }

    private static func studies(_ server: DicomWebServer,
                                _ query: String) async throws -> (response: DicomWebHTTPResponse, uids: [String]) {
        let response = try await server.send(.init(method: .get, url: URL(string: "\(serviceURL)/studies?\(query)")!))
        guard response.statusCode == 200 else { return (response, []) }
        return (response, try DicomJSONCodec.decode(response.body).compactMap { $0.dataSet.string(for: .studyInstanceUID) })
    }

    /// The first study has a CT and an MR series, an Accession Number and two Software Versions; the others have one
    /// CT series, one Software Version and no Accession Number.
    private static func server(studies: Int = 2) throws -> DicomWebServer {
        let storage = DicomWebInMemoryStorage()
        for index in 1...studies {
            let study = "2.25.3419\(index)"
            for (series, modality) in (index == 1 ? ["CT", "MR"] : ["CT"]).enumerated() {
                var elements = [
                    string(.sopClassUID, .UI, [DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID]),
                    string(.sopInstanceUID, .UI, ["\(study).\(series).3"]), string(.studyInstanceUID, .UI, [study]),
                    string(.seriesInstanceUID, .UI, ["\(study).\(series)"]), string(.modality, .CS, [modality]),
                    .init(tag: 0x00181020, vr: .LO, value: .strings(index == 1 ? ["A1", "B2"] : ["A1"]))
                ]
                if index == 1 { elements.append(string(.accessionNumber, .SH, ["ACC1"])) }
                try storage.add(dataSet: DicomDataSet(elements: elements))
            }
        }
        return DicomWebServer(configuration: DicomWebServerConfiguration(cacheEnabled: false), storage: storage)
    }

    private static func string(_ tag: DicomTag, _ vr: DicomVR, _ values: [String]) -> DicomDataElement {
        .init(tag: tag.rawValue, vr: vr, value: .strings(values))
    }
}
