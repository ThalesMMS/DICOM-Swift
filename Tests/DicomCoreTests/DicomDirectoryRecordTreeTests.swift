//
//  DicomDirectoryRecordTreeTests.swift
//  DicomCoreTests
//
//  The generic DICOMDIR record tree (issue #3414): records of any type at any level are written,
//  read back with their keys, and structural damage in the offset chains is reported.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import XCTest
@testable import DicomCore

final class DicomDirectoryRecordTreeTests: XCTestCase {
    func test_treeWithRootAndNestedRecordsOfAnyType_roundTripsWithItsKeys() throws {
        let tree = makeTree()

        let data = try DicomDirectoryWriter.part10Data(from: tree)
        XCTAssertEqual(data, try DicomDirectoryWriter.part10Data(from: tree), "the same tree gives the same bytes")
        let read = try DicomDirectoryReader.readRecordTree(data: data)

        XCTAssertEqual(read.diagnostics.map(\.code), [.recordNotInUse])
        XCTAssertEqual(read.tree, tree)
        XCTAssertEqual(read.tree.roots.map(\.recordType), ["PATIENT", "HANGING PROTOCOL", "PRIVATE"])
        XCTAssertEqual(read.tree.flattened.map(\.recordType),
                       ["PATIENT", "STUDY", "SERIES", "IMAGE", "SR DOCUMENT", "HANGING PROTOCOL", "PRIVATE", "PRIVATE", "PRIVATE"])
        let hangingProtocol = read.tree.roots[1]
        XCTAssertEqual(hangingProtocol.referencedFileID, ["HP", "HP0001"])
        XCTAssertEqual(hangingProtocol.referencedSOPClassUID, "1.2.840.10008.5.1.4.38.1")
        XCTAssertEqual(hangingProtocol.string(for: 0x0072_0002), "CHEST CT")
        XCTAssertEqual(read.tree.roots[2].string(for: 0x0004_1432), "1.2.826.0.1.3680043.9.9999.1")
        XCTAssertFalse(read.tree.roots[2].children[0].isInUse)
        XCTAssertNil(try read.tree.roots[0].resolvedFileURL(relativeTo: URL(fileURLWithPath: "/media")))
        XCTAssertEqual(try hangingProtocol.resolvedFileURL(relativeTo: URL(fileURLWithPath: "/media"))?.path, "/media/HP/HP0001")
    }

    func test_typedReader_keepsThePatientHierarchyAndReportsTheRecordsItDoesNotModel() throws {
        let read = try DicomDirectoryReader.readWithDiagnostics(data: try DicomDirectoryWriter.part10Data(from: makeTree()))

        XCTAssertEqual(read.directory.patients.map(\.patientID), ["P001"])
        XCTAssertEqual(read.directory.patients[0].studies[0].series[0].images.map(\.recordType), ["IMAGE", "SR DOCUMENT"])
        XCTAssertEqual(read.diagnostics.filter { $0.code == .unexpectedRecordType }.count, 2)
    }

    func test_treeOfATypedDirectory_holdsTheSameRecords() throws {
        let directory = DicomDirectory(fileSetID: "MEDIA1", patients: [
            DicomDirectoryPatient(patientID: "P001", patientName: "Doe^Jane", studies: [
                DicomDirectoryStudy(studyInstanceUID: "1.2.3", studyID: "S1", series: [
                    DicomDirectorySeries(seriesInstanceUID: "1.2.3.1", modality: "CT", seriesNumber: 7, images: [
                        DicomDirectoryImage(referencedFileID: ["IMAGES", "IMG0001"], referencedSOPInstanceUID: "1.2.3.1.1", instanceNumber: 1)
                    ])
                ])
            ])
        ])

        let read = try DicomDirectoryReader.readRecordTree(data: try DicomDirectoryWriter.part10Data(from: directory))

        XCTAssertTrue(read.isStructurallyConsistent)
        XCTAssertEqual(read.tree.fileSetID, "MEDIA1")
        XCTAssertEqual(read.tree.flattened.map(\.recordType), ["PATIENT", "STUDY", "SERIES", "IMAGE"])
        XCTAssertEqual(read.tree.roots[0].string(for: DicomTag.patientID.rawValue), "P001")
        let image = read.tree.roots[0].children[0].children[0].children[0]
        XCTAssertEqual(image.referencedFileID, ["IMAGES", "IMG0001"])
        XCTAssertEqual(image.referencedSOPInstanceUID, "1.2.3.1.1")
    }

    func test_offsetThatReturnsToAPlacedRecord_cutsTheChainWithCycleDetected() throws {
        var data = try DicomDirectoryWriter.part10Data(from: makeTree())
        let items = recordItems(in: data)
        // The last root (PRIVATE, record 6) names the first root as its next record.
        patchUL(tag: 0x0004_1400, value: UInt32(items[0].lowerBound), in: &data, range: items[6])

        let read = try DicomDirectoryReader.readRecordTree(data: data)

        XCTAssertEqual(read.tree.roots.map(\.recordType), ["PATIENT", "HANGING PROTOCOL", "PRIVATE"])
        XCTAssertTrue(read.diagnostics.contains { $0.code == .cycleDetected && $0.offset == items[0].lowerBound })
    }

