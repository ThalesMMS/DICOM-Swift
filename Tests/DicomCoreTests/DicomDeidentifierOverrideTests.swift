//
//  DicomDeidentifierOverrideTests.swift
//  DicomCoreTests
//
//  Per-attribute overrides of the de-identifier: HMAC pseudonyms under the session key, date shift and UID
//  replacement, and the planned action of a tag with its origin (issue #3409).
//

import DicomCore
import DicomData
import Foundation
import XCTest

final class DicomDeidentifierOverrideTests: XCTestCase {
    private let fixture = DicomDeidentifierTests()
    private let key = Data(repeating: 0x5A, count: 32)

    private func reopen(_ data: Data) throws -> DicomDataSet { try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: data)) }

    // MARK: - Pseudonym

    func test_replaceWithHash_sameKeyAcrossSessions_givesTheSamePseudonym() throws {
        let profile = DicomDeidentificationProfile(overrides: [0x00100020: .replace("PSN-{hash}"), 0x00080050: .replace("{hash:8}")])
        let source = try fixture.instance(uid: "2.25.34090001")
        let (first, report) = try DicomDeidentifier(profile: profile, session: .init(pseudonymKey: key)).apply(source)
        let (second, _) = try DicomDeidentifier(profile: profile, session: .init(pseudonymKey: key)).apply(try fixture.instance(uid: "2.25.34090002"))
        let (other, _) = try DicomDeidentifier(profile: profile, session: .init()).apply(source)

        let patientID = try XCTUnwrap(try reopen(first)[0x00100020]?.stringValue)
        XCTAssertEqual(patientID.count, 4 + 16)
        XCTAssertTrue(patientID.hasPrefix("PSN-"))
        XCTAssertTrue(patientID.dropFirst(4).allSatisfy { $0.isHexDigit })
        XCTAssertEqual(try reopen(first)[0x00080050]?.stringValue?.count, 8)
        XCTAssertEqual(try reopen(second)[0x00100020]?.stringValue, patientID, "another export of the same patient under the same key")
        XCTAssertNotEqual(try reopen(other)[0x00100020]?.stringValue, patientID, "a different key gives a different pseudonym")
        XCTAssertFalse(DicomDeidentifierTests.flatten(try reopen(first)).contains("SENT-ID-77"))
        XCTAssertEqual(report.classification, .deidentifiedPerProfile, "a pseudonym does not retain the original value")
    }

    func test_pseudonym_digitsAreClampedAndPaddingIsIgnored() {
        let session = DicomDeidentificationSession(pseudonymKey: key)
        XCTAssertEqual(session.pseudonym(for: "ABC", digits: 1).count, 4)
        XCTAssertEqual(session.pseudonym(for: "ABC", digits: 200).count, 64)
        XCTAssertEqual(session.pseudonym(for: "ABC "), session.pseudonym(for: "ABC"))
        XCTAssertNotEqual(session.pseudonym(for: "ABC"), session.pseudonym(for: "ABD"))
        XCTAssertEqual(session.pseudonymized("plain", original: "ABC"), "plain")
        XCTAssertEqual(session.pseudonymized("{hash:4}-{hash:4}", original: "ABC"), "\(session.pseudonym(for: "ABC", digits: 4))-\(session.pseudonym(for: "ABC", digits: 4))")
    }

    func test_reversalKey_roundTripKeepsThePseudonymKey() throws {
        let session = DicomDeidentificationSession(pseudonymKey: key)
        let encoded = try JSONEncoder().encode(session.reversalKey())
        let resumed = DicomDeidentificationSession(reversalKey: try JSONDecoder().decode(DicomDeidentificationSession.ReversalKey.self, from: encoded))
        XCTAssertEqual(resumed.pseudonym(for: "SENT-ID-77"), session.pseudonym(for: "SENT-ID-77"))
        XCTAssertNotEqual(DicomDeidentificationSession().pseudonymKey, DicomDeidentificationSession().pseudonymKey)
    }

    // MARK: - Date shift

    func test_shiftDateOverride_withoutTheDatesOption_shiftsAndReportsIncomplete() throws {
        let profile = DicomDeidentificationProfile(overrides: [0x00080020: .shiftDate, 0x0008002A: .shiftDate, 0x00100020: .shiftDate])
        let (data, report) = try DicomDeidentifier(profile: profile, session: .init(dateShiftDays: -100)).apply(try fixture.instance(uid: "2.25.34090003"))
        let output = try reopen(data)
        XCTAssertEqual(output[0x00080020]?.stringValue, "20231007")
        XCTAssertEqual(output[0x0008002A]?.stringValue, "20231007101530+0100")
        XCTAssertEqual(output[0x00100020]?.stringValue, "SENT-ID-77", "a value that is not a date is kept")
        XCTAssertFalse(["20240115", "20231007"].contains(output[0x00080023]?.stringValue ?? ""), "dates without an override still follow the profile")
        XCTAssertEqual(report.dateShiftDays, -100)
        XCTAssertEqual(report.classification, .incomplete)
        XCTAssertTrue(report.findings.contains { $0.kind == .profileActionOverridden && $0.path == "(0008,0020)" })
        XCTAssertEqual(output[0x00120062]?.stringValue, "NO")
    }

    func test_shiftDateOverride_underModifiedDates_staysWithinTheProfile() throws {
        let profile = DicomDeidentificationProfile(options: [.retainLongitudinalModifiedDates], overrides: [0x00080020: .shiftDate])
        let (data, report) = try DicomDeidentifier(profile: profile, session: .init(dateShiftDays: -100)).apply(try fixture.instance(uid: "2.25.34090004"))
        XCTAssertEqual(try reopen(data)[0x00080020]?.stringValue, "20231007")
        XCTAssertFalse(report.findings.contains { $0.kind == .profileActionOverridden })
    }

    // MARK: - UID replacement

    func test_replaceUIDOverride_underRetainUIDs_remapsOnlyThatAttributeConsistently() throws {
        let profile = DicomDeidentificationProfile(options: [.retainUIDs], overrides: [0x0020000E: .replaceUID, 0x00200011: .replaceUID])
        let deidentifier = try DicomDeidentifier(profile: profile, session: .init())
        let (first, report) = try deidentifier.apply(try fixture.instance(uid: "2.25.34090005"))
        let (second, _) = try deidentifier.apply(try fixture.instance(uid: "2.25.34090006"))
        let output = try reopen(first)
        let series = try XCTUnwrap(output[0x0020000E]?.stringValue)
        XCTAssertNotEqual(series, "2.25.23349002")
        XCTAssertTrue(series.hasPrefix("2.25."))
        XCTAssertEqual(try reopen(second)[0x0020000E]?.stringValue, series, "the session maps the series once for the cohort")
        XCTAssertEqual(output[0x0020000D]?.stringValue, "2.25.23349001", "Retain UIDs still keeps the others")
        XCTAssertEqual(output[0x00080018]?.stringValue, "2.25.34090005")
        XCTAssertEqual(output[0x00200011]?.stringValue, "0", "a value that is not a UID receives a dummy")
        XCTAssertEqual(report.uidReplacements, ["2.25.23349002": series])
        XCTAssertEqual(report.classification, .deidentifiedPerProfile)
    }

    func test_replaceUIDOverride_underRetainUIDs_uidRetainedInAnotherAttribute_isWritten() throws {
        let profile = DicomDeidentificationProfile(options: [.retainUIDs], overrides: [0x0020000E: .replaceUID])
        let source = try fixture.instance(uid: "2.25.34300001", references: "2.25.23349002")
        let (data, report) = try DicomDeidentifier(profile: profile, session: .init()).apply(source)
        let output = try reopen(data)
        XCTAssertNotEqual(output[0x0020000E]?.stringValue, "2.25.23349002")
        XCTAssertEqual(output.sequenceItems(for: 0x00081140).first?.dataSet[0x00081155]?.stringValue, "2.25.23349002",
                       "Retain UIDs keeps the reference the caller did not override")
        XCTAssertEqual(report.uidReplacements.keys.sorted(), ["2.25.23349002"])
    }

    // MARK: - Private attributes by creator

    func test_privateOverride_addressedByCreator_appliesInTheBlockTheFileReserves() throws {
        let attribute = DicomDeidentificationProfile.PrivateAttribute(group: 0x7053, creator: " philips pet private group", element: 0x99)
        let profile = DicomDeidentificationProfile(privateOverrides: [attribute: .replace("REVIEWED")])
        let (data, _) = try DicomDeidentifier(profile: profile, session: .init()).apply(try fixture.instance(uid: "2.25.34300002"))
        let output = try reopen(data)
        XCTAssertEqual(output[0x70531099]?.stringValue, "REVIEWED")
        XCTAssertEqual(output[0x70530010]?.stringValue, "Philips PET Private Group", "the creator of a retained element stays")
        XCTAssertNil(output[0x70531000], "the other elements of the block follow the profile")
    }

    func test_privateOverride_forAnotherCreator_leavesTheProfileAction() throws {
        let attribute = DicomDeidentificationProfile.PrivateAttribute(group: 0x7053, creator: "Another Creator", element: 0x99)
        let profile = DicomDeidentificationProfile(privateOverrides: [attribute: .keep])
        let (data, _) = try DicomDeidentifier(profile: profile, session: .init()).apply(try fixture.instance(uid: "2.25.34300003"))
        XCTAssertNil(try reopen(data)[0x70531099])
    }

    // MARK: - Planned action

    func test_plannedAction_reportsTheActionAndItsOrigin() throws {
        let table = DicomDeidentificationTable.standard
        let profile = DicomDeidentificationProfile(options: [.retainUIDs], overrides: [0x00100020: .replace("{hash}")])
        let deidentifier = try DicomDeidentifier(profile: profile, session: .init())

        let overridden = deidentifier.plannedAction(forTag: 0x00100020)
        XCTAssertEqual(overridden.origin, .override)
        XCTAssertEqual(overridden.override, .replace("{hash}"))
        XCTAssertEqual(overridden.action, table.entry(forTag: 0x00100020)?.basic, "what the profile would do without the override")

        let name = deidentifier.plannedAction(forTag: 0x00100010)
        XCTAssertEqual(name, .init(action: try XCTUnwrap(table.entry(forTag: 0x00100010)?.basic), override: nil, origin: .basicProfile))
        XCTAssertEqual(deidentifier.plannedAction(forTag: 0x0020000D), .init(action: .keep, override: nil, origin: .option(.retainUIDs)))
        XCTAssertEqual(try DicomDeidentifier(profile: .basic, session: .init()).plannedAction(forTag: 0x0020000D).origin, .basicProfile)
        XCTAssertEqual(deidentifier.plannedAction(forTag: 0x00280010), .init(action: .keep, override: nil, origin: .structural))
        XCTAssertEqual(deidentifier.plannedAction(forTag: 0x00091001), .init(action: .remove, override: nil, origin: .privatePolicy))
        XCTAssertEqual(try DicomDeidentifier(profile: .init(keepsUnlistedPrivateElements: true), session: .init()).plannedAction(forTag: 0x00091001).action, .keep)
        XCTAssertNil(table.entry(forTag: 0x00980010))
        XCTAssertEqual(deidentifier.plannedAction(forTag: 0x00980010), .init(action: .keep, override: nil, origin: .notListed))
        XCTAssertEqual(deidentifier.plannedAction(forTag: 0x00980010, vr: .DA), .init(action: .remove, override: nil, origin: .unlistedTemporalPolicy))
    }

    func test_plannedAction_matchesWhatTheRewriteDoes() throws {
        let profile = DicomDeidentificationProfile(options: [.retainUIDs, .retainLongitudinalModifiedDates, .cleanDescriptors])
        let deidentifier = try DicomDeidentifier(profile: profile, session: .init())
        let source = try reopen(try fixture.instance(uid: "2.25.34090007"))
        for element in source.elements where element.group.isMultiple(of: 2) && element.group != 0x0002 {
            let planned = deidentifier.plannedAction(forTag: element.tag)
            guard planned.origin != .structural, let entry = deidentifier.table.entry(forTag: element.tag) else { continue }
            XCTAssertEqual(planned.action, entry.action(with: profile.options), String(format: "%08X", element.tag))
        }
    }
}
