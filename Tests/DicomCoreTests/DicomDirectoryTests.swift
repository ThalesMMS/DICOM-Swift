//
//  DicomDirectoryTests.swift
//  DicomCoreTests
//
//  Checks DICOMDIR character sets and writer patching of root and record offsets.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import XCTest
@testable import DicomCore

final class DicomDirectoryTests: XCTestCase {
    func testReaderDecodesRecordSpecificCharacterSet() throws {
        let characterSet = DicomSpecificCharacterSet("ISO_IR 144")
        let patientName = "Иванов^Иван"
        let record = explicitStringElement(tag: 0x0004_1430, vr: "CS", value: Data("PATIENT".utf8))
            + explicitStringElement(
                tag: DicomTag.specificCharacterSet.rawValue,
                vr: "CS",
                value: Data("ISO_IR 144".utf8)
            )
            + explicitStringElement(
                tag: DicomTag.patientName.rawValue,
                vr: "PN",
                value: try XCTUnwrap(characterSet.encode(patientName))
            )
        let item = tagData(0xFFFE_E000) + uint32Data(UInt32(record.count)) + record
        let sequence = explicitLongElement(tag: 0x0004_1220, vr: "SQ", value: item)
        var data = Data(count: 128)
        data.append(contentsOf: "DICM".utf8)
        data.append(sequence)

        let parsed = try DicomDirectoryReader.read(data: data)

        XCTAssertEqual(parsed.patients.first?.patientName, patientName)
    }

    func test_sequencesNestedPastTheDepthLimit_areRefusedInsteadOfExhaustingTheStack() async {
        let refusal = DicomDirectoryError.invalidDICOMDIR("Sequences nest deeper than 64 levels")
        for depth in [65, 1_000, 20_000] {
            let refusals = await refusalsOffTheMainThread(of: directoryNestingSequences(depth: depth))
            XCTAssertEqual(refusals, [refusal, refusal], "depth \(depth)")
        }
    }

    func test_sequencesNestedUpToTheDepthLimit_areRead() async throws {
        let data = directoryNestingSequences(depth: 64)

        let refusals = await refusalsOffTheMainThread(of: data)
        XCTAssertEqual(refusals, [nil, nil])
        XCTAssertEqual(try DicomDirectoryReader.read(data: data).patients.count, 1)
        var keys = try DicomDirectoryReader.readRecordTree(data: data).tree.roots[0].keys
        var depth = 1
        while let item = keys.first(where: { $0.vr == .SQ })?.sequenceItems.first {
            keys = item.dataSet.elements
            depth += 1
        }
        XCTAssertEqual(depth, 64)
    }

    func testWriterAndReaderRoundTripHierarchy() throws {
        let directory = makeTwoPatientDirectory()

        let data = try DicomDirectoryWriter.part10Data(from: directory)
        XCTAssertEqual(data, try DicomDirectoryWriter.part10Data(from: directory))
        let parsed = try DicomDirectoryReader.read(data: data)

        XCTAssertEqual(parsed, directory)
        XCTAssertEqual(parsed.patients.first?.studies.first?.series.first?.images.first?.referencedFileID, ["IMAGES", "IMG0001"])
    }

    func test_sequencesAndItemsOfUndefinedLength_areReadLikeThoseOfDefinedLength() throws {
        let directory = makeDirectoryWithNestedSequence()
        let defined = try DicomDirectoryWriter.part10Data(from: directory)
        let expected = try DicomDirectoryReader.readWithDiagnostics(data: defined)
        XCTAssertEqual(expected.directory.patients.map(\.patientID), ["P001", "P002"])
        XCTAssertTrue(expected.isStructurallyConsistent)

        for (sequence, items) in [(true, true), (true, false), (false, true)] {
            let data = try DicomDirectoryUndefinedLengthFixture.data(from: directory, undefinedSequence: sequence, undefinedItems: items)
            XCTAssertNotEqual(data, defined)
            // Without diagnostics, the hierarchy came from the root, next-record and lower-level offsets.
            XCTAssertEqual(try DicomDirectoryReader.readWithDiagnostics(data: data), expected,
                           "undefined sequence \(sequence), undefined items \(items)")
            XCTAssertEqual(try DicomDirectoryReader.readRecordTree(data: data), try DicomDirectoryReader.readRecordTree(data: defined),
                           "undefined sequence \(sequence), undefined items \(items)")
        }
    }

