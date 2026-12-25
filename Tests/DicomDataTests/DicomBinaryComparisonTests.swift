//
//  DicomBinaryComparisonTests.swift
//  DicomDataTests
//
//  The byte comparison of two files aligned by element (issue #3414). Fixtures are hand-encoded
//  (PS3.5 7.1, 7.5, A.4; PS3.10 7.1), so every expected offset and count is counted from the bytes.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import Foundation
import XCTest

final class DicomBinaryComparisonTests: XCTestCase {
    private static let explicitLittle = "1.2.840.10008.1.2.1"

    func test_sameBytes_areIdenticalAndEveryByteIsEqual() {
        let file = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JANE"))

        let comparison = DicomBinaryComparison(left: file, right: file)

        XCTAssertTrue(comparison.isIdentical)
        XCTAssertEqual(comparison.summary, .init(equal: file.count, modified: 0, inserted: 0, removed: 0))
        XCTAssertEqual(comparison.blocks.map(\.role), [.preamble, .prefix, .element, .element, .element])
        XCTAssertEqual(comparison.blocks.map(\.path.description), ["", "", "(0002,0010)", "(0008,0060)", "(0010,0010)"])
        XCTAssertEqual(comparison.leftTransferSyntaxUID, Self.explicitLittle)
    }

    func test_valueOfTheSameLength_isOneChangedBlockWithItsValueBytes() throws {
        let left = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JANE"))
        let right = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JOHN"))

        let comparison = DicomBinaryComparison(left: left, right: right)

        let changed = comparison.blocks.filter(\.differs)
        XCTAssertEqual(changed.count, 1)
        let block = try XCTUnwrap(changed.first)
        XCTAssertEqual(block.kind, .changed)
        XCTAssertEqual(block.path.description, "(0010,0010)")
        XCTAssertEqual(block.left?.vr, "PN")
        XCTAssertEqual(block.left?.length, 8)
        XCTAssertEqual(block.left?.range, (left.count - 16)..<left.count)
        XCTAssertFalse(block.headerChanged)
        XCTAssertTrue(block.valueChanged)
        XCTAssertEqual(block.differingBytes, 3, "A, N, E against O, H, N")
        XCTAssertEqual(comparison.summary, .init(equal: left.count - 3, modified: 3, inserted: 0, removed: 0))
    }

    func test_longerValue_changesHeaderAndValueAndCountsTheExtraBytesAsInserted() throws {
        let left = part10(explicit(0x0010_0010, "PN", "DOE^JANE"))
        let right = part10(explicit(0x0010_0010, "PN", "DOE^JANETTE"))

        let comparison = DicomBinaryComparison(left: left, right: right)

        let block = try XCTUnwrap(comparison.blocks.last)
        XCTAssertEqual(block.kind, .changed)
        XCTAssertTrue(block.headerChanged, "the length field differs")
        XCTAssertTrue(block.valueChanged)
        XCTAssertEqual(comparison.summary.inserted, 4, "TTE and its padding space")
        XCTAssertEqual(comparison.summary.modified, 1, "the low byte of the length")
    }

