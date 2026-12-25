//
//  DicomGeneratedIODRulesTests.swift
//  DicomDataTests
//
//  Checks the generated PS3.3 tables and the rules read from them on SOP Classes that have no
//  hand-written module rules (Isis issue #3392).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomData

final class DicomGeneratedIODRulesTests: XCTestCase {
    private let rawData = "1.2.840.10008.5.1.4.1.1.66"
    private let nuclearMedicine = "1.2.840.10008.5.1.4.1.1.20"

    func test_packagedTable_coversTheStorageSOPClassesOfTheDictionaryEdition() throws {
        let table = try DicomIODTable.loadStandard()
        XCTAssertEqual(table.edition, "2026e")
        XCTAssertEqual(table.sopClasses.count, 182)
        XCTAssertEqual(table.iod(forSOPClassUID: rawData)?.section, "A.37.3")
        XCTAssertEqual(table.iod(forSOPClassUID: nuclearMedicine)?.iod.name, "Nuclear Medicine Image IOD Module Table")
        XCTAssertNil(table.iod(forSOPClassUID: "1.2.840.10008.1.3.10"), "Media Storage Directory is not a composite IOD")
        XCTAssertNil(table.iod(forSOPClassUID: "1.2.840.10008.1.1"))
        for (uid, section) in table.sopClasses {
            let iod = try XCTUnwrap(table.iods[section], uid)
            XCTAssertTrue(iod.modules.contains { $0.section == "C.12.1" && $0.usage == .mandatory }, uid)
            for module in iod.modules {
                if let identifier = module.table { XCTAssertNotNil(table.tables[identifier], identifier) }
            }
            XCTAssertNotNil(DicomGeneratedIODRules.validate(.init(), sopClassUID: uid))
        }
        for attributes in table.tables.values {
            for case .include(let included, _, _) in attributes.entries {
                XCTAssertNotNil(table.tables[included], included)
            }
        }
    }