    func test_directoryCutShortOrWithoutADelimiter_isRefused() throws {
        let directory = makeDirectoryWithNestedSequence()
        for (sequence, items) in [(true, true), (true, false), (false, true), (false, false)] {
            let data = try DicomDirectoryUndefinedLengthFixture.data(from: directory, undefinedSequence: sequence, undefinedItems: items)
            // The first cuts drop only the delimiters that close the sequence and its last item.
            for count in stride(from: data.count - 4, through: 132, by: -4) {
                XCTAssertThrowsError(try DicomDirectoryReader.read(data: Data(data.prefix(count))), "\(count) of \(data.count) bytes") { error in
                    guard case .invalidDICOMDIR = error as? DicomDirectoryError else { return XCTFail("\(error)") }
                }
            }
        }
    }

    func test_sequencesOfUndefinedLengthNestedPastTheDepthLimit_areRefused() async {
        let refusal = DicomDirectoryError.invalidDICOMDIR("Sequences nest deeper than 64 levels")
        let opening = tagData(0x0008_1140) + Data("SQ".utf8) + Data([0, 0]) + uint32Data(.max) + tagData(0xFFFE_E000) + uint32Data(.max)
        let closing = tagData(0xFFFE_E00D) + uint32Data(0) + tagData(0xFFFE_E0DD) + uint32Data(0)
        for depth in [65, 1_000, 20_000] {
            var data = Data(count: 128) + Data("DICM".utf8)
            for _ in 0..<depth { data += opening }
            for _ in 0..<depth { data += closing }
            let refusals = await refusalsOffTheMainThread(of: data)
            XCTAssertEqual(refusals, [refusal, refusal], "depth \(depth)")
        }
    }

    func testWriterPatchesRootAndRecordOffsets() throws {
        let data = try DicomDirectoryWriter.part10Data(from: makeTwoPatientDirectory())
        let items = directoryRecordItems(in: data)

        XCTAssertEqual(items.count, 8)
        XCTAssertEqual(readUL(tag: Tags.offsetOfFirstRootRecord, in: data), UInt32(items[0].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfLastRootRecord, in: data), UInt32(items[4].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfNextDirectoryRecord, in: data, range: items[0].range), UInt32(items[4].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfLowerLevelDirectoryEntity, in: data, range: items[0].range), UInt32(items[1].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfLowerLevelDirectoryEntity, in: data, range: items[1].range), UInt32(items[2].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfLowerLevelDirectoryEntity, in: data, range: items[2].range), UInt32(items[3].itemStart))
        XCTAssertEqual(readUL(tag: Tags.offsetOfNextDirectoryRecord, in: data, range: items[3].range), 0)
    }

    func test_recordsSharingTheirLowerLevelLists_areEachPlacedOnceWithCycleDetected() throws {
        let read = try DicomDirectoryReader.readWithDiagnostics(data: try DicomDirectorySharedListFixture.data(recordsPerLevel: 60))

        let patients = read.directory.patients
        let studies = patients.flatMap(\.studies)
        let series = studies.flatMap(\.series)
        let images = series.flatMap(\.images)
        XCTAssertEqual([patients.count, studies.count, series.count, images.count], [60, 60, 60, 60])
        XCTAssertEqual(Set(images.map(\.referencedFileID)).count, 60)
        XCTAssertEqual(patients[0].studies[0].series[0].images.count, 60, "the first record that names a list keeps it")
        // Every other patient, study and series names a list already placed.
        XCTAssertEqual(read.diagnostics.map(\.code), Array(repeating: .cycleDetected, count: 3 * 59))
    }