    func test_offsetThatNamesNoRecord_cutsTheChainWithDanglingOffset() throws {
        var data = try DicomDirectoryWriter.part10Data(from: makeTree())
        let items = recordItems(in: data)
        patchUL(tag: 0x0004_1420, value: UInt32(items[1].lowerBound + 2), in: &data, range: items[0])

        let read = try DicomDirectoryReader.readRecordTree(data: data)

        XCTAssertEqual(read.tree.roots.map(\.recordType), ["PATIENT", "HANGING PROTOCOL", "PRIVATE"])
        XCTAssertTrue(read.tree.roots[0].children.isEmpty)
        XCTAssertTrue(read.diagnostics.contains { $0.code == .danglingOffset && $0.offset == items[1].lowerBound + 2 })
    }

    func test_missingRootOffset_readsEveryRecordAsARootWithSequentialFallback() throws {
        var data = try DicomDirectoryWriter.part10Data(from: makeTree())
        patchUL(tag: 0x0004_1200, value: 0, in: &data, range: 0..<data.count)

        let read = try DicomDirectoryReader.readRecordTree(data: data)

        XCTAssertEqual(read.tree.roots.count, 9)
        XCTAssertTrue(read.tree.roots.allSatisfy(\.children.isEmpty))
        XCTAssertTrue(read.diagnostics.contains { $0.code == .sequentialFallback })
    }

    func test_lowerLevelEntitiesBeyondTheDepthLimit_areCutWithDepthLimitExceeded() throws {
        var node = DicomDirectoryRecordNode(recordType: "PRIVATE")
        for _ in 0..<DicomDirectoryReader.maximumRecordTreeDepth + 4 {
            node = DicomDirectoryRecordNode(recordType: "PRIVATE", children: [node])
        }

        let read = try DicomDirectoryReader.readRecordTree(data: try DicomDirectoryWriter.part10Data(from: .init(roots: [node])))

        XCTAssertEqual(read.tree.flattened.count, DicomDirectoryReader.maximumRecordTreeDepth)
        XCTAssertEqual(read.diagnostics.map(\.code), [.depthLimitExceeded])
    }

    /// The items of a Directory Record Sequence inside a record are not records the offsets can name.
    func test_directoryRecordSequenceNestedInARecord_leavesTheNextRecordsTheirOwnOffsets() throws {
        let tree = makeTreeWithRecordsNestedInTheFirst()

        let data = try DicomDirectoryWriter.part10Data(from: tree)
        let read = try DicomDirectoryReader.readRecordTree(data: data)

        XCTAssertEqual(read.tree, tree)
        XCTAssertEqual(read.diagnostics.map(\.code), [.recordNotInUse])
        let patients = try DicomDirectoryReader.read(data: data).patients
        XCTAssertEqual(patients.map(\.patientID), ["P001"])
        XCTAssertEqual(patients.flatMap(\.studies).flatMap(\.series).flatMap(\.images).map(\.referencedFileID),
                       [["DATA", "IMG0001"], ["DATA", "SR0001"]])
    }

