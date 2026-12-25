//
//  DicomRadiationDoseReportTests.swift
//  DicomCoreTests
//
//  Typed reading of CT (TID 10011) and projection X-ray (TID 10001) Radiation Dose SR (issue #3406).
//

import DicomCore
import XCTest

final class DicomRadiationDoseReportTests: XCTestCase {
    private func dcm(_ value: String, _ meaning: String) -> DicomCodedConcept { .init(codeValue: value, codingSchemeDesignator: "DCM", codeMeaning: meaning) }
    private func ucum(_ value: String) -> DicomCodedConcept { .init(codeValue: value, codingSchemeDesignator: "UCUM", codeMeaning: value) }

    private func num(_ code: String, _ meaning: String, _ value: Double, _ units: String) -> DicomSRContentItem {
        .init(relationshipType: "CONTAINS", valueType: "NUM", conceptName: dcm(code, meaning), numericValue: value, measurementUnits: ucum(units))
    }

    private func container(_ code: String, _ meaning: String, _ children: [DicomSRContentItem]) -> DicomSRContentItem {
        .init(relationshipType: "CONTAINS", valueType: "CONTAINER", conceptName: dcm(code, meaning), continuityOfContent: "SEPARATE", children: children)
    }

    private func code(_ code: String, _ meaning: String, _ value: DicomCodedConcept, relationship: String = "CONTAINS") -> DicomSRContentItem {
        .init(relationshipType: relationship, valueType: "CODE", conceptName: dcm(code, meaning), codeValue: value)
    }

    private func ctAcquisition(uid: String, protocolName: String, ctdiVol: Double, dlp: Double) -> DicomSRContentItem {
        container("113819", "CT Acquisition", [
            .init(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: dcm("125203", "Acquisition Protocol"), textValue: protocolName),
            code("123014", "Target Region", .init(codeValue: "818981001", codingSchemeDesignator: "SCT", codeMeaning: "Abdomen")),
            code("113820", "CT Acquisition Type", .init(codeValue: "116152004", codingSchemeDesignator: "SCT", codeMeaning: "Spiral Acquisition")),
            .init(relationshipType: "CONTAINS", valueType: "UIDREF", conceptName: dcm("113769", "Irradiation Event UID"), uidValue: uid),
            container("113822", "CT Acquisition Parameters", [
                num("113824", "Exposure Time", 4.2, "s"), num("113825", "Scanning Length", 420, "mm"),
                container("113831", "CT X-Ray Source Parameters", [num("113733", "KVP", 120, "kV")])
            ]),
            container("113829", "CT Dose", [num("113830", "Mean CTDIvol", ctdiVol, "mGy"), num("113838", "DLP", dlp, "mGy.cm")])
        ])
    }

    private func ctDocument(withTotal: Bool = true, template: String? = "10011") -> DicomSRDocument {
        var accumulated = [num("113812", "Total Number of Irradiation Events", 2, "{events}")]
        if withTotal { accumulated.append(num("113813", "CT Dose Length Product Total", 512.5, "mGy.cm")) }
        return DicomSRDocument(sopClassUID: "1.2.840.10008.5.1.4.1.1.88.67", templateIdentifier: template, root: .init(
            valueType: "CONTAINER", conceptName: dcm("113701", "X-Ray Radiation Dose Report"), continuityOfContent: "SEPARATE", children: [
                code("121058", "Procedure reported", .init(codeValue: "77477000", codingSchemeDesignator: "SCT", codeMeaning: "Computed Tomography X-Ray"),
                     relationship: "HAS CONCEPT MOD"),
                .init(relationshipType: "HAS OBS CONTEXT", valueType: "CODE", conceptName: dcm("113705", "Scope of Accumulation"),
                      codeValue: dcm("113014", "Study"), children: [
                        .init(relationshipType: "HAS PROPERTIES", valueType: "UIDREF", conceptName: dcm("110180", "Study Instance UID"), uidValue: "2.25.34060001")
                      ]),
                container("113811", "CT Accumulated Dose Data", accumulated),
                ctAcquisition(uid: "2.25.34060011", protocolName: "Abdomen routine", ctdiVol: 10.5, dlp: 400.25),
                ctAcquisition(uid: "2.25.34060012", protocolName: "Delayed", ctdiVol: 4.5, dlp: 112.25)
            ]))
    }

