//
//  DicomPixelEditorSafetyTests.swift
//  DicomCoreTests
//
//  Checks that partial redaction preserves burned-in annotation status for de-identification
//  decisions.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomPixelEditorSafetyTests: XCTestCase {
    func test_partialRedaction_preservesBurnedInStatusAndDeidentificationChecks() throws {
        for status: String? in ["YES", "NO", nil] {
            var source = try CLIParityLibraryTests.gray16(frames: 2)
            source = DicomDataSet(elements: source.elements.filter { $0.tag != 0x0028_0301 })
            if let status { source.set(.init(tag: 0x0028_0301, vr: .CS, value: .strings([status]))) }
            let data = try CLIParityLibraryTests.part10(source)
            let edit = DicomPixelEdit(region: .init(x: 0, y: 0, width: 1, height: 1), sample: 0, frames: [0])
            let output = try DicomPixelEditor.apply(edit, part10: data)
            XCTAssertEqual(output.dataSet.string(for: 0x0028_0301), status)
            let reader = DicomDecodedFrameReader(decoder: try DCMDecoder(data: output.fileData))
            guard case .gray16(let untouched) = try reader.frame(at: 1).pixels else { return XCTFail("expected native frame") }
            XCTAssertEqual(Array(untouched), Array(100...111).map(UInt16.init))
            if status != "NO" {
                let deidentifier = try DicomDeidentifier(profile: .init(unknownBurnedInPolicy: .reject), session: .init())
                XCTAssertThrowsError(try deidentifier.apply(output.fileData))
            }
        }
    }

    /// Issue #4572: a sequence with an item longer than what is left of it was written empty in the edited object.
    func test_aDamagedSequence_refusesTheEditNamingItsTag() throws {
        var source = try CLIParityLibraryTests.gray16(frames: 2)
        source.set(.init(tag: 0x0008_1140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            .init(tag: 0x0008_1155, vr: .UI, value: .strings(["2.25.45720001"]))
        ]))])))
        let whole = try CLIParityLibraryTests.part10(source)
        let edit = DicomPixelEdit(region: .init(x: 0, y: 0, width: 1, height: 1), sample: 0, frames: [0])
        XCTAssertEqual(try DicomPixelEditor.apply(edit, part10: whole).dataSet.sequenceItems(for: 0x0008_1140).count, 1)

        let damaged = try DicomPart10RewriterTests.damagingFirstItem(of: whole)
        XCTAssertThrowsError(try DicomPixelEditor.apply(edit, part10: damaged)) {
            XCTAssertEqual($0 as? DicomPart10RewriteError, .unreadableSequence(tag: 0x0008_1140))
        }
        XCTAssertThrowsError(try DicomPixelEditor.plan(edit, part10: damaged))
    }
}
