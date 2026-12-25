//
//  DicomProviderConformanceTests.swift
//  DicomCoreTests
//
//  Tests the provider conformance kit: a correct in-memory provider passes every check, and a
//  provider with one defect fails the check that names it. Synthetic data only.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCore
import Foundation
import XCTest

final class DicomProviderConformanceTests: XCTestCase {
    private typealias Kit = DicomProviderConformance

    func test_correctProviders_passEveryCheckUnderBothModels() async throws {
        let dataSets = Kit.standardDataSets
        let query = MemoryQueryProvider(dataSets: dataSets), retrieve = MemoryRetrieveProvider(dataSets: dataSets)

        let queryFailures = await Kit.queryFailures(of: query, holding: dataSets)
        let retrieveFailures = await Kit.retrieveFailures(of: retrieve, holding: dataSets, requiresResource: true)

        XCTAssertEqual(queryFailures, [])
        XCTAssertEqual(retrieveFailures, [])
        try await Kit.check(query: query, retrieve: retrieve, holding: dataSets, requiresResource: true)
    }

    func test_standardDataSets_holdTheShapeTheChecksNeed() {
        let dataSets = Kit.standardDataSets
        func distinct(_ tag: Int) -> Int { Set(dataSets.compactMap { $0.string(for: tag) }).count }

        XCTAssertEqual(dataSets.count, 5)
        XCTAssertEqual(distinct(0x00100020), 2)
        XCTAssertEqual(distinct(0x0020000D), 3)
        XCTAssertEqual(distinct(0x0020000E), 4)
        XCTAssertEqual(distinct(0x00080018), 5)
        XCTAssertTrue(dataSets.contains { $0.string(for: 0x00100010) == "Conceição^João" })
    }

    func test_queryProviderWithOneDefect_failsTheCheckThatNamesIt() async {
        let dataSets = Kit.standardDataSets
        let cases: [(MemoryQueryProvider.Defect, String, String)] = [
            (.ignoresUIDList, "find.studyRoot.study.uidList", "expected"),
            (.ignoresWildcard, "find.studyRoot.study.wildcard", "expected"),
            (.ignoresDateRange, "find.studyRoot.study.dateRange", "expected"),
            (.omitsLevel, "find.studyRoot.study.universal", "Query/Retrieve Level"),
            (.repeatsStudies, "find.studyRoot.study.universal", "more than once"),
            (.omitsAccessionNumber, "find.studyRoot.study.returnKeys", "(0008,0050)"),
            (.matchesUnknownUID, "find.studyRoot.study.unknownUID", "expected []"),
            (.returnsEverySeries, "find.studyRoot.series.ofStudy", "expected"),
            (.fails, "find.studyRoot.study.universal", "the provider failed")
        ]
        for (defect, check, text) in cases {
            let failures = await Kit.queryFailures(of: MemoryQueryProvider(dataSets: dataSets, defect: defect),
                                                   holding: dataSets, models: [.studyRoot])
            XCTAssertTrue(failures.contains { $0.check == check && $0.detail.contains(text) },
                          "\(defect): \(failures.map(\.description))")
        }
    }

    func test_queryProviderThatDeclaresAKeyUnsupported_mayLeaveItOut() async {
        let dataSets = Kit.standardDataSets
        var provider = MemoryQueryProvider(dataSets: dataSets, defect: .omitsAccessionNumber)
        provider.unsupportedOptionalKeys = [0x00080050]

        let failures = await Kit.queryFailures(of: provider, holding: dataSets, models: [.studyRoot])

        XCTAssertEqual(failures, [])
    }

    func test_retrieveProviderWithOneDefect_failsTheCheckThatNamesIt() async {
        let dataSets = Kit.standardDataSets
        let cases: [(MemoryRetrieveProvider.Defect, String, String)] = [
            (.returnsTheWholeStudy, "retrieve.studyRoot.series", "expected"),
            (.ignoresUIDList, "retrieve.studyRoot.image.uidList", "expected"),
            (.givesPart10Bytes, "retrieve.studyRoot.study", "is a Part 10 file"),
            (.givesAnotherInstance, "retrieve.studyRoot.study", "another SOP Class or SOP Instance UID"),
            (.offersNoTransferSyntax, "retrieve.studyRoot.study", "offers no Transfer Syntax"),
            (.namesNoResource, "retrieve.studyRoot.study", "does not name its instance resource"),
            (.fails, "retrieve.studyRoot.study", "the provider failed")
        ]
        for (defect, check, text) in cases {
            let failures = await Kit.retrieveFailures(of: MemoryRetrieveProvider(dataSets: dataSets, defect: defect),
                                                      holding: dataSets, models: [.studyRoot], requiresResource: true)
            XCTAssertTrue(failures.contains { $0.check == check && $0.detail.contains(text) },
                          "\(defect): \(failures.map(\.description))")
        }
    }

    func test_check_throwsTheFailuresAndAnEmptyCatalogIsOne() async {
        let dataSets = Kit.standardDataSets
        do {
            try await Kit.check(query: MemoryQueryProvider(dataSets: dataSets, defect: .repeatsStudies), holding: dataSets)
            XCTFail("a defective provider must not pass")
        } catch {
            XCTAssertFalse((error as? Kit.Failures)?.failures.isEmpty ?? true)
        }
        let empty = await Kit.queryFailures(of: MemoryQueryProvider(dataSets: []), holding: [])
        XCTAssertEqual(empty.map(\.check), ["catalog"])
    }
}