    func test_severalPatientsStudiesAndSeries_areReadWithoutDiagnostics() throws {
        let directory = DicomDirectory(fileSetID: "MEDIA2", patients: (1...3).map { patient in
            DicomDirectoryPatient(patientID: "P\(patient)", patientName: "Synthetic^\(patient)", studies: (1...3).map { study in
                DicomDirectoryStudy(studyInstanceUID: "1.2.\(patient).\(study)", studyID: "S\(study)", series: (1...3).map { (series: Int) in
                    DicomDirectorySeries(seriesInstanceUID: "1.2.\(patient).\(study).\(series)", modality: "CT", seriesNumber: series, images: (1...3).map { (image: Int) in
                        DicomDirectoryImage(referencedFileID: ["P\(patient)", "S\(study)", "E\(series)", "I\(image)"], instanceNumber: image)
                    })
                })
            })
        })

        let read = try DicomDirectoryReader.readWithDiagnostics(data: try DicomDirectoryWriter.part10Data(from: directory))

        XCTAssertEqual(read.directory, directory)
        XCTAssertEqual(read.diagnostics, [])
    }

    func test_nextOffsetRunningIntoALowerLevel_leavesThoseRecordsToTheirOwnParent() throws {
        let directory = makeTwoSeriesDirectory()
        let data = try DicomDirectoryWriter.part10Data(from: directory)
        // In file order: PATIENT, STUDY, SERIES, IMAGE, IMAGE, SERIES, IMAGE, IMAGE.
        for (record, next, unexpectedRecords) in [(0, 1, 1), (1, 2, 2), (5, 6, 2)] {
            let read = try DicomDirectoryReader.readWithDiagnostics(data: settingNextRecords([record: next], in: data))

            XCTAssertEqual(read.directory, directory, "record \(record) followed by \(next)")
            XCTAssertEqual(read.diagnostics.filter { $0.code == .unexpectedRecordType }.count, unexpectedRecords)
            XCTAssertFalse(read.diagnostics.contains { $0.code == .cycleDetected })
        }
    }

    func test_nextOffsetsInFileOrder_placeEveryImageOnce() throws {
        let directory = makeTwoSeriesDirectory()
        let nextInFile = Dictionary(uniqueKeysWithValues: (0..<7).map { ($0, $0 + 1) })

        let read = try DicomDirectoryReader.readWithDiagnostics(
            data: settingNextRecords(nextInFile, in: try DicomDirectoryWriter.part10Data(from: directory)))

        let series = read.directory.patients.flatMap(\.studies).flatMap(\.series)
        XCTAssertEqual(series.map(\.seriesInstanceUID), ["1.2.1.1", "1.2.1.2"])
        XCTAssertEqual(series.flatMap(\.images), directory.patients[0].studies[0].series.flatMap(\.images))
    }

    func testReferencedFileIDResolutionRejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dicomdir_media_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let resolved = try DicomDirectoryPathResolver.resolve(["IMAGES", "IMG0001"], relativeTo: root)
        XCTAssertEqual(resolved, root.appendingPathComponent("IMAGES").appendingPathComponent("IMG0001").standardizedFileURL)

