//
//  SiemensCSAScrubberTests.swift
//  DicomCoreTests
//
//  #3329: Siemens CSA headers kept by a de-identification are scrubbed of the bytes their writer left
//  uninitialised, and a header that cannot be walked is removed.
//

import DicomCore
import Foundation
import XCTest

/// #3329: Siemens CSA headers kept by a de-identification are scrubbed, and an unparseable one is removed.
final class SiemensCSAScrubberTests: XCTestCase {
    private static let creatorTag = 0x0029_0010, imageHeaderTag = 0x0029_1010, seriesHeaderTag = 0x0029_1020

    func test_scrub_clearsLeftoverBytesAndKeepsTheValues() throws {
        let clean = Self.header(signature: true)
        let dirty = Self.withLeftovers(clean, start: 16)
        XCTAssertEqual(SiemensCSAParser.parse(dirty), SiemensCSAParser.parse(clean), "the leftovers are invisible to a reader")
        let scrubbed = try XCTUnwrap(SiemensCSAScrubber.scrub(dirty))
        XCTAssertEqual(scrubbed.data, clean)
        XCTAssertEqual(scrubbed.clearedByteCount, "Doe^Jane".count + 1 + "Jane".count + 1)
        XCTAssertEqual(SiemensCSAScrubber.scrub(clean)?.clearedByteCount, 0)
    }

    func test_scrub_readsItemLengthsOfTheLayoutWithoutSignature() throws {
        let clean = Self.header(signature: false)
        let dirty = Self.withLeftovers(clean, start: 8)
        let scrubbed = try XCTUnwrap(SiemensCSAScrubber.scrub(dirty))
        XCTAssertEqual(scrubbed.data, clean)
        XCTAssertEqual(scrubbed.clearedByteCount, "Doe^Jane".count + 1 + "Jane".count + 1)
    }

    func test_scrub_refusesBlobsItCannotWalk() {
        var truncated = Self.header(signature: true)
        truncated.removeLast(12)
        var badMarker = Self.header(signature: true)
        badMarker[12] = 5
        for blob in [Data("!INTERFILE\npatient name:=Doe^Jane\n".utf8), Data(count: 32), truncated, badMarker, Data("SV10".utf8)] {
            XCTAssertNil(SiemensCSAScrubber.scrub(blob))
        }
    }

    func test_deidentifier_scrubsAParseableHeaderAndRemovesAnUnparseableOne() throws {
        let clean = Self.header(signature: true)
        let source = try Self.instance(imageHeader: Self.withLeftovers(clean, start: 16),
                                       seriesHeader: Data("!INTERFILE\npatient name:=Doe^Jane\n".utf8))
        let deidentifier = try DicomDeidentifier(profile: .init(keepsUnlistedPrivateElements: true),
                                                session: DicomDeidentificationSession())
        let (data, report) = try deidentifier.apply(source)
        let output = try DCMDecoder(data: data).dataSet

        XCTAssertEqual(output[Self.imageHeaderTag]?.bytesValue, clean)
        XCTAssertNil(output[Self.seriesHeaderTag])
        XCTAssertEqual(output[Self.creatorTag]?.stringValue, "SIEMENS CSA HEADER")
        XCTAssertNil(data.range(of: Data("Doe^Jane".utf8)))
        let findings = Dictionary(grouping: report.findings, by: \.path)
        XCTAssertEqual(findings["(0029,1010)"]?.map(\.kind), [.csaHeaderScrubbed])
        XCTAssertEqual(findings["(0029,1020)"]?.map(\.kind), [.csaHeaderRemoved])
        XCTAssertEqual(report.actions.first { $0.tag == Self.seriesHeaderTag }?.disposition, .removed)
        XCTAssertEqual(report.actions.first { $0.tag == Self.imageHeaderTag }?.disposition, .changed)
        XCTAssertEqual(report.classification, .incomplete)
    }