/// A C-FIND provider over data sets in memory: one response per entity of the requested level, matched with
/// `DicomQueryMatcher`.
private struct MemoryQueryProvider: DicomQueryProviding {
    enum Defect {
        case ignoresUIDList, ignoresWildcard, ignoresDateRange, omitsLevel, repeatsStudies, omitsAccessionNumber
        case matchesUnknownUID, returnsEverySeries, fails
    }

    var dataSets: [DicomDataSet]
    var defect: Defect?
    var unsupportedOptionalKeys: Set<Int> = []

    func matches(for request: DicomQueryRequest) -> AsyncThrowingStream<DicomDataSet, Error> {
        AsyncThrowingStream { continuation in
            do {
                if defect == .fails { throw DicomDIMSEProviderError(status: 0xC000) }
                let level = request.level ?? .study
                let unique: [DicomQueryLevel: Int] = [.patient: 0x00100020, .study: 0x0020000D, .series: 0x0020000E,
                                                      .image: 0x00080018]
                var identifier = request.identifier
                if let study = identifier[0x0020000D], defect == .ignoresUIDList, study.stringValues.count > 1 {
                    identifier.set(.init(tag: 0x0020000D, vr: .UI, value: .strings([study.stringValues[0]])))
                }
                if defect == .ignoresWildcard { identifier.set(.init(tag: 0x00100010, vr: .PN, value: .strings([""]))) }
                if defect == .ignoresDateRange { identifier.set(.init(tag: 0x00080020, vr: .DA, value: .strings([""]))) }
                if defect == .matchesUnknownUID || (defect == .returnsEverySeries && level == .series) {
                    identifier.set(.init(tag: 0x0020000D, vr: .UI, value: .strings([""])))
                }
                var seen: Set<String> = []
                for dataSet in dataSets where try DicomQueryMatcher().matches(dataSet, identifier: identifier) {
                    guard let key = unique[level].flatMap({ dataSet.string(for: $0) }) else { continue }
                    guard seen.insert(key).inserted || (defect == .repeatsStudies && level == .study) else { continue }
                    var response = dataSet
                    if defect != .omitsLevel { response.set(.init(tag: 0x00080052, vr: .CS, value: .strings([level.rawValue]))) }
                    if defect == .omitsAccessionNumber {
                        response = DicomDataSet(elements: response.elements.filter { $0.tag != 0x00080050 })
                    }
                    continuation.yield(response)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }
}

/// A C-MOVE and C-GET provider over data sets in memory, offering each in Explicit and Implicit VR Little Endian.
private struct MemoryRetrieveProvider: DicomRetrieveProviding {
    enum Defect {
        case returnsTheWholeStudy, ignoresUIDList, givesPart10Bytes, givesAnotherInstance, offersNoTransferSyntax
        case namesNoResource, fails
    }

    var dataSets: [DicomDataSet]
    var defect: Defect?

    func instances(for request: DicomRetrieveRequest) -> AsyncThrowingStream<DicomRetrievableInstance, Error> {
        AsyncThrowingStream { continuation in
            do {
                if defect == .fails { throw DicomDIMSEProviderError(status: 0xA702) }
                var identifier = request.identifier
                if defect == .returnsTheWholeStudy {
                    identifier = DicomDataSet(elements: identifier.elements.filter { $0.tag != 0x0020000E && $0.tag != 0x00080018 })
                }
                if let instance = identifier[0x00080018], defect == .ignoresUIDList, instance.stringValues.count > 1 {
                    identifier.set(.init(tag: 0x00080018, vr: .UI, value: .strings([instance.stringValues[0]])))
                }
                for dataSet in dataSets where try DicomQueryMatcher().matches(dataSet, identifier: identifier) {
                    let uid = dataSet.string(for: 0x00080018) ?? "", study = dataSet.string(for: 0x0020000D) ?? ""
                    let series = dataSet.string(for: 0x0020000E) ?? ""
                    let resource = DicomResourceRef(kind: .instance, id: uid, parent: .init(kind: .series, id: series,
                        parent: .init(kind: .study, id: study)))
                    let source = defect == .givesAnotherInstance ? dataSets.first { $0.string(for: 0x00080018) != uid } ?? dataSet : dataSet
                    let defect = defect
                    continuation.yield(DicomRetrievableInstance(
                        sopClassUID: dataSet.string(for: 0x00080016) ?? "", sopInstanceUID: uid,
                        transferSyntaxes: defect == .offersNoTransferSyntax ? [] : [.explicitVRLittleEndian, .implicitVRLittleEndian],
                        resource: defect == .namesNoResource ? nil : resource) { syntax in
                            if defect == .givesPart10Bytes {
                                return try DicomDataSetWriter.part10Data(from: source, options: .init(transferSyntax: syntax))
                            }
                            return try DicomDataSetWriter.dataSetData(from: source, transferSyntax: syntax)
                    })
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }
}