    /// The offsets of a nested record stand before those of the record that holds it, under the same tags.
    func test_nestedRecordsWithOffsetsOfTheirOwn_keepThemAndTheLinksBetweenTheRecords() throws {
        let nested = DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0004_1400, vr: .UL, value: .unsignedIntegers([7])),
            DicomDataElement(tag: 0x0004_1420, vr: .UL, value: .unsignedIntegers([9])),
            DicomDataElement(tag: 0x0004_1430, vr: .CS, value: .strings(["PRIVATE"]))
        ]))
        func nesting(_ node: DicomDirectoryRecordNode) -> DicomDirectoryRecordNode {
            let sequence = DicomDataElement(tag: 0x0004_1220, vr: .SQ, value: .sequence([nested, nested]))
            return DicomDirectoryRecordNode(recordType: node.recordType, isInUse: node.isInUse, keys: [sequence] + node.keys,
                                            children: node.children.map(nesting))
        }
        var tree = makeTree()
        tree.roots = tree.roots.map(nesting)

        let read = try DicomDirectoryReader.readRecordTree(data: try DicomDirectoryWriter.part10Data(from: tree))

        XCTAssertEqual(read.tree, tree)
        XCTAssertEqual(read.diagnostics.map(\.code), [.recordNotInUse])
        let rewritten = try DicomDirectoryReader.readRecordTree(data: try DicomDirectoryWriter.part10Data(from: read.tree))
        XCTAssertEqual(rewritten.tree, tree)
    }

    /// The nested records have offsets of their own, which a rewrite does not move.
    func test_relinkingARecordWithANestedDirectoryRecordSequence_isRefused() throws {
        let data = try DicomDirectoryWriter.part10Data(from: makeTreeWithRecordsNestedInTheFirst())

        XCTAssertThrowsError(try DicomDirectoryWriter.relinkingRecordOffsets(in: data, from: data)) { error in
            guard case .invalidDICOMDIR = error as? DicomDirectoryError else { return XCTFail("\(error)") }
        }
    }

    func test_relinkingARecordWithAnEmptyDirectoryRecordSequence_keepsTheChain() throws {
        let data = try DicomDirectoryWriter.part10Data(from: makeTreeWithRecordsNestedInTheFirst(count: 0))

        XCTAssertEqual(try DicomDirectoryWriter.relinkingRecordOffsets(in: data, from: data), data)
    }

    private func makeTreeWithRecordsNestedInTheFirst(count: Int = 2) -> DicomDirectoryRecordTree {
        let nested = DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0004_1430, vr: .CS, value: .strings(["PRIVATE"]))
        ]))
        var tree = makeTree()
        tree.roots[0].keys.insert(
            DicomDataElement(tag: 0x0004_1220, vr: .SQ, value: .sequence(Array(repeating: nested, count: count))), at: 0
        )
        return tree
    }

    private func makeTree() -> DicomDirectoryRecordTree {
        func string(_ tag: Int, _ vr: DicomVR, _ values: String...) -> DicomDataElement {
            DicomDataElement(tag: tag, vr: vr, value: .strings(values))
        }
        func leaf(_ type: String, file: String, sopClass: String, instance: String) -> DicomDirectoryRecordNode {
            DicomDirectoryRecordNode(recordType: type, keys: [
                string(0x0004_1500, .CS, "DATA", file), string(0x0004_1510, .UI, sopClass), string(0x0004_1511, .UI, instance),
                string(0x0004_1512, .UI, DicomTransferSyntax.explicitVRLittleEndian.rawValue)
            ])
        }
        let series = DicomDirectoryRecordNode(recordType: "SERIES", keys: [
            string(DicomTag.modality.rawValue, .CS, "CT"), string(DicomTag.seriesInstanceUID.rawValue, .UI, "1.2.3.1")
        ], children: [
            leaf("IMAGE", file: "IMG0001", sopClass: "1.2.840.10008.5.1.4.1.1.2", instance: "1.2.3.1.1"),
            leaf("SR DOCUMENT", file: "SR0001", sopClass: "1.2.840.10008.5.1.4.1.1.88.11", instance: "1.2.3.1.2")
        ])
        let study = DicomDirectoryRecordNode(recordType: "STUDY", keys: [
            string(DicomTag.studyInstanceUID.rawValue, .UI, "1.2.3"), string(DicomTag.studyID.rawValue, .SH, "S1")
        ], children: [series])
        let patient = DicomDirectoryRecordNode(recordType: "PATIENT", keys: [
            string(DicomTag.patientID.rawValue, .LO, "P001"), string(DicomTag.patientName.rawValue, .PN, "Doe^Jane")
        ], children: [study])
        // PS3.3 F.4: HANGING PROTOCOL belongs to the Root Directory Entity, beside PATIENT.
        let hangingProtocol = DicomDirectoryRecordNode(recordType: "HANGING PROTOCOL", keys: [
            string(0x0004_1500, .CS, "HP", "HP0001"), string(0x0004_1510, .UI, "1.2.840.10008.5.1.4.38.1"),
            string(0x0004_1511, .UI, "1.2.3.9"), string(0x0072_0002, .SH, "CHEST CT")
        ])
        let privateRoot = DicomDirectoryRecordNode(recordType: "PRIVATE", keys: [
            string(0x0004_1432, .UI, "1.2.826.0.1.3680043.9.9999.1")
        ], children: [
            DicomDirectoryRecordNode(recordType: "PRIVATE", isInUse: false, keys: [string(0x0004_1432, .UI, "1.2.826.0.1.3680043.9.9999.2")],
                                     children: [DicomDirectoryRecordNode(recordType: "PRIVATE")])
        ])
        return DicomDirectoryRecordTree(fileSetID: "MEDIA1", roots: [patient, hangingProtocol, privateRoot])
    }

    private func recordItems(in data: Data) -> [Range<Int>] {
        var items: [Range<Int>] = []
        var searchOffset = 0
        while let range = data[searchOffset..<data.count].range(of: Data([0xFE, 0xFF, 0x00, 0xE0])) {
            let length = (0..<4).reduce(0) { $0 | Int(data[range.lowerBound + 4 + $1]) << (8 * $1) }
            items.append(range.lowerBound..<range.lowerBound + 8 + length)
            searchOffset = range.lowerBound + 8 + length
        }
        return items
    }

    private func patchUL(tag: Int, value: UInt32, in data: inout Data, range: Range<Int>) {
        let header = Data([UInt8(tag >> 16 & 0xFF), UInt8(tag >> 24 & 0xFF), UInt8(tag & 0xFF), UInt8(tag >> 8 & 0xFF), 0x55, 0x4C, 0x04, 0x00])
        guard let offset = data[range].range(of: header)?.upperBound else { return XCTFail("no UL element \(String(tag, radix: 16))") }
        for index in 0..<4 { data[offset + index] = UInt8(value >> (8 * UInt32(index)) & 0xFF) }
    }
}