        XCTAssertThrowsError(try DicomDirectoryPathResolver.resolve(["..", "IMG0001"], relativeTo: root)) { error in
            XCTAssertEqual(error as? DicomDirectoryError, .unsafeReferencedFileID(["..", "IMG0001"]))
        }
        XCTAssertThrowsError(try DicomDirectoryPathResolver.resolve(["IMAGES/IMG0001"], relativeTo: root))
        XCTAssertThrowsError(try DicomDirectoryPathResolver.resolve([], relativeTo: root))
    }

    func testStudyDataServiceLoadsDICOMDirectoryFromMediaRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dicomdir_service_\(UUID().uuidString)", isDirectory: true)
        let imageDirectory = root.appendingPathComponent("IMAGES", isDirectory: true)
        let imageURL = imageDirectory.appendingPathComponent("IMG0001", isDirectory: false)
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        try Data([0x01, 0x02, 0x03]).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: root) }

        let directory = makeSinglePatientDirectory()
        try DicomDirectoryWriter.write(directory, to: root.appendingPathComponent("DICOMDIR"))

        let service = StudyDataService(decoderFactory: { _ in
            throw DICOMError.invalidDICOMFormat(reason: "DICOMDIR loading should not scan image files")
        })
        let loaded = try service.loadDICOMDirectory(in: root.path)
        let loadedImage = try XCTUnwrap(loaded.patients.first?.studies.first?.series.first?.images.first)

        XCTAssertEqual(loaded, directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try loadedImage.resolvedFileURL(relativeTo: root).path))
    }

    /// What `read` and `readRecordTree` throw on a thread of the cooperative pool, whose stack is as small as the
    /// one the media browser reads on; nil when they read the data.
    private func refusalsOffTheMainThread(of data: Data) async -> [DicomDirectoryError?] {
        await Task.detached {
            func refusal(_ read: () throws -> Void) -> DicomDirectoryError? {
                do { try read(); return nil } catch { return error as? DicomDirectoryError }
            }
            return [refusal { _ = try DicomDirectoryReader.read(data: data) },
                    refusal { _ = try DicomDirectoryReader.readRecordTree(data: data) }]
        }.value
    }

    /// A PATIENT record holding sequences of defined length, one inside the other. The Directory Record Sequence is
    /// the first of the `depth` levels.
    private func directoryNestingSequences(depth: Int) -> Data {
        var record = explicitStringElement(tag: 0x0004_1430, vr: "CS", value: Data("PATIENT".utf8))
        for level in 1..<depth {
            let itemLength = 20 * (depth - 1 - level)
            record += tagData(0x0008_1140) + Data("SQ".utf8) + Data([0, 0]) + uint32Data(UInt32(itemLength + 8))
            record += tagData(0xFFFE_E000) + uint32Data(UInt32(itemLength))
        }
        let item = tagData(0xFFFE_E000) + uint32Data(UInt32(record.count)) + record
        return Data(count: 128) + Data("DICM".utf8) + explicitLongElement(tag: 0x0004_1220, vr: "SQ", value: item)
    }

    private func makeTwoPatientDirectory() -> DicomDirectory {
        DicomDirectory(fileSetID: "MEDIA1", patients: [
            DicomDirectoryPatient(
                patientID: "P001",
                patientName: "Doe^Jane",
                studies: [
                    DicomDirectoryStudy(
                        studyInstanceUID: "1.2.840.10008.1",
                        studyID: "STUDY1",
                        studyDate: "20260528",
                        series: [
                            DicomDirectorySeries(
                                seriesInstanceUID: "1.2.840.10008.1.1",
                                modality: "CT",
                                seriesNumber: 7,
                                images: [
                                    DicomDirectoryImage(
                                        referencedFileID: ["IMAGES", "IMG0001"],
                                        referencedSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                                        referencedSOPInstanceUID: "1.2.840.10008.1.1.1",
                                        referencedTransferSyntaxUID: DicomTransferSyntax.explicitVRLittleEndian.rawValue,
                                        instanceNumber: 1
                                    )
                                ]
                            )
                        ]
                    )
                ]
            ),
            DicomDirectoryPatient(
                patientID: "P002",
                patientName: "Roe^Richard",
                studies: [
                    DicomDirectoryStudy(
                        studyInstanceUID: "1.2.840.10008.2",
                        studyID: "STUDY2",
                        studyDate: "20260529",
                        series: [
                            DicomDirectorySeries(
                                seriesInstanceUID: "1.2.840.10008.2.1",
                                modality: "MR",
                                seriesNumber: 3,
                                images: [
                                    DicomDirectoryImage(
                                        referencedFileID: ["IMAGES", "IMG0002"],
                                        referencedSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                                        referencedSOPInstanceUID: "1.2.840.10008.2.1.1",
                                        referencedTransferSyntaxUID: DicomTransferSyntax.explicitVRLittleEndian.rawValue,
                                        instanceNumber: 1
                                    )
                                ]
                            )
                        ]
                    )
                ]
            )
        ])
    }

    /// The Referenced Image Sequence stands before the Instance Number of its record, which is read past it.
    private func makeDirectoryWithNestedSequence() -> DicomDirectory {
        var directory = makeTwoPatientDirectory()
        let references = ["1.2.840.10008.1.1.8", "1.2.840.10008.1.1.9"].map {
            DicomSequenceItem(dataSet: DicomDataSet(elements: [DicomDataElement(tag: 0x0008_1155, vr: .UI, value: .strings([$0]))]))
        }
        directory.patients[0].studies[0].series[0].images[0].keys = [
            DicomDataElement(tag: DicomDirectoryUndefinedLengthFixture.referencedImageSequence, vr: .SQ, value: .sequence(references))
        ]
        return directory
    }

    private func makeTwoSeriesDirectory() -> DicomDirectory {
        DicomDirectory(patients: [DicomDirectoryPatient(patientID: "P1", studies: [
            DicomDirectoryStudy(studyInstanceUID: "1.2.1", series: (1...2).map { (series: Int) in
                DicomDirectorySeries(seriesInstanceUID: "1.2.1.\(series)", modality: "CT", seriesNumber: series, images: (1...2).map { (image: Int) in
                    DicomDirectoryImage(referencedFileID: ["E\(series)", "I\(image)"], instanceNumber: image)
                })
            })
        ])])
    }

    /// `data` with the next-record offset of each key naming the record of its value, both in file order.
    private func settingNextRecords(_ nextRecords: [Int: Int], in data: Data) throws -> Data {
        let items = directoryRecordItems(in: data)
        var patched = data
        for (record, next) in nextRecords {
            let value = try XCTUnwrap(elementValueOffset(tag: Tags.offsetOfNextDirectoryRecord, in: data, range: items[record].range))
            patched.replaceSubrange(value..<value + 4, with: uint32Data(UInt32(items[next].itemStart)))
        }
        return patched
    }

    private func makeSinglePatientDirectory() -> DicomDirectory {
        var directory = makeTwoPatientDirectory()
        directory.patients = Array(directory.patients.prefix(1))
        return directory
    }

    private func readUL(tag: Int, in data: Data, range: Range<Int>? = nil) -> UInt32? {
        guard let valueOffset = elementValueOffset(tag: tag, in: data, range: range ?? 0..<data.count) else {
            return nil
        }
        return UInt32(data[valueOffset]) |
            UInt32(data[valueOffset + 1]) << 8 |
            UInt32(data[valueOffset + 2]) << 16 |
            UInt32(data[valueOffset + 3]) << 24
    }

    private func elementValueOffset(tag: Int, in data: Data, range: Range<Int>) -> Int? {
        let group = UInt16((tag >> 16) & 0xFFFF)
        let element = UInt16(tag & 0xFFFF)
        let header = Data([
            UInt8(group & 0x00FF), UInt8(group >> 8),
            UInt8(element & 0x00FF), UInt8(element >> 8),
            0x55, 0x4C, 0x04, 0x00
        ])
        return data[range].range(of: header)?.upperBound
    }

    private func directoryRecordItems(in data: Data) -> [(itemStart: Int, range: Range<Int>)] {
        var items: [(Int, Range<Int>)] = []
        var searchOffset = 0
        let itemTag = Data([0xFE, 0xFF, 0x00, 0xE0])
        while let range = data[searchOffset..<data.count].range(of: itemTag) {
            let itemStart = range.lowerBound
            let lengthOffset = itemStart + 4
            let length = Int(UInt32(data[lengthOffset]) |
                UInt32(data[lengthOffset + 1]) << 8 |
                UInt32(data[lengthOffset + 2]) << 16 |
                UInt32(data[lengthOffset + 3]) << 24)
            let itemEnd = itemStart + 8 + length
            items.append((itemStart, itemStart..<itemEnd))
            searchOffset = itemEnd
        }
        return items
    }

    private func explicitStringElement(tag: Int, vr: String, value: Data) -> Data {
        var padded = value
        if !padded.count.isMultiple(of: 2) {
            padded.append(0x20)
        }
        return tagData(tag) + Data(vr.utf8) + uint16Data(UInt16(padded.count)) + padded
    }

    private func explicitLongElement(tag: Int, vr: String, value: Data) -> Data {
        tagData(tag) + Data(vr.utf8) + Data([0, 0]) + uint32Data(UInt32(value.count)) + value
    }

    private func tagData(_ tag: Int) -> Data {
        uint16Data(UInt16((tag >> 16) & 0xFFFF)) + uint16Data(UInt16(tag & 0xFFFF))
    }

    private func uint16Data(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    private func uint32Data(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8(value >> 24)
        ])
    }
}

private enum Tags {
    static let offsetOfFirstRootRecord = 0x00041200
    static let offsetOfLastRootRecord = 0x00041202
    static let offsetOfNextDirectoryRecord = 0x00041400
    static let offsetOfLowerLevelDirectoryEntity = 0x00041420
}