    func test_deidentifier_defaultProfileStillRemovesTheHeaders() throws {
        let source = try Self.instance(imageHeader: Self.header(signature: true), seriesHeader: Self.header(signature: true))
        let deidentifier = try DicomDeidentifier(profile: .init(), session: DicomDeidentificationSession())
        let (data, report) = try deidentifier.apply(source)
        let output = try DCMDecoder(data: data).dataSet
        XCTAssertNil(output[Self.imageHeaderTag])
        XCTAssertNil(output[Self.seriesHeaderTag])
        XCTAssertFalse(report.findings.contains { $0.kind == .csaHeaderScrubbed || $0.kind == .csaHeaderRemoved })
    }

    // MARK: - Fixtures

    /// Two elements: "PatientLeftover" (one 7-byte item "ab" and NULs, then one pad byte) and "B_value" ("1200").
    private static func header(signature: Bool) -> Data {
        var data = signature ? Data("SV10".utf8) + Data([4, 3, 2, 1]) : Data()
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func padded(_ text: String, _ length: Int) { data.append(Data(text.utf8) + Data(count: length - text.utf8.count)) }
        let elements: [(name: String, vr: String, items: [Data])] = [
            ("PatientLeftover", "LO", [Data("ab".utf8) + Data(count: 5)]),
            ("B_value", "IS", [Data("1200".utf8) + Data(count: 1)])
        ]
        u32(elements.count)
        u32(77)
        for element in elements {
            padded(element.name, 64)
            u32(element.items.count)
            padded(element.vr, 4)
            u32(0)
            u32(element.items.count)
            u32(77)
            for item in element.items {
                // Without the signature the first length carries the item count of the first element on top.
                u32(signature ? item.count : item.count + elements[0].items.count)
                u32(signature ? item.count : 1234)
                u32(77)
                u32(signature ? item.count : 5678)
                data.append(item)
                data.append(Data(count: (4 - item.count % 4) % 4))
            }
        }
        return data
    }

    /// Leftover memory after the NUL of the first name, of its VR and of its value, and in the value padding.
    private static func withLeftovers(_ clean: Data, start: Int) -> Data {
        var dirty = clean
        dirty.replaceSubrange(start + 16..<start + 24, with: Data("Doe^Jane".utf8))
        dirty[start + 64 + 4 + 3] = UInt8(ascii: "X")
        let value = start + 84 + 16
        dirty.replaceSubrange(value + 3..<value + 7, with: Data("Jane".utf8))
        dirty[value + 7] = UInt8(ascii: "J")
        return dirty
    }

    private static func instance(imageHeader: Data, seriesHeader: Data) throws -> Data {
        func str(_ tag: Int, _ vr: DicomVR, _ value: String) -> DicomDataElement { DicomDataElement(tag: tag, vr: vr, value: .strings([value])) }
        func num(_ tag: Int, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag, vr: .US, value: .unsignedIntegers([value])) }
        return try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            str(0x0008_0016, .UI, "1.2.840.10008.5.1.4.1.1.4"), str(0x0008_0018, .UI, "2.25.33290001"),
            str(0x0020_000D, .UI, "2.25.33290002"), str(0x0020_000E, .UI, "2.25.33290003"),
            str(0x0008_0060, .CS, "MR"), str(0x0010_0010, .PN, "Doe^John"), str(0x0010_0020, .LO, "P-1"),
            str(creatorTag, .LO, "SIEMENS CSA HEADER"),
            DicomDataElement(tag: imageHeaderTag, vr: .OB, value: .bytes(imageHeader)),
            DicomDataElement(tag: seriesHeaderTag, vr: .OB, value: .bytes(seriesHeader.count.isMultiple(of: 2) ? seriesHeader : seriesHeader + Data([0]))),
            num(0x0028_0002, 1), str(0x0028_0004, .CS, "MONOCHROME2"), num(0x0028_0010, 2), num(0x0028_0011, 2), num(0x0028_0100, 8),
            num(0x0028_0101, 8), num(0x0028_0102, 7), num(0x0028_0103, 0), str(0x0028_0301, .CS, "NO"),
            DicomDataElement(tag: 0x7FE0_0010, vr: .OB, value: .bytes(Data([1, 2, 3, 4])))
        ]))
    }
}
