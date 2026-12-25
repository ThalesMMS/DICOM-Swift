//
//  DicomPartialDataSetReadTests.swift
//  DicomDataTests
//
//  Keeps what precedes a root element that cannot be read, with its tag and offset, and leaves the
//  recovering read's refusals as they were (issue #3390).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomData

final class DicomPartialDataSetReadTests: XCTestCase {
    /// A structured report without pixels: three root elements, then a Content Sequence with one item.
    private static let leading = DicomDataSet(elements: [
        .init(tag: 0x0008_0060, vr: .CS, value: .strings(["SR"])),
        .init(tag: 0x0010_0020, vr: .LO, value: .strings(["ID01"])),
        .init(tag: 0x0020_0011, vr: .IS, value: .strings(["7"]))
    ])
    private static let content = DicomDataSet(elements: [
        .init(tag: 0x0040_A730, vr: .SQ, value: .sequence([.init(dataSet: .init(elements: [
            .init(tag: 0x0040_A040, vr: .CS, value: .strings(["TEXT"])),
            .init(tag: 0x0040_A160, vr: .UT, value: .strings(["A finding described at some length."]))
        ]))]))
    ])

    func test_dataSetCutInsideAValue_keepsTheElementsBeforeWithTagAndOffset() throws {
        let leading = try DicomDataSetWriter.dataSetData(from: Self.leading)
        // (0008,103E) LO with 16 bytes declared and 5 present.
        let wire = leading + Data([0x08, 0x00, 0x3E, 0x10, 0x4C, 0x4F, 16, 0]) + Data("CHEST".utf8)

        XCTAssertThrowsError(try DicomDataSetParser.read(from: wire))
        XCTAssertThrowsError(try DicomDataSetParser.read(from: wire, mode: .recover)) { error in
            XCTAssertTrue(error is DicomSequenceValueParserError, "\(error)")
        }
        XCTAssertThrowsError(try DicomDataSetParser.dataSet(from: wire))

        let partial = try DicomDataSetParser.readPartial(from: wire)
        XCTAssertEqual(partial.dataSet, Self.leading)
        XCTAssertEqual(partial.diagnostics, [
            .init(tag: 0x0008_103E, offset: leading.count, reason: .unreadableElement, path: [.tag(0x0008_103E)])
        ])
        XCTAssertNil(partial.pixelDataHeader)
    }

    func test_dataSetCutInsideASequenceItem_leavesTheSequenceOutWhole() throws {
        let leading = try DicomDataSetWriter.dataSetData(from: Self.leading)
        let content = try DicomDataSetWriter.dataSetData(from: Self.content)
        for cut in [1, 9, 20, content.count - 1] {
            let partial = try DicomDataSetParser.readPartial(from: leading + content.prefix(cut))
            XCTAssertEqual(partial.dataSet, Self.leading, "\(cut)")
            XCTAssertEqual(partial.diagnostics.map(\.reason), [.unreadableElement], "\(cut)")
            XCTAssertEqual(partial.diagnostics.first?.offset, leading.count, "\(cut)")
            // Fewer than eight bytes do not hold an element header: no tag is reported.
            XCTAssertEqual(partial.diagnostics.first?.tag, cut < 8 ? 0xFFFF_FFFF : 0x0040_A730, "\(cut)")
        }
    }

    func test_startingAt_reportsTheOffsetInTheWholeBuffer() throws {
        let prefix = Data(repeating: 0x55, count: 132)
        let leading = try DicomDataSetWriter.dataSetData(from: Self.leading)
        let wire = prefix + leading + Data([0x08, 0x00, 0x3E, 0x10, 0x4C, 0x4F, 16, 0])
        let partial = try DicomDataSetParser.readPartial(from: wire, startingAt: prefix.count)
        XCTAssertEqual(partial.dataSet, Self.leading)
        XCTAssertEqual(partial.diagnostics.first?.offset, prefix.count + leading.count)
    }

    func test_completeDataSet_readsAsRecoveryDoes() throws {
        let wire = try DicomDataSetWriter.dataSetData(from: Self.leading) + DicomDataSetWriter.dataSetData(from: Self.content)
        let partial = try DicomDataSetParser.readPartial(from: wire)
        let recovered = try DicomDataSetParser.read(from: wire, mode: .recover)
        XCTAssertEqual(partial.dataSet, recovered.dataSet)
        XCTAssertTrue(partial.diagnostics.isEmpty)
    }

