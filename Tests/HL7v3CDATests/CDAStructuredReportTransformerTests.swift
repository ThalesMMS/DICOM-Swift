//
//  CDAStructuredReportTransformerTests.swift
//  HL7v3CDATests
//
//  The direct conversion between a TID 2000 report SR and a CDA document (issue #3414): what each
//  direction maps, what it changes or loses, and that a report survives the round trip. Synthetic
//  content only.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCore
import Foundation
import XCTest
@testable import HL7v3CDA

final class CDAStructuredReportTransformerTests: CDATestCase {
    private typealias Transformer = CDAStructuredReportTransformer

    private static func dcm(_ value: String, _ meaning: String) -> DicomCodedConcept {
        DicomCodedConcept(codeValue: value, codingSchemeDesignator: "DCM", codeMeaning: meaning)
    }

    private static let title = DicomCodedConcept(codeValue: "18748-4", codingSchemeDesignator: "LN", codeMeaning: "Diagnostic imaging study")
    private static let header = Transformer.Header(
        documentID: "2.25.34140001", effectiveTime: "20261207093000",
        patient: .init(id: "SYN-1", issuer: "2.25.34140009", name: "Synthetic^Ana", birthDate: "19800115", sex: "F"),
        custodian: "Synthetic Imaging", studyInstanceUID: "2.25.34140002", accessionNumber: "ACC-1", setID: "2.25.34140003", version: 2)