    private func xRayEvent(uid: String, started: String, dap: Double, doseRP: Double) -> DicomSRContentItem {
        container("113706", "Irradiation Event X-Ray Data", [
            .init(relationshipType: "CONTAINS", valueType: "UIDREF", conceptName: dcm("113769", "Irradiation Event UID"), uidValue: uid),
            .init(relationshipType: "CONTAINS", valueType: "DATETIME", conceptName: dcm("111526", "DateTime Started"), dateTimeValue: DicomDateTime(started)),
            code("113721", "Irradiation Event Type", dcm("113611", "Stationary Acquisition")),
            num("122130", "Dose Area Product", dap, "Gy.m2"), num("113738", "Dose (RP)", doseRP, "Gy"),
            num("113733", "KVP", 80, "kV")
        ])
    }

    private func xRayDocument(planes: [(dap: Double, doseRP: Double)]) -> DicomSRDocument {
        let accumulated = planes.map { plane in
            container("113702", "Accumulated X-Ray Dose Data", [
                num("113722", "Dose Area Product Total", plane.dap, "Gy.m2"), num("113725", "Dose (RP) Total", plane.doseRP, "Gy"),
                num("113730", "Total Fluoro Time", 12, "s")
            ])
        }
        return DicomSRDocument(sopClassUID: "1.2.840.10008.5.1.4.1.1.88.67", root: .init(
            valueType: "CONTAINER", conceptName: dcm("113701", "X-Ray Radiation Dose Report"), continuityOfContent: "SEPARATE",
            children: [code("121058", "Procedure reported", dcm("113704", "Projection X-Ray"), relationship: "HAS CONCEPT MOD")] + accumulated + [
                xRayEvent(uid: "2.25.34060021", started: "20260102101500", dap: 0.00012, doseRP: 0.004),
                xRayEvent(uid: "2.25.34060022", started: "20260102101700", dap: 0.00030, doseRP: 0.010)
            ]))
    }

    // MARK: - CT

    func test_xRayRadiationDoseSRStorage_isAStructuredReportSOPClass() {
        XCTAssertEqual(DicomSRDocument.xRayRadiationDoseSRStorageSOPClassUID, "1.2.840.10008.5.1.4.1.1.88.67")
        XCTAssertTrue(DicomSRDocument.structuredReportSOPClassUIDs.contains(DicomSRDocument.xRayRadiationDoseSRStorageSOPClassUID))
    }

    func test_otherRadiationDoseSRStorageClasses_areStructuredReportAndReadableStorageSOPClasses() {
        let classes = [DicomSRDocument.radiopharmaceuticalRadiationDoseSRStorageSOPClassUID,
                       DicomSRDocument.patientRadiationDoseSRStorageSOPClassUID,
                       DicomSRDocument.enhancedXRayRadiationDoseSRStorageSOPClassUID]
        XCTAssertEqual(classes, ["1.2.840.10008.5.1.4.1.1.88.68", "1.2.840.10008.5.1.4.1.1.88.73", "1.2.840.10008.5.1.4.1.1.88.76"])
        for uid in classes {
            XCTAssertTrue(DicomSRDocument.structuredReportSOPClassUIDs.contains(uid), uid)
            XCTAssertTrue(DicomStorageSOPClassUIDs.readableStorage.contains(uid), uid)
            XCTAssertFalse(DicomStorageSOPClassUIDs.readableImageStorage.contains(uid), uid)
        }
    }

    func test_ctReport_returnsTheAccumulatedDLPTotalAndEachAcquisition() throws {
        let report = try XCTUnwrap(DicomRadiationDoseReport(document: ctDocument()))
        XCTAssertEqual(report.kind, .ct)
        XCTAssertEqual(report.title.codeValue, "113701")
        XCTAssertEqual(report.procedure?.codeValue, "77477000")
        XCTAssertEqual(report.studyInstanceUID, "2.25.34060001")
        XCTAssertEqual(report.doseLengthProductTotal?.value, 512.5)
        XCTAssertEqual(report.doseLengthProductTotal?.units?.codeValue, "mGy.cm")
        XCTAssertNil(report.doseAreaProductTotal)
        XCTAssertEqual(report.accumulated.map(\.concept.codeValue), ["113812", "113813"], "event values are not accumulated values")
        XCTAssertEqual(report.accumulated("113812")?.value, 2)

        XCTAssertEqual(report.events.count, 2)
        let first = report.events[0]
        XCTAssertEqual(first.concept?.codeValue, "113819")
        XCTAssertEqual(first.uid, "2.25.34060011")
        XCTAssertEqual(first.protocolName, "Abdomen routine")
        XCTAssertEqual(first.targetRegion?.codeValue, "818981001")
        XCTAssertEqual(first.type?.codeValue, "116152004")
        XCTAssertEqual(first.meanCTDIvol?.value, 10.5)
        XCTAssertEqual(first.meanCTDIvol?.units?.codeValue, "mGy")
        XCTAssertEqual(first.doseLengthProduct?.value, 400.25)
        XCTAssertEqual(first.value("113733")?.value, 120, "values of nested containers belong to the event")
        XCTAssertEqual(first.values.map(\.concept.codeValue), ["113824", "113825", "113733", "113830", "113838"])
        XCTAssertEqual(report.events[1].doseLengthProduct?.value, 112.25)
    }