    func test_rules_keepOnlyWhatTheTablesStateWithoutACondition() throws {
        let table = try DicomIODTable.decode(Data("""
        {"edition":"test","sopClasses":{},"iods":{},"tables":{
          "M":{"name":"Module","entries":["00100010/0/2","00100020/0/1C","@Macro/0","@Macro/0/c","00081115/0/3",
               "0020000E/1/1","@Macro/1","00081140/0/1","@Self/1"]},
          "Macro":{"name":"Macro","entries":["00080100/0/1","00080104/0/3"]},
          "Self":{"name":"Self","entries":["00081150/0/1","00081199/0/3","@Self/1"]},
          "Twice":{"name":"Twice","entries":["00080100/0/3","@Macro/0","00080060/0/1"]}}}
        """.utf8))
        let rules = table.rules(forTable: "M")
        // Type 1C alone, Type 3 without items and the conditional inclusion state nothing.
        XCTAssertEqual(rules.map(\.tag), [0x00100010, 0x00080100, 0x00081115, 0x00081140])
        XCTAssertEqual(rules.map(\.requirement), [.type2, .type1, .type2C, .type1])
        // The optional Sequence only constrains the items it has.
        XCTAssertEqual(rules[2].itemRules.map(\.tag), [0x0020000E, 0x00080100])
        XCTAssertTrue(rules[2].mayBePresentOtherwise)
        // A table that includes itself stops at the cycle.
        XCTAssertEqual(rules[3].itemRules.map(\.tag), [0x00081150])
        // A tag printed twice at one level is not applied.
        XCTAssertEqual(table.rules(forTable: "Twice").map(\.tag), [0x00080060])
        XCTAssertTrue(table.rules(forTable: "absent").isEmpty)
        XCTAssertThrowsError(try DicomIODTable.decode(Data(#"{"edition":"x","sopClasses":{},"iods":{},"tables":{"T":{"name":"T","entries":["0010/0/1"]}}}"#.utf8)))
    }

    func test_rawData_completeInstanceHasNoErrorAndStaysIncompleteAsGenerated() throws {
        let report = try XCTUnwrap(DicomGeneratedIODRules.validate(rawDataInstance(), sopClassUID: rawData))
        XCTAssertEqual(report.diagnostics.count, 1, "\(report.diagnostics)")
        let marker = try XCTUnwrap(report.diagnostics.first)
        XCTAssertEqual(marker.code, .generatedModuleRule)
        XCTAssertEqual(marker.severity, .limitation)
        XCTAssertEqual(marker.path, [.tag(0x00080016)])
        XCTAssertEqual(marker.detail, "generated from PS3.3 2026e, A.37.3 Raw Data IOD Module Table: Types 1 and 2 of 7 of 7 "
            + "mandatory modules (14 modules in the IOD); conditions and usage C or U not evaluated")
        XCTAssertEqual(report[.attributes], .incomplete)
    }

    func test_rawData_missingAndEmptyRequirementsNameTheirGeneratedTable() throws {
        let broken = rawDataInstance().removing(0x00089123).setting(text(0x00080060, "", .CS)).removing(0x00100010)
        let report = try XCTUnwrap(DicomGeneratedIODRules.validate(broken, sopClassUID: rawData))
        XCTAssertEqual(report[.attributes], .failed)
        let errors = report.diagnostics.filter { $0.severity == .error }
        XCTAssertEqual(errors.count, 3, "\(errors)")
        XCTAssertTrue([0x00089123, 0x00080060, 0x00100010].allSatisfy { tag in errors.contains { $0.path == [.tag(tag)] } })
        let creator = try XCTUnwrap(errors.first { $0.path == [.tag(0x00089123)] })
        XCTAssertEqual(creator.code, .requiredAttributeMissing)
        XCTAssertEqual(creator.requirement, .type1)
        XCTAssertEqual(creator.detail, "generated from PS3.3 2026e, Table C.19-1 (Raw Data Module)")
        XCTAssertEqual(errors.first { $0.path == [.tag(0x00080060)] }?.code, .requiredValueEmpty)
        XCTAssertEqual(errors.first { $0.path == [.tag(0x00100010)] }?.requirement, .type2)
        XCTAssertTrue(errors.allSatisfy { $0.detail?.hasPrefix("generated from PS3.3 2026e, Table ") == true })
    }

    func test_rawData_optionalSequenceIsCheckedOnlyInTheItemsItHas() throws {
        // Referenced Instance Sequence (0008,114A) is Type 3 with Type 1 references and a Type 1 purpose code.
        let empty = rawDataInstance().setting(.init(tag: 0x0008114A, vr: .SQ, value: .sequence([])))
        XCTAssertFalse(try XCTUnwrap(DicomGeneratedIODRules.validate(empty, sopClassUID: rawData)).diagnostics.contains { $0.severity == .error })
        let item = DicomDataSet(elements: [text(0x00081150, rawData, .UI)])
        let partial = rawDataInstance().setting(.init(tag: 0x0008114A, vr: .SQ, value: .sequence([.init(dataSet: item)])))
        let errors = try XCTUnwrap(DicomGeneratedIODRules.validate(partial, sopClassUID: rawData)).diagnostics.filter { $0.severity == .error }
        XCTAssertEqual(errors.count, 2, "\(errors)")
        XCTAssertTrue([0x00081155, 0x0040A170].allSatisfy { tag in errors.contains { $0.path == [.tag(0x0008114A), .item(0), .tag(tag)] } })
    }

    func test_nuclearMedicine_conditionalRequirementsAndModulesAreNotJudged() throws {
        let report = try XCTUnwrap(DicomGeneratedIODRules.validate(rawDataInstance(), sopClassUID: nuclearMedicine))
        let tags = Set(report.diagnostics.filter { $0.severity == .error }.compactMap { diagnostic -> Int? in
            if case .tag(let tag) = diagnostic.path.first { return tag } else { return nil }
        })
        // Types 1 and 2 of mandatory modules: Image Type, Number of Frames, Counts Accumulated, Energy Window Information.
        XCTAssertTrue(tags.isSuperset(of: [0x00080008, 0x00280008, 0x00180070, 0x00540012]))
        // Type 1C/2C (Pixel Data, Patient Orientation, Energy Window Vector) and NM Tomo Acquisition (usage C) are not.
        XCTAssertTrue(tags.isDisjoint(with: [0x7FE00010, 0x00200020, 0x00540010, 0x00540202]))
        XCTAssertFalse(report.diagnostics.contains { $0.code == .conditionUndetermined || $0.code == .conditionalAttributeForbidden })
    }

    func test_unknownSOPClassAndWorkBudget_areExplicit() throws {
        XCTAssertNil(DicomGeneratedIODRules.validate(rawDataInstance(), sopClassUID: "2.25.3392"))
        let limited = try XCTUnwrap(DicomGeneratedIODRules.validate(rawDataInstance(), sopClassUID: rawData,
                                                                    limits: .init(maximumRuleEvaluations: 3)))
        XCTAssertTrue(limited.diagnostics.contains { $0.code == .evaluationLimitReached })
        XCTAssertTrue(limited.diagnostics.contains { $0.code == .generatedModuleRule })
        XCTAssertFalse(limited.diagnostics.contains { $0.severity == .error })
    }

    private func rawDataInstance() -> DicomDataSet {
        .init(elements: [
            text(0x00080016, rawData, .UI), text(0x00080018, "2.25.33921", .UI),
            text(0x00100010, "", .PN), text(0x00100020, "", .LO), text(0x00100030, "", .DA), text(0x00100040, "", .CS),
            text(0x0020000D, "2.25.33922", .UI), text(0x00080020, "", .DA), text(0x00080030, "", .TM),
            text(0x00080090, "", .PN), text(0x00200010, "", .SH), text(0x00080050, "", .SH),
            text(0x00080060, "OT", .CS), text(0x0020000E, "2.25.33923", .UI), text(0x00200011, "", .IS),
            text(0x00080070, "", .LO),
            .init(tag: 0x00400555, vr: .SQ, value: .sequence([])),
            text(0x00200013, "", .IS), text(0x00080023, "20261207", .DA), text(0x00080033, "120000", .TM),
            text(0x00089123, "2.25.33924", .UI)
        ])
    }

    private func text(_ tag: Int, _ value: String, _ vr: DicomVR) -> DicomDataElement {
        .init(tag: tag, vr: vr, value: .strings([value]))
    }
}