    private static func report(extra: [DicomSRContentItem] = [], findings: [DicomSRContentItem] = []) -> DicomSRDocument {
        let language = DicomSRContentItem(relationshipType: "HAS CONCEPT MOD", valueType: "CODE",
            conceptName: dcm("121049", "Language of Content Item and Descendants"),
            codeValue: DicomCodedConcept(codeValue: "en-US", codingSchemeDesignator: "RFC5646", codeMeaning: "en-US"))
        let observerType = DicomSRContentItem(relationshipType: "HAS OBS CONTEXT", valueType: "CODE",
            conceptName: dcm("121005", "Observer Type"), codeValue: dcm("121006", "Person"))
        let observer = DicomSRContentItem(relationshipType: "HAS OBS CONTEXT", valueType: "PNAME",
            conceptName: dcm("121008", "Person Observer Name"), personNameValue: DicomPersonName("Reader^Rita"))
        let findingsSection = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CONTAINER",
            conceptName: dcm("121070", "Findings"), continuityOfContent: "SEPARATE", children: [
                DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: dcm("121071", "Finding"),
                                   textValue: "A 12 mm nodule <stable> & calcified.\nNo effusion."),
                DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CODE", conceptName: dcm("121071", "Finding"),
                    codeValue: DicomCodedConcept(codeValue: "27925004", codingSchemeDesignator: "SCT", codeMeaning: "Nodule")),
                DicomSRContentItem(relationshipType: "CONTAINS", valueType: "NUM",
                    conceptName: DicomCodedConcept(codeValue: "410668003", codingSchemeDesignator: "SCT", codeMeaning: "Length"),
                    numericValue: 12.5,
                    measurementUnits: DicomCodedConcept(codeValue: "mm", codingSchemeDesignator: "UCUM", codeMeaning: "mm"))
            ] + findings)
        let impressions = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CONTAINER",
            conceptName: dcm("121072", "Impressions"), continuityOfContent: "SEPARATE", children: [
                DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: dcm("121073", "Impression"),
                                   textValue: "Benign appearance.")
            ])
        let root = DicomSRContentItem(valueType: "CONTAINER", conceptName: title, continuityOfContent: "SEPARATE",
                                      children: [language, observerType, observer, findingsSection, impressions] + extra)
        return DicomSRDocument(sopClassUID: DicomSRDocument.enhancedSRStorageSOPClassUID, completionFlag: "COMPLETE",
                               verificationFlag: "UNVERIFIED", templateIdentifier: "2000", root: root, evidenceReferences: [
            DicomKeyObjectReference(studyInstanceUID: "2.25.34140002", seriesInstanceUID: "2.25.34140004",
                                    referencedSOPClassUID: "1.2.840.10008.5.1.4.1.1.2", referencedSOPInstanceUID: "2.25.34140005"),
            DicomKeyObjectReference(studyInstanceUID: "2.25.34140002", seriesInstanceUID: "2.25.34140004",
                                    referencedSOPClassUID: "1.2.840.10008.5.1.4.1.1.2", referencedSOPInstanceUID: "2.25.34140006")
        ])
    }

    private func nodes(_ document: ClinicalDocument, _ localName: String) -> [HL7v3CDA.XMLNode] {
        document.node.descendants().filter { $0.name.localName == localName }
    }

    func test_reportToCDA_mapsTitleHeaderSectionsEntriesAndObjectCatalog() throws {
        let result = try Transformer.document(from: Self.report(), header: Self.header, options: .init(strict: true))
        let document = result.document

        XCTAssertEqual(document.code?.code, "18748-4")
        XCTAssertEqual(document.code?.codeSystem, "2.16.840.1.113883.6.1")
        XCTAssertEqual(document.title?.text, "Diagnostic imaging study")
        XCTAssertEqual(document.id?.root, "2.25.34140001")
        XCTAssertEqual(document.languageCode?.code, "en-US")
        XCTAssertEqual(document.setId?.root, "2.25.34140003")
        XCTAssertEqual(document.versionNumber?.value, "2")
        let role = try XCTUnwrap(document.recordTargets.first?.patientRole)
        XCTAssertEqual(role.ids.first?.root, "2.25.34140009")
        XCTAssertEqual(role.ids.first?.extension, "SYN-1")
        XCTAssertEqual(role.patient?.administrativeGenderCode?.code, "F")
        XCTAssertEqual(role.patient?.birthTime?.value, "19800115")
        XCTAssertEqual(nodes(document, "assignedPerson").first?.first("name")?.first("family")?.textContent, "Reader")
        XCTAssertEqual(nodes(document, "serviceEvent").first?.first("id")?[attribute: "root"], "2.25.34140002")
        XCTAssertEqual(nodes(document, "order").first?.first("id")?[attribute: "extension"], "ACC-1")

        guard case .structured(let body) = document.body else { return XCTFail("no structured body") }
        XCTAssertEqual(body.sections.map { $0.code?.code }, ["121181", "121070", "121072"])
        XCTAssertEqual(body.sections[0].code?.codeSystem, "1.2.840.10008.2.16.4")
        XCTAssertEqual(nodes(document, "observation").filter { $0[attribute: "classCode"] == "DGIMG" }.compactMap { $0.first("id")?[attribute: "root"] },
                       ["2.25.34140005", "2.25.34140006"])
        let findings = body.sections[1]
        XCTAssertEqual(findings.title?.text, "Findings")
        let paragraphs = try XCTUnwrap(findings.narrative).elements("paragraph")
        XCTAssertEqual(paragraphs.map(\.textContent), ["A 12 mm nodule <stable> & calcified.No effusion.", "Finding: Nodule", "Length: 12.5 mm"])
        XCTAssertEqual(paragraphs[0].elements("br").count, 1, "a line break inside a paragraph is a br")
        XCTAssertEqual(findings.entries.count, 2)
        let coded = try XCTUnwrap(findings.entries.first?.node.first("observation").map(Observation.init(node:)))
        XCTAssertEqual(coded.code?.code, "121071")
        guard case .cd(let value)? = coded.values.first else { return XCTFail("the CODE item is not a CD value") }
        XCTAssertEqual(value.code, "27925004")
        XCTAssertEqual(value.codeSystem, "2.16.840.1.113883.6.96")
        guard case .pq(let quantity)? = findings.entries.last?.node.first("observation").map(Observation.init(node:))?.values.first else {
            return XCTFail("the NUM item is not a PQ value")
        }
        XCTAssertEqual(quantity.value, "12.5")
        XCTAssertEqual(quantity.unit, "mm")
        XCTAssertEqual(findings.referencedNarrativeNodes(for: findings.entries[0]).map(\.textContent), ["Finding: Nodule"])
        XCTAssertTrue(document.validateLinks().isEmpty)
        XCTAssertFalse(result.report.hasLoss)
        try CDAFixtures.validateXSD(try CDADocumentSerializer().serialize(document))
    }

    func test_reportThroughSerializedCDA_readsBackTheSameContentTreeAndEvidence() throws {
        let source = Self.report()
        let xml = try CDADocumentSerializer().serialize(try Transformer.document(from: source, header: Self.header).document)

        let result = try Transformer.structuredReport(from: try CDADocumentParser().parse(xml), options: .init(strict: true))

        XCTAssertEqual(result.document.root, source.root)
        XCTAssertEqual(result.document.evidenceReferences, source.evidenceReferences)
        XCTAssertEqual(result.document.templateIdentifier, "2000")
        XCTAssertEqual(result.document.sopClassUID, DicomSRDocument.enhancedSRStorageSOPClassUID, "a NUM item needs Enhanced SR")
        XCTAssertFalse(result.report.hasLoss)
        let dataSet = try DicomStructuredReportBuilder.validatedDataSet(from: result.document, studyInstanceUID: "2.25.34140002",
                                                                        seriesInstanceUID: "2.25.34140007")
        // The SR instance written from the result reads back with the same content tree.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cda-sr-\(UUID().uuidString).dcm")
        defer { try? FileManager.default.removeItem(at: url) }
        try DicomDataSetWriter.part10Data(from: dataSet).write(to: url)
        let stored = try XCTUnwrap(try DCMDecoder(contentsOf: url).structuredReport)
        XCTAssertEqual(stored.templateIdentifier, "2000")
        XCTAssertEqual(stored.root.conceptName, source.root.conceptName)
        XCTAssertEqual(stored.root.children, source.root.children)
    }

    func test_narrativeOnlyCDA_becomesABasicTextReportNamedAfterItsHeadings() throws {
        let xml = """
        <ClinicalDocument xmlns="urn:hl7-org:v3">
          <code code="18748-4" codeSystem="2.16.840.1.113883.6.1" displayName="Diagnostic imaging study"/>
          <component><structuredBody>
            <component><section>
              <code code="121070" codeSystem="1.2.840.10008.2.16.4" displayName="Findings"/>
              <text><paragraph>First finding.</paragraph>Loose text<br/>on two lines.</text>
            </section></component>
            <component><section>
              <code code="55111-9" codeSystem="2.16.840.1.113883.6.1" displayName="Current imaging procedure descriptions"/>
              <text><paragraph>CT of the chest.</paragraph></text>
              <component><section><code code="121072" codeSystem="1.2.840.10008.2.16.4"/><text>Nested.</text></section></component>
            </section></component>
            <component><section><title>Uncoded</title><text>Ignored.</text></section></component>
          </structuredBody></component>
        </ClinicalDocument>
        """

        let result = try Transformer.structuredReport(from: try CDADocumentParser().parse(Data(xml.utf8)))

        XCTAssertEqual(result.document.sopClassUID, DicomSRDocument.basicTextSRStorageSOPClassUID)
        let sections = result.document.root.children
        XCTAssertEqual(sections.map { $0.conceptName?.codeValue }, ["121070", "55111-9"])
        XCTAssertEqual(sections[0].children.map(\.textValue), ["First finding.", "Loose text\non two lines."])
        XCTAssertEqual(sections[0].children.map { $0.conceptName?.codeValue }, ["121071", "121071"], "Findings names its items Finding")
        XCTAssertEqual(sections[1].children.first?.conceptName?.codingSchemeDesignator, "LN", "an unlisted heading names its own items")
        XCTAssertEqual(result.report.lost.map(\.source), ["structuredBody/section[2]/component", "structuredBody/section[3]"])
        XCTAssertThrowsError(try Transformer.structuredReport(from: try CDADocumentParser().parse(Data(xml.utf8)), options: .init(strict: true)))
    }

    func test_contentOutsideTheReportShape_isReportedAndRefusedInStrictMode() throws {
        let image = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "IMAGE", conceptName: Self.dcm("121080", "Best illustration of finding"))
        let date = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "DATE", conceptName: Self.dcm("111060", "Study Date"),
                                      dateValue: DicomDate("20261207"))
        let conclusion = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: Self.dcm("121077", "Conclusion"),
                                            textValue: "Named as a conclusion under Findings.")
        let local = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CODE", conceptName: Self.dcm("121071", "Finding"),
            codeValue: DicomCodedConcept(codeValue: "L-1", codingSchemeDesignator: "99LOCAL", codeMeaning: "Local finding"))
        let stray = DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: Self.dcm("121071", "Finding"), textValue: "At the root.")
        let source = Self.report(extra: [stray], findings: [image, date, conclusion, local])

        let result = try Transformer.document(from: source, header: Self.header)

        XCTAssertEqual(result.report.lost.map(\.source), ["content[4]/content[4]", "content[6]"])
        XCTAssertEqual(result.report.lost.map(\.reason), ["valueTypeNotMapped:IMAGE", "notInReportShape:CONTAINS TEXT"])
        XCTAssertEqual(result.report.changed.map(\.transformation),
                       ["valueWrittenAsNarrative", "conceptNameNotCarried", "codeSystemOIDUnknown:99LOCAL"])
        XCTAssertFalse(result.report.entries.contains { (($0.reason ?? "") + ($0.transformation ?? "")).contains("nodule") }, "reports carry paths, never values")
        let local99 = nodes(result.document, "value").first { $0[attribute: "code"] == "L-1" }
        XCTAssertEqual(local99?[attribute: "codeSystemName"], "99LOCAL")
        XCTAssertNil(local99?[attribute: "codeSystem"])
        XCTAssertThrowsError(try Transformer.document(from: source, header: Self.header, options: .init(strict: true))) { error in
            guard case CDATransformError.lossNotAllowed(let report) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(report.lostCount, 2)
        }
        let back = try Transformer.structuredReport(from: result.document).document
        XCTAssertEqual(back.root.children[3].children.last?.codeValue?.codingSchemeDesignator, "99LOCAL")
    }

    func test_inputsThatAreNotAReport_areRefused() throws {
        let untitled = DicomSRDocument(root: DicomSRContentItem(valueType: "CONTAINER"))
        XCTAssertThrowsError(try Transformer.document(from: untitled, header: Self.header)) {
            XCTAssertEqual($0 as? CDATransformError, .invalidDocument)
        }
        let nonXML = try CDADocumentParser().parse(Data("""
        <ClinicalDocument xmlns="urn:hl7-org:v3"><component><nonXMLBody><text mediaType="text/plain">x</text></nonXMLBody></component></ClinicalDocument>
        """.utf8))
        XCTAssertThrowsError(try Transformer.structuredReport(from: nonXML)) { XCTAssertEqual($0 as? CDATransformError, .invalidDocument) }
    }

    func test_patientWithoutIssuerSexOrBirthDate_usesNullFlavorsAndADeviceAuthor() throws {
        var header = Self.header
        header.patient = .init(id: "SYN-2", issuer: "Synthetic Hospital", name: "Solo")
        let root = DicomSRContentItem(valueType: "CONTAINER", conceptName: Self.title, continuityOfContent: "SEPARATE")

        let result = try Transformer.document(from: DicomSRDocument(root: root), header: header)

        let role = try XCTUnwrap(result.document.recordTargets.first?.patientRole)
        XCTAssertEqual(role.ids.first?.assigningAuthorityName, "Synthetic Hospital")
        XCTAssertEqual(role.ids.first?.node[attribute: "nullFlavor"], "UNK")
        XCTAssertNil(role.ids.first?.extension, "an identifier without a root carries no extension")
        XCTAssertTrue(result.report.lost.contains { $0.source == "header/patient/id" })
        XCTAssertThrowsError(try Transformer.document(from: DicomSRDocument(root: root), header: header, options: .init(strict: true)))
        XCTAssertEqual(nodes(result.document, "administrativeGenderCode").first?[attribute: "nullFlavor"], "UNK")
        XCTAssertEqual(nodes(result.document, "birthTime").first?[attribute: "nullFlavor"], "UNK")
        XCTAssertEqual(nodes(result.document, "softwareName").first?.textContent, "Synthetic Imaging")
        XCTAssertTrue(result.report.absent.contains { $0.target == "ClinicalDocument/author" })
    }
}