    func test_ctReport_withoutAccumulatedTotal_sumsTheDLPOfTheEvents() throws {
        let report = try XCTUnwrap(DicomRadiationDoseReport(document: ctDocument(withTotal: false)))
        XCTAssertEqual(report.doseLengthProductTotal?.value, 512.5)
        XCTAssertEqual(report.doseLengthProductTotal?.units?.codeValue, "mGy.cm")
    }

    func test_ctReport_withoutTemplateIdentifier_isRecognisedByItsContent() throws {
        XCTAssertEqual(DicomRadiationDoseReport(document: ctDocument(template: nil))?.kind, .ct)
    }

    // MARK: - Projection X-ray

    func test_xRayReport_returnsTheDoseAreaProductTotalAndEachIrradiationEvent() throws {
        let report = try XCTUnwrap(DicomRadiationDoseReport(document: xRayDocument(planes: [(0.00042, 0.014)])))
        XCTAssertEqual(report.kind, .projectionXRay)
        XCTAssertEqual(report.doseAreaProductTotal?.value, 0.00042)
        XCTAssertEqual(report.doseAreaProductTotal?.units?.codeValue, "Gy.m2")
        XCTAssertEqual(report.doseRPTotal?.value, 0.014)
        XCTAssertNil(report.doseLengthProductTotal)
        XCTAssertEqual(report.accumulated("113730")?.value, 12)

        XCTAssertEqual(report.events.count, 2)
        XCTAssertEqual(report.events[0].uid, "2.25.34060021")
        XCTAssertEqual(report.events[0].type?.codeValue, "113611")
        XCTAssertEqual(report.events[0].startedAt?.rawValue, "20260102101500")
        XCTAssertEqual(report.events[0].doseAreaProduct?.value, 0.00012)
        XCTAssertEqual(report.events[1].doseRP?.value, 0.010)
        XCTAssertNil(report.events[0].meanCTDIvol)
    }

    func test_xRayReport_biplane_sumsTheTotalsOfBothPlanes() throws {
        let report = try XCTUnwrap(DicomRadiationDoseReport(document: xRayDocument(planes: [(0.25, 1), (0.5, 2)])))
        XCTAssertEqual(report.doseAreaProductTotal?.value, 0.75)
        XCTAssertEqual(report.doseRPTotal?.value, 3)
    }

    // MARK: - Files and other reports

    func test_part10File_isReadThroughTheDecoder() throws {
        let dataSet = DicomStructuredReportBuilder.dataSet(from: ctDocument(), studyInstanceUID: "2.25.34060001", seriesInstanceUID: "2.25.34060002")
        let report = try XCTUnwrap(DCMDecoder(data: try DicomDataSetWriter.part10Data(from: dataSet)).radiationDoseReport)
        XCTAssertEqual(report.kind, .ct)
        XCTAssertEqual(report.doseLengthProductTotal?.value, 512.5)
        XCTAssertEqual(report.events.map(\.uid), ["2.25.34060011", "2.25.34060012"])
        XCTAssertEqual(report.events.first?.meanCTDIvol?.value, 10.5)
    }

    func test_otherStructuredReport_isNotADoseReport() {
        let document = DicomSRDocument(root: .init(valueType: "CONTAINER", conceptName: dcm("126000", "Imaging Measurement Report"), children: [
            num("113838", "DLP", 1, "mGy.cm")
        ]))
        XCTAssertNil(DicomRadiationDoseReport(document: document))
        XCTAssertNil(DicomRadiationDoseReport(document: .init(root: .init(valueType: "CONTAINER"))))
    }
}
