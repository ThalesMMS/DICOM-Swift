//
//  DicomTerminologyTests.swift
//  DicomDataTests
//
//  The PS3.16 context groups and Table L-1 decoded from the generated text tables (issue #3407).
//

@testable import DicomData
import XCTest

final class DicomTerminologyTests: XCTestCase {
    /// The layout `Scripts/Dictionary/generate_terminology.py` writes, with synthetic rows.
    private let groups = [
        "@\t244\tLaterality\tLaterality\tN\t1.2.840.10008.6.1.9",
        "SCT\t24028007\tRight",
        "SCT\t7771000\tLeft",
        "@\t9001\tOuter\tOuter Group\tE\t1.2.840.10008.6.1.9001\t244,9002",
        "DCM\t113691\tIEC Body Dosimetry Phantom\t01",
        "@\t9002\tInner\tInner Group\tE\t1.2.840.10008.6.1.9002\t9001",
        "SCT\t24028007\tRight side",
        "@\t9003\tBroken\tIncludes An Unknown Group\tE\t\t77777",
        "DCM\t1\tOne",
        "@\t9004\tRule\tDefined By A Rule\tE"
    ].joined(separator: "\n")
    private let parts = "ABDOMEN\tSCT\t818981001\tAbdomen\nCHEST\tSCT\t816094009\tChest"

    private var terminology: DicomTerminology { .init(edition: "2026e", encodedContextGroups: groups, encodedBodyParts: parts) }

    func test_decode_groupsKeepKeywordExtensibilityUIDCodesAndIncludes() {
        let laterality = terminology.contextGroup(244)
        XCTAssertEqual(laterality, DicomContextGroup(cid: 244, keyword: "Laterality", name: "Laterality", isExtensible: false,
                                                     uid: "1.2.840.10008.6.1.9", codes: [
                                                        .init(scheme: "SCT", value: "24028007", meaning: "Right"),
                                                        .init(scheme: "SCT", value: "7771000", meaning: "Left")
                                                     ]))
        let outer = terminology.contextGroup(9001)
        XCTAssertEqual(outer?.isExtensible, true)
        XCTAssertEqual(outer?.includes, [244, 9002])
        XCTAssertEqual(outer?.codes, [.init(scheme: "DCM", value: "113691", meaning: "IEC Body Dosimetry Phantom", schemeVersion: "01")])
        XCTAssertEqual(terminology.contextGroups.count, 5)
        XCTAssertEqual(terminology.edition, "2026e")
    }

    func test_codesInContextGroup_resolveIncludesOnceEvenWhenTheyFormACycle() {
        XCTAssertEqual(terminology.codes(inContextGroup: 9001)?.map(\.value), ["113691", "24028007", "7771000", "24028007"])
        XCTAssertEqual(terminology.contains(scheme: "SCT", value: "7771000", inContextGroup: 9001), true)
        XCTAssertEqual(terminology.contains(scheme: "SCT", value: "0", inContextGroup: 244), false)
    }

    func test_codesInContextGroup_unknownIncludedOrRuleDefinedGroup_cannotBeEnumerated() {
        XCTAssertNil(terminology.codes(inContextGroup: 5))
        XCTAssertNil(terminology.codes(inContextGroup: 9003), "an included group that is missing leaves the set unknown")
        XCTAssertNil(terminology.contains(scheme: "DCM", value: "1", inContextGroup: 9003))
        XCTAssertNil(terminology.codes(inContextGroup: 9004), "a group without rows is defined by a rule")
    }

    func test_meaning_comesFromTheLowestGroupThatListsTheCode() {
        XCTAssertEqual(terminology.meaning(scheme: "SCT", value: "24028007"), "Right")
        XCTAssertEqual(terminology.meaning(scheme: "DCM", value: "113691"), "IEC Body Dosimetry Phantom")
        XCTAssertNil(terminology.meaning(scheme: "SCT", value: "113691"))
    }

    func test_bodyParts_mapBodyPartExaminedToItsCodeAndBack() {
        XCTAssertEqual(terminology.bodyPartCode(forBodyPartExamined: "abdomen "), .init(scheme: "SCT", value: "818981001", meaning: "Abdomen"))
        XCTAssertNil(terminology.bodyPartCode(forBodyPartExamined: "ELBOW"))
        XCTAssertEqual(terminology.bodyPartExamined(scheme: "SCT", value: "816094009"), "CHEST")
        XCTAssertNil(terminology.bodyPartExamined(scheme: "DCM", value: "816094009"))
    }