    func test_elementInOneFileOnly_isInsertedOrRemoved() {
        let short = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0020, "LO", "ID"))
        let long = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JANE") + explicit(0x0010_0020, "LO", "ID"))

        let inserted = DicomBinaryComparison(left: short, right: long)
        let removed = DicomBinaryComparison(left: long, right: short)

        XCTAssertEqual(inserted.blocks.filter(\.differs).map(\.kind), [.inserted])
        XCTAssertEqual(inserted.blocks.filter(\.differs).map(\.path.description), ["(0010,0010)"])
        XCTAssertEqual(inserted.blocks.map(\.path.description).suffix(3), ["(0008,0060)", "(0010,0010)", "(0010,0020)"])
        XCTAssertEqual(inserted.summary, .init(equal: short.count, modified: 0, inserted: 16, removed: 0))
        XCTAssertEqual(removed.blocks.filter(\.differs).map(\.kind), [.removed])
        XCTAssertEqual(removed.summary, .init(equal: short.count, modified: 0, inserted: 0, removed: 16))
    }

    func test_elementsInAnotherOrder_areMoved() {
        let name = explicit(0x0010_0010, "PN", "DOE^JANE"), identifier = explicit(0x0010_0020, "LO", "ID")
        let modality = explicit(0x0008_0060, "CS", "CT")

        let comparison = DicomBinaryComparison(left: part10(modality + name + identifier), right: part10(modality + identifier + name))

        let moved = comparison.blocks.filter { $0.kind == .moved }
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(moved.first?.differingBytes, 0)
        XCTAssertFalse(comparison.isIdentical)
    }

    func test_explicitAgainstImplicitVR_changesEveryHeaderAndNoValue() {
        let left = part10(explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JANE"))
        let right = part10(implicit(0x0008_0060, "CT") + implicit(0x0010_0010, "DOE^JANE"), transferSyntax: "1.2.840.10008.1.2")

        let comparison = DicomBinaryComparison(left: left, right: right)

        let dataSet = comparison.blocks.filter { $0.path.components.first.map { $0.tag >> 16 != 0x0002 } ?? false }
        XCTAssertEqual(dataSet.map(\.kind), [.changed, .changed])
        XCTAssertTrue(dataSet.allSatisfy { $0.headerChanged && !$0.valueChanged })
        XCTAssertEqual(dataSet.map { $0.right?.vr }, [nil, nil])
        XCTAssertEqual(comparison.rightTransferSyntaxUID, "1.2.840.10008.1.2")
    }

    func test_bigEndianDataSet_isCutWithItsByteOrder() {
        let element: Data = Data([0x00, 0x10, 0x00, 0x10]) + Data("PN".utf8) + Data([0x00, 0x08]) + Data("DOE^JANE".utf8)
        let file = part10(element, transferSyntax: "1.2.840.10008.1.2.2")

        let comparison = DicomBinaryComparison(left: file, right: file)

        XCTAssertEqual(comparison.blocks.last?.path.description, "(0010,0010)")
        XCTAssertEqual(comparison.blocks.last?.left?.length, 8)
        XCTAssertEqual(comparison.blocks.last?.role, .element)
    }

    func test_definedAgainstUndefinedLengthSequence_showsTheHeadersAndTheDelimiters() {
        let reference = explicit(0x0008_1150, "UI", "1.2.3")
        let definedItem = tag(0xFFFE_E000) + uint32(reference.count) + reference
        let sequenceTag: Data = tag(0x0008_1140) + Data("SQ".utf8) + Data([0, 0])
        let defined: Data = sequenceTag + uint32(definedItem.count) + definedItem
        let itemDelimiter: Data = tag(0xFFFE_E00D) + uint32(0), sequenceDelimiter: Data = tag(0xFFFE_E0DD) + uint32(0)
        let undefinedItem: Data = tag(0xFFFE_E000) + uint32(0xFFFF_FFFF) + reference + itemDelimiter
        let undefined: Data = sequenceTag + uint32(0xFFFF_FFFF) + undefinedItem + sequenceDelimiter
        let tail = explicit(0x0010_0020, "LO", "ID")

        let comparison = DicomBinaryComparison(left: part10(defined + tail), right: part10(undefined + tail))

        let differing = comparison.blocks.filter(\.differs)
        XCTAssertEqual(differing.map(\.role), [.sequenceHeader, .itemHeader, .delimiter, .delimiter])
        XCTAssertEqual(differing.map(\.kind), [.changed, .changed, .inserted, .inserted])
        XCTAssertEqual(differing.map(\.path.description), ["(0008,1140)", "(0008,1140)[0]", "(0008,1140)[0]", "(0008,1140)"])
        let nested = comparison.blocks.first { $0.path.description == "(0008,1140)[0]/(0008,1150)" }
        XCTAssertEqual(nested?.kind, .equal)
        XCTAssertEqual(nested?.depth, 1)
        XCTAssertEqual(comparison.blocks.last?.kind, .equal, "the element after the Sequence is paired again")
        XCTAssertEqual(comparison.summary.inserted, 16)
    }

    func test_implicitVRSequence_isCutThroughTheDictionary() {
        let reference = implicit(0x0008_1150, "1.2.3")
        let item = tag(0xFFFE_E000) + uint32(reference.count) + reference
        let sequence = tag(0x0008_1140) + uint32(item.count) + item
        let file = part10(sequence, transferSyntax: "1.2.840.10008.1.2")

        let comparison = DicomBinaryComparison(left: file, right: file)

        XCTAssertEqual(comparison.blocks.suffix(3).map(\.role), [.sequenceHeader, .itemHeader, .element])
        XCTAssertEqual(comparison.blocks.last?.path.description, "(0008,1140)[0]/(0008,1150)")
    }

    func test_encapsulatedPixelData_isCutIntoFragmentsAndNamesTheOneThatChanged() {
        func pixelData(_ second: [UInt8]) -> Data {
            var data = tag(0x7FE0_0010)
            data.append(Data("OB".utf8))
            data.append(Data([0, 0]))
            data.append(uint32(0xFFFF_FFFF))
            for fragment in [[], [0xFF, 0xD8, 0xFF, 0xD9], second] {
                data.append(tag(0xFFFE_E000))
                data.append(uint32(fragment.count))
                data.append(Data(fragment))
            }
            data.append(tag(0xFFFE_E0DD))
            data.append(uint32(0))
            return data
        }
        let syntax = "1.2.840.10008.1.2.4.50"

        let comparison = DicomBinaryComparison(left: part10(pixelData([1, 2, 3, 4]), transferSyntax: syntax),
                                               right: part10(pixelData([1, 2, 9, 9]), transferSyntax: syntax))

        XCTAssertEqual(comparison.blocks.suffix(7).map(\.role),
                       [.sequenceHeader, .itemHeader, .itemHeader, .fragment, .itemHeader, .fragment, .delimiter],
                       "an empty Basic Offset Table has a header and no value block")
        let differing = comparison.blocks.filter(\.differs)
        XCTAssertEqual(differing.map(\.path.description), ["(7FE0,0010)[2]"])
        XCTAssertEqual(differing.first?.role, .fragment)
        XCTAssertEqual(differing.first?.differingBytes, 2)
    }

    func test_bytesAfterTheLastElement_areUnparsed() {
        let file = part10(explicit(0x0010_0010, "PN", "DOE^JANE"))

        let comparison = DicomBinaryComparison(left: file, right: file + Data([0xDE, 0xAD, 0xBE, 0xEF]))

        XCTAssertEqual(comparison.blocks.last?.kind, .inserted)
        XCTAssertEqual(comparison.blocks.last?.role, .unparsed)
        XCTAssertEqual(comparison.blocks.last?.right?.range, file.count..<(file.count + 4))
        XCTAssertEqual(comparison.summary.inserted, 4)
    }

    func test_valueThatRunsPastTheFile_leavesTheRestUnparsed() {
        let cut: Data = tag(0x0010_0010) + Data("PN".utf8) + Data([0x40, 0x00]) + Data("DOE".utf8)
        let file = part10(explicit(0x0008_0060, "CS", "CT") + cut)

        let comparison = DicomBinaryComparison(left: file, right: file)

        XCTAssertEqual(comparison.blocks.last?.role, .unparsed)
        XCTAssertEqual(comparison.blocks.last?.left?.range.count, 11)
        XCTAssertTrue(comparison.isIdentical)
    }

    func test_deflatedDataSet_isOneBlockComparedAsBytes() {
        let syntax = "1.2.840.10008.1.2.1.99"

        let comparison = DicomBinaryComparison(left: part10(Data([1, 2, 3, 4]), transferSyntax: syntax),
                                               right: part10(Data([1, 2, 3, 5]), transferSyntax: syntax))

        XCTAssertEqual(comparison.blocks.last?.role, .deflated)
        XCTAssertEqual(comparison.blocks.last?.kind, .changed)
        XCTAssertEqual(comparison.blocks.last?.differingBytes, 1)
    }

    func test_dataSetWithoutFileMeta_isReadFromItsFirstByte() {
        let explicitSet = explicit(0x0008_0060, "CS", "CT") + explicit(0x0010_0010, "PN", "DOE^JANE")
        let implicitSet = implicit(0x0008_0060, "CT") + implicit(0x0010_0010, "DOE^JANE")

        let comparison = DicomBinaryComparison(left: explicitSet, right: implicitSet)

        XCTAssertNil(comparison.leftTransferSyntaxUID)
        XCTAssertEqual(comparison.blocks.map(\.role), [.element, .element])
        XCTAssertEqual(comparison.blocks.map(\.kind), [.changed, .changed])
        XCTAssertEqual(comparison.blocks.map { $0.left?.vr }, ["CS", "PN"])
    }

    // MARK: Encoding

    private func part10(_ dataSet: Data, transferSyntax: String = DicomBinaryComparisonTests.explicitLittle) -> Data {
        Data(count: 128) + Data("DICM".utf8) + explicit(0x0002_0010, "UI", transferSyntax, padding: 0) + dataSet
    }

    private func padded(_ value: String, padding: UInt8) -> Data {
        var bytes = Data(value.utf8)
        if !bytes.count.isMultiple(of: 2) { bytes.append(padding) }
        return bytes
    }

    private func explicit(_ elementTag: Int, _ vr: String, _ value: String, padding: UInt8 = 0x20) -> Data {
        let bytes = padded(value, padding: padding)
        return tag(elementTag) + Data(vr.utf8) + Data([UInt8(bytes.count & 0xFF), UInt8(bytes.count >> 8)]) + bytes
    }

    private func implicit(_ elementTag: Int, _ value: String) -> Data {
        let bytes = padded(value, padding: 0x20)
        return tag(elementTag) + uint32(bytes.count) + bytes
    }

    private func tag(_ value: Int) -> Data {
        Data([UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF), UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)])
    }

    private func uint32(_ value: Int) -> Data {
        Data((0..<4).map { UInt8(value >> (8 * $0) & 0xFF) })
    }
}
