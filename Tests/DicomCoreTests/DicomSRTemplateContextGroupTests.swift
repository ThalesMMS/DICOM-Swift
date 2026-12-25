//
//  DicomSRTemplateContextGroupTests.swift
//  DicomCoreTests
//
//  The SR template validator reads the value sets of its context group rows from the PS3.16 terminology
//  tables (issue #3407).
//

import DicomCore
import XCTest

final class DicomSRTemplateContextGroupTests: XCTestCase {
    private typealias Kind = DicomSRTemplateDiagnostic.Kind

    private let terminology = DicomTerminology(edition: "test", contextGroups: [
        .init(cid: 244, keyword: "Laterality", name: "Laterality", isExtensible: false, codes: [
            .init(scheme: "SCT", value: "24028007", meaning: "Right"), .init(scheme: "SCT", value: "7771000", meaning: "Left")
        ]),
        .init(cid: 82, keyword: "Units", name: "Units", isExtensible: true, codes: [.init(scheme: "UCUM", value: "mm", meaning: "mm")]),
        .init(cid: 9000, keyword: "Names", name: "Names", isExtensible: true, codes: [.init(scheme: "DCM", value: "121071", meaning: "Finding")])
    ])
    private let laterality = DicomCodedConcept(codeValue: "272741003", codingSchemeDesignator: "SCT", codeMeaning: "Laterality")

    private func validate(_ item: DicomSRContentItem, _ row: DicomSRTemplateRow, terminology: DicomTerminology? = nil) -> DicomSRTemplateValidationResult {
        let document = DicomSRDocument(root: .init(valueType: "CONTAINER", children: [item]))
        return DicomSRTemplateValidator.validate(document, definition: .init(identifier: "TEST", rows: [row]), terminology: terminology ?? self.terminology)
    }

    private func code(_ value: String, in cid: String) -> (DicomSRContentItem, DicomSRTemplateRow) {
        (DicomSRContentItem(relationshipType: "HAS CONCEPT MOD", valueType: "CODE", conceptName: laterality,
                            codeValue: .init(codeValue: value, codingSchemeDesignator: "SCT")),
         DicomSRTemplateRow(id: "1", relationship: "HAS CONCEPT MOD", valueType: .value("CODE"), concept: .enumerated(laterality),
                            requirement: .mandatory, valueSet: .contextGroup(cid)))
    }

    func test_codeValue_listedInTheContextGroup_isCheckedWithoutDiagnostics() {
        let (item, row) = code("7771000", in: "244")
        let result = validate(item, row)
        XCTAssertEqual(result.limitations, [])
        XCTAssertEqual(result.informational, [])
        XCTAssertEqual(result.errors, [])
    }

    func test_codeValue_outsideTheContextGroup_isReportedAsInformation() {
        let (item, row) = code("51440002", in: "244")
        let result = validate(item, row)
        XCTAssertEqual(result.informational.map(\.kind), [Kind.contextGroupValueNotListed])
        XCTAssertEqual(result.limitations, [])
        XCTAssertEqual(result.errors, [], "the rows do not tell a defined group from a baseline one")
    }

    func test_contextGroup_absentFromTheTable_staysALimitation() {
        let (item, row) = code("7771000", in: "244")
        XCTAssertEqual(validate(item, row, terminology: .init(edition: "", contextGroups: [])).limitations.map(\.kind), [Kind.contextGroupNotChecked])
        let (other, otherRow) = code("7771000", in: "6147")
        XCTAssertEqual(validate(other, otherRow).limitations.map(\.kind), [Kind.contextGroupNotChecked])
    }

    func test_numericUnitsAndConceptNames_areReadFromTheirContextGroups() {
        let row = DicomSRTemplateRow(id: "1", relationship: "CONTAINS", valueType: .value("NUM"), concept: .contextGroup("9000"),
                                     requirement: .mandatory, valueSet: .contextGroup("82"))
        func num(_ concept: String, _ unit: String) -> DicomSRContentItem {
            .init(relationshipType: "CONTAINS", valueType: "NUM", conceptName: .init(codeValue: concept, codingSchemeDesignator: "DCM"),
                  numericValue: 1, measurementUnits: .init(codeValue: unit, codingSchemeDesignator: "UCUM"))
        }
        XCTAssertEqual(validate(num("121071", "mm"), row).informational, [])
        XCTAssertEqual(validate(num("121071", "mm"), row).limitations, [])
        XCTAssertEqual(validate(num("121071", "cm"), row).informational.map(\.kind), [Kind.contextGroupValueNotListed])
        XCTAssertEqual(validate(num("999999", "cm"), row).informational.map(\.kind), [Kind.contextGroupValueNotListed, .contextGroupValueNotListed])
    }
}