    func test_standard_decodesEveryGeneratedRowOfTheDictionaryEdition() {
        let standard = DicomTerminology.standard
        XCTAssertEqual(standard.edition, "2026e")
        XCTAssertEqual(standard.edition, DicomStandardDictionaryTable.edition)
        XCTAssertEqual(standard.contextGroups.count, 1472)
        XCTAssertEqual(standard.contextGroups.count, DicomTerminologyTables.contextGroupCount)
        XCTAssertEqual(standard.contextGroups.values.reduce(0) { $0 + $1.codes.count }, 16680)
        XCTAssertEqual(standard.bodyParts.count, 318)
        XCTAssertEqual(standard.bodyParts.count, DicomTerminologyTables.bodyPartCount)
        XCTAssertEqual(DicomTerminologyTables.sourceSHA256, "45b902865063ed86cdfbb23490ffb2eb18a3cadeda7b62a2aa1287b3f7e145f4")
    }

    func test_standard_contextGroupLookup_givesTheGroupOfPS316AndResolvesItsIncludes() throws {
        let standard = DicomTerminology.standard
        let laterality = try XCTUnwrap(standard.contextGroup(244))
        XCTAssertEqual(laterality.keyword, "Laterality")
        XCTAssertEqual(laterality.name, "Laterality")
        XCTAssertFalse(laterality.isExtensible)
        XCTAssertEqual(laterality.uid, "1.2.840.10008.6.1.37")
        XCTAssertEqual(laterality.codes, [.init(scheme: "SCT", value: "51440002", meaning: "Bilateral"),
                                          .init(scheme: "SCT", value: "66459002", meaning: "Unilateral")])
        XCTAssertEqual(laterality.includes, [247])
        // Right and Left come from the included CID 247.
        XCTAssertEqual(standard.contains(scheme: "SCT", value: "7771000", inContextGroup: 244), true)
        XCTAssertEqual(standard.contains(scheme: "SCT", value: "24028007", inContextGroup: 244), true)
        XCTAssertEqual(standard.contains(scheme: "SRT", value: "G-A101", inContextGroup: 244), false)
        XCTAssertEqual(standard.contextGroup(4031)?.keyword, "CommonAnatomicRegion")
        XCTAssertEqual(standard.contextGroup(4031)?.isExtensible, true)
        XCTAssertEqual(standard.meaning(scheme: "DCM", value: "121071"), "Finding")
        XCTAssertNil(standard.contextGroup(1))
    }

    func test_standard_groupDefinedByARule_cannotBeEnumerated() throws {
        let standard = DicomTerminology.standard
        // CID 5000 Language is defined by RFC 5646 and CID 82 by UCUM: PS3.16 lists no row.
        XCTAssertEqual(try XCTUnwrap(standard.contextGroup(5000)).codes, [])
        XCTAssertNil(standard.codes(inContextGroup: 5000))
        XCTAssertNil(standard.contains(scheme: "UCUM", value: "mm", inContextGroup: 82))
    }

    func test_standard_bodyPartMapping_followsTableL1() {
        let standard = DicomTerminology.standard
        XCTAssertEqual(standard.bodyPartCode(forBodyPartExamined: "CHEST"), .init(scheme: "SCT", value: "816094009", meaning: "Chest"))
        XCTAssertEqual(standard.bodyPartCode(forBodyPartExamined: " knee"), .init(scheme: "SCT", value: "72696002", meaning: "Knee"))
        XCTAssertEqual(standard.bodyPartCode(forBodyPartExamined: "CHESTABDPELVIS")?.value, "416775004")
        XCTAssertEqual(standard.bodyPartExamined(scheme: "SCT", value: "818981001"), "ABDOMEN")
        XCTAssertEqual(standard.bodyPartExamined(scheme: "SCT", value: "69536005"), "HEAD")
        XCTAssertNil(standard.bodyPartCode(forBodyPartExamined: "NOT A BODY PART"))
    }
}