    func test_incompletePixelData_isKeptOutOfThePartialReadAndStillRefusedByRecovery() throws {
        let leading = try DicomDataSetWriter.dataSetData(from: Self.leading)
        // (7FE0,0010) OW with 64 bytes declared and 8 present.
        let wire = leading + Data([0xE0, 0x7F, 0x10, 0x00, 0x4F, 0x57, 0, 0, 64, 0, 0, 0]) + Data(repeating: 7, count: 8)

        XCTAssertThrowsError(try DicomDataSetParser.read(from: wire, mode: .recover))
        let partial = try DicomDataSetParser.readPartial(from: wire)
        XCTAssertEqual(partial.dataSet, Self.leading)
        XCTAssertEqual(partial.diagnostics, [
            .init(tag: 0x7FE0_0010, offset: leading.count, reason: .unreadableElement, path: [.tag(0x7FE0_0010)])
        ])
        XCTAssertNil(partial.pixelDataHeader, "an incomplete Pixel Data value is not evidence of pixels")
    }

    func test_limitsAndDiagnosticBudget_stayEffective() throws {
        let wire = try DicomDataSetWriter.dataSetData(from: Self.leading) + Data([0x08, 0x00, 0x3E, 0x10, 0x4C, 0x4F, 16, 0])
        let limits = DicomDataSetParseLimits(maximumSequenceDepth: 4, maximumElementCount: 2, maximumItemCount: 4)
        XCTAssertThrowsError(try DicomDataSetParser.readPartial(from: wire, limits: limits)) { error in
            XCTAssertEqual(error as? DicomDataSetParseError, .maximumElementCountExceeded(limit: 2))
        }
        XCTAssertThrowsError(try DicomDataSetParser.readPartial(from: wire, maximumDiagnostics: 0)) { error in
            XCTAssertEqual((error as? DicomDataSetReadResult.Diagnostic)?.reason, .unreadableElement)
        }
    }

    @MainActor
    func test_part10Source_keepsThePartialDataSetOnlyWhenAsked() async throws {
        let complete = try DicomDataSetWriter.dataSetData(from: Self.leading) + DicomDataSetWriter.dataSetData(from: Self.content)
        let part10 = try DicomDataSetWriter.part10Data(fromEncodedDataSet: complete,
            transferSyntax: .explicitVRLittleEndian, mediaStorageSOPClassUID: "1.2.840.10008.5.1.4.1.1.88.11",
            mediaStorageSOPInstanceUID: "2.25.3390001")
        let dataSetOffset = part10.count - complete.count
        let contentOffset = dataSetOffset + (try DicomDataSetWriter.dataSetData(from: Self.leading)).count
        let cut = Data(part10.dropLast(10))

        for mode in [DicomDataSetReadMode.strict, .recover] {
            do {
                _ = try await DicomSourceMetadata.readPart10(from: DicomByteSource(data: cut), mode: mode)
                XCTFail("a cut source was read whole")
            } catch {
                XCTAssertTrue(error is DicomSequenceValueParserError, "\(error)")
            }
        }
        let partial = try await DicomSourceMetadata.readPart10(from: DicomByteSource(data: cut), mode: .recover,
                                                               keepsPartialDataSet: true)
        XCTAssertEqual(partial.dataSet, Self.leading)
        XCTAssertEqual(partial.unreadableElementSourceOffset, contentOffset)
        XCTAssertEqual(partial.dataSetDiagnostics.map(\.reason), [.unreadableElement])
        XCTAssertEqual(partial.dataSetDiagnostics.first?.tag, 0x0040_A730)
        XCTAssertNil(partial.pixelDataRange)

        let whole = try await DicomSourceMetadata.readPart10(from: DicomByteSource(data: part10), mode: .recover,
                                                             keepsPartialDataSet: true)
        XCTAssertNil(whole.unreadableElementSourceOffset)
        XCTAssertTrue(whole.dataSetDiagnostics.isEmpty)
        XCTAssertNotNil(whole.dataSet[0x0040_A730])
    }
}
