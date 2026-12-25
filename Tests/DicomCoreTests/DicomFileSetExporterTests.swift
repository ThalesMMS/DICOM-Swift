//
//  DicomFileSetExporterTests.swift
//  DicomCoreTests
//
//  Checks reopenable DICOM file sets, unique file references, and preservation of export failure
//  details.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import XCTest
import ZIPFoundation
@testable import DicomCore

final class DicomFileSetExporterTests: XCTestCase {
    func testExportCreatesReopenableFileSetWithCollisionFreeReferences() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstDirectory = root.appendingPathComponent("first", isDirectory: true)
        let secondDirectory = root.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        let first = firstDirectory.appendingPathComponent("image.dcm")
        let second = secondDirectory.appendingPathComponent("image.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1", instanceNumber: 1).write(to: first)
        try makePart10Data(sopInstanceUID: "2.25.2", instanceNumber: 2).write(to: second)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(files: [second, first], to: destination)

        XCTAssertEqual(result.applicationProfile, "STD-GEN-ZIP-MAIL")
        XCTAssertEqual(result.instanceCount, 2)
        let archive = try Archive(url: destination, accessMode: .read)
        XCTAssertEqual(Array(archive).map(\.path), ["DICOMDIR", "IMAGES/I0000001", "IMAGES/I0000002"])

        let directoryEntry = try XCTUnwrap(archive["DICOMDIR"])
        var directoryData = Data()
        _ = try archive.extract(directoryEntry) { directoryData.append($0) }
        let directory = try DicomDirectoryReader.read(data: directoryData)
        let images = try XCTUnwrap(directory.patients.first?.studies.first?.series.first?.images)
        XCTAssertEqual(images.map(\.referencedFileID), [["IMAGES", "I0000001"], ["IMAGES", "I0000002"]])
        XCTAssertEqual(Set(images.compactMap(\.referencedSOPInstanceUID)), ["2.25.1", "2.25.2"])
        XCTAssertEqual(directory.patients.first?.studies.first?.studyDescription, "HEAD")
    }

    func testExportRejectsUnsupportedSOPClassWithoutLeavingArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("report.dcm")
        // Verification is not a storage SOP Class and has no PS3.3 F.4 directory record.
        try makePart10Data(sopClassUID: "1.2.840.10008.1.1").write(to: source)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        await XCTAssertThrowsErrorAsync(
            try await DicomFileSetExporter().export(files: [source], to: destination)
        ) { error in
            guard case DicomFileSetExporter.ExportError.unsupportedSOPClass = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func test_unsupportedFileMetaSOPClass_preservesExportErrorAndFileName() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("mismatched.dcm")
        let unsupported = "1.2.840.10008.1.1"
        try makePart10Data(fileMetaSOPClassUID: unsupported).write(to: source)
        let destination = root.appendingPathComponent("DICOM.ZIP")
        await XCTAssertThrowsErrorAsync(try await DicomFileSetExporter().export(files: [source], to: destination)) { error in
            guard case DicomFileSetExporter.ExportError.unsupportedSOPClass(let file, let uid) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(file, "mismatched.dcm")
            XCTAssertEqual(uid, unsupported)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testExportPreflightsCapacityWithoutLeavingArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("image.dcm")
        try makePart10Data().write(to: source)
        let destination = root.appendingPathComponent("DICOM.ZIP")
        let exporter = DicomFileSetExporter(availableCapacity: { _ in 1 })

        await XCTAssertThrowsErrorAsync(try await exporter.export(files: [source], to: destination)) { error in
            guard case DicomFileSetExporter.ExportError.insufficientSpace = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func test_missingRecordKey_preservesTheExportErrorAndIssueDetail() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("missing-key.dcm")
        // A report without its Completion Flag.
        try makePart10Data(sopClassUID: "1.2.840.10008.5.1.4.1.1.88.11", modality: "SR").write(to: source)
        let destination = root.appendingPathComponent("DICOM.ZIP")
        await XCTAssertThrowsErrorAsync(try await DicomFileSetExporter().export(files: [source], to: destination)) { error in
            guard case DicomFileSetExporter.ExportError.inconsistentHierarchy(let reason) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("missingRecordKey"))
            XCTAssertTrue(reason.contains("0040A491"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    /// IsiX issue #3872: these classes had no record, and one such object refused the whole selection. Their Instance
    /// Number may be empty (Type 2), while the record needs one.
    func test_imagesOfEveryModality_areIndexedWithOrWithoutInstanceNumber() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let classes = [("US", "6.1"), ("DX", "1.1"), ("MG", "1.2"), ("XA", "12.1"), ("RF", "12.2"), ("NM", "20"), ("PT", "128"), ("CT", "2")]
        var files: [URL] = []
        var sources: Set<Data> = []
        for (index, (modality, suffix)) in classes.enumerated() {
            for (instance, number) in [2, nil, 1, nil].enumerated() {
                let data = try makePart10Data(sopClassUID: "1.2.840.10008.5.1.4.1.1." + suffix,
                    sopInstanceUID: "2.25.\(index + 1)0\(instance)", instanceNumber: number, modality: modality,
                    seriesInstanceUID: "2.25.\(index + 1)000")
                let file = root.appendingPathComponent("\(modality)\(instance).dcm")
                try data.write(to: file)
                files.append(file)
                sources.insert(data)
            }
        }
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(files: files, to: destination)
        let folder = try await DicomFileSet.build(files: files, destination: root.appendingPathComponent("folder"),
                                                  fileSetID: "ISIS_EXPORT")

        XCTAssertEqual(result.instanceCount, files.count)
        XCTAssertEqual(folder.recordTypes, ["IMAGE": files.count])
        let archive = try Archive(url: destination, accessMode: .read)
        func contents(_ path: String) throws -> Data {
            var data = Data()
            _ = try archive.extract(try XCTUnwrap(archive[path])) { data.append($0) }
            return data
        }
        let exported = try Array(archive).map(\.path).filter { $0 != "DICOMDIR" }.map(contents)
        XCTAssertEqual(Set(exported), sources)
        for data in [try contents("DICOMDIR"), try Data(contentsOf: folder.directoryFileURL)] {
            let series = try DicomDirectoryReader.read(data: data).patients.flatMap(\.studies).flatMap(\.series)
            XCTAssertEqual(Set(series.compactMap(\.modality)), Set(classes.map { $0.0 }))
            // The numbers of the objects, and the first ones free for the others.
            for one in series { XCTAssertEqual(one.images.map(\.instanceNumber), [2, 3, 1, 4], one.modality ?? "") }
        }
    }

    func test_unsupportedKindMessage_saysWhatToDoWithoutTheUID() throws {
        let zip = DicomFileSetExporter.ExportError.unsupportedSOPClass(file: "raw.dcm", uid: "1.2.840.10008.5.1.4.1.1.66")
        let folder = DicomFileSet.Error.unsupportedSOPClass("1.2.840.10008.5.1.4.1.1.66")
        XCTAssertTrue(zip.localizedDescription.hasPrefix("raw.dcm is not an image, report or other kind of object"))
        XCTAssertTrue(zip.localizedDescription.contains("DICOM ZIP without DICOMDIR"))
        XCTAssertTrue(folder.localizedDescription.contains("DICOM ZIP without DICOMDIR"))
    }

    func testExportRejectsConflictingSeriesMetadataWithoutLeavingArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.dcm")
        let second = root.appendingPathComponent("second.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1", modality: "CT").write(to: first)
        try makePart10Data(sopInstanceUID: "2.25.2", modality: "MR").write(to: second)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        await XCTAssertThrowsErrorAsync(
            try await DicomFileSetExporter().export(files: [first, second], to: destination)
        ) { error in
            guard case DicomFileSetExporter.ExportError.inconsistentHierarchy = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testExportKeepsEveryPatientNameOfAPatientIDAcrossStudies() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.dcm")
        let second = root.appendingPathComponent("second.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1").write(to: first)
        try makePart10Data(
            sopInstanceUID: "2.25.2",
            patientName: "Doe^Jane^M",
            studyInstanceUID: "2.25.20",
            seriesInstanceUID: "2.25.21"
        ).write(to: second)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(files: [first, second], to: destination)

        XCTAssertEqual(result.instanceCount, 2)
        let archive = try Archive(url: destination, accessMode: .read)
        var directoryData = Data()
        _ = try archive.extract(try XCTUnwrap(archive["DICOMDIR"])) { directoryData.append($0) }
        let directory = try DicomDirectoryReader.read(data: directoryData)
        XCTAssertEqual(directory.patients.map(\.patientID), ["PATIENT1", "PATIENT1"])
        XCTAssertEqual(directory.patients.map(\.patientName), ["Doe^Jane", "Doe^Jane^M"])
        XCTAssertEqual(directory.patients.map { $0.studies.map(\.studyInstanceUID) }, [["2.25.10"], ["2.25.20"]])
    }

    func testExportKeepsAStudyWhoseFilesOmitThePatientNameInOnePatientRecord() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let named = root.appendingPathComponent("named.dcm")
        let unnamed = root.appendingPathComponent("unnamed.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1").write(to: named)
        try makePart10Data(sopInstanceUID: "2.25.2", patientName: "").write(to: unnamed)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(files: [named, unnamed], to: destination)

        XCTAssertEqual(result.instanceCount, 2)
        let archive = try Archive(url: destination, accessMode: .read)
        var directoryData = Data()
        _ = try archive.extract(try XCTUnwrap(archive["DICOMDIR"])) { directoryData.append($0) }
        let directory = try DicomDirectoryReader.read(data: directoryData)
        XCTAssertEqual(directory.patients.map(\.patientName), ["Doe^Jane"])
        XCTAssertEqual(directory.patients.map { $0.studies.map(\.studyInstanceUID) }, [["2.25.10"]])
        XCTAssertEqual(directory.patients.first?.studies.first?.series.first?.images.count, 2)
    }

    /// IsiX issue #3866. The archive and the folder write the same records.
    func test_accentedAndPlainPatients_areReadBackWithTheirCharacterSets() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let patients = [
            ("DOE^JANE", "HEAD", nil), ("JOÃO^TESTE", "TC TÓRAX", "ISO_IR 100"), ("山田^太郎", "頭部", "ISO_IR 192")
        ] as [(name: String, description: String, characterSet: String?)]
        var files: [URL] = []
        for (index, patient) in patients.enumerated() {
            let file = root.appendingPathComponent("\(index).dcm")
            try makePart10Data(
                sopInstanceUID: "2.25.\(index + 1)", patientName: patient.name,
                studyInstanceUID: "2.25.\(index)10", seriesInstanceUID: "2.25.\(index)11",
                studyDescription: patient.description, characterSet: patient.characterSet
            ).write(to: file)
            files.append(file)
        }

        let destination = root.appendingPathComponent("DICOM.ZIP")
        _ = try await DicomFileSetExporter().export(files: files, to: destination)
        let archive = try Archive(url: destination, accessMode: .read)
        var archived = Data()
        _ = try archive.extract(try XCTUnwrap(archive["DICOMDIR"])) { archived.append($0) }
        let folder = try await DicomFileSet.build(
            files: files, destination: root.appendingPathComponent("folder"), fileSetID: "ISIS_EXPORT"
        )

        for data in [archived, try Data(contentsOf: folder.directoryFileURL)] {
            let directory = try DicomDirectoryReader.read(data: data)
            for patient in patients {
                let read = directory.patients.first { $0.patientName == patient.name }
                XCTAssertEqual(read?.studies.map(\.studyDescription), [patient.description], patient.name)
            }
            // One PATIENT and one STUDY record per declared set, and none for the ASCII patient.
            for characterSet in ["ISO_IR 100", "ISO_IR 192"] {
                XCTAssertEqual(occurrences(of: characterSet, in: data), 2, characterSet)
            }
        }
    }

    /// IsiX issue #3921: the documents an app saved before may hold only the given name, no Patient ID or a time
    /// without its fraction. The records take the images' values and the files stay as they are.
    func test_documentsThatStateTheStudyOtherwise_areExportedUnderTheValuesOfItsImages() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let title = DicomDataElement(tag: 0x0040_A043, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0008_0100, vr: .SH, value: .strings(["113000"])),
            DicomDataElement(tag: 0x0008_0102, vr: .SH, value: .strings(["DCM"])),
            DicomDataElement(tag: 0x0008_0104, vr: .LO, value: .strings(["Of Interest"]))
        ]))]))
        let content = [
            DicomDataElement(tag: 0x0008_0023, vr: .DA, value: .strings(["20260825"])),
            DicomDataElement(tag: 0x0008_0033, vr: .TM, value: .strings(["120000"]))
        ]
        let sources: [Data] = [
            // The first by its UIDs is a document.
            try makePart10Data(
                sopClassUID: "1.2.840.10008.5.1.4.1.1.88.11", sopInstanceUID: "2.25.1", modality: "SR",
                patientID: "OTHER", patientName: "JOAO CARLOS", seriesInstanceUID: "2.25.100", studyTime: "101530",
                studyDescription: "REPORT", extra: content + [
                    title, DicomDataElement(tag: 0x0040_A491, vr: .CS, value: .strings(["COMPLETE"])),
                    DicomDataElement(tag: 0x0040_A493, vr: .CS, value: .strings(["UNVERIFIED"]))
                ]
            ),
            try makePart10Data(
                sopInstanceUID: "2.25.2", patientName: "SILVA^JOAO^CARLOS^^", seriesInstanceUID: "2.25.200",
                studyTime: "101530.123"
            ),
            try makePart10Data(
                sopInstanceUID: "2.25.3", patientID: nil, patientName: "SILVA^JOAO^CARLOS", seriesInstanceUID: "2.25.200",
                studyTime: "101530"
            ),
            try makePart10Data(
                sopClassUID: "1.2.840.10008.5.1.4.1.1.88.59", sopInstanceUID: "2.25.4", modality: "KO",
                patientName: "SILVA^JOAO CARLOS", seriesInstanceUID: "2.25.300", studyTime: "101530",
                extra: content + [title]
            ),
            try makePart10Data(
                sopClassUID: "1.2.840.10008.5.1.4.1.1.481.3", sopInstanceUID: "2.25.5", modality: "RTSTRUCT",
                patientID: nil, patientName: "", seriesInstanceUID: "2.25.400", studyTime: "", extra: [
                    DicomDataElement(tag: 0x3006_0002, vr: .SH, value: .strings(["RTSTRUCT"])),
                    DicomDataElement(tag: 0x3006_0008, vr: .DA, value: .strings(["20260825"])),
                    DicomDataElement(tag: 0x3006_0009, vr: .TM, value: .strings(["120000"]))
                ]
            )
        ]
        let files = try sources.enumerated().map { index, data in
            let file = root.appendingPathComponent("\(index).dcm")
            try data.write(to: file)
            return file
        }
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(files: files, to: destination)

        XCTAssertEqual(result.instanceCount, files.count)
        let archive = try Archive(url: destination, accessMode: .read)
        func contents(_ path: String) throws -> Data {
            var data = Data()
            _ = try archive.extract(try XCTUnwrap(archive[path])) { data.append($0) }
            return data
        }
        let directory = try DicomDirectoryReader.read(data: contents("DICOMDIR"))
        XCTAssertEqual(directory.patients.count, 1)
        let patient = try XCTUnwrap(directory.patients.first)
        XCTAssertEqual(patient.patientID, "PATIENT1")
        XCTAssertEqual(patient.patientName, "SILVA^JOAO^CARLOS^^")
        XCTAssertEqual(patient.studies.count, 1)
        XCTAssertEqual(patient.studies.first?.studyTime, "101530.123")
        XCTAssertEqual(patient.studies.first?.studyDescription, "HEAD")
        XCTAssertEqual(patient.studies.first?.series.map(\.modality), ["SR", "CT", "KO", "RTSTRUCT"])
        let exported = try Array(archive).map(\.path).filter { $0 != "DICOMDIR" }.map(contents)
        XCTAssertEqual(Set(exported), Set(sources))

        // IsiX issue #4563: the folder has the same records, also when the documents are added to it later.
        let folder = try await DicomFileSet.build(files: files, destination: root.appendingPathComponent("folder"), fileSetID: "ISIS_EXPORT")
        let images = try await DicomFileSet.build(files: Array(files[1...2]), destination: root.appendingPathComponent("images"),
                                                  fileSetID: "ISIS_EXPORT")
        let completed = try await DicomFileSet.add(files: [files[0]] + files[3...4], toFileSetAt: images.rootURL)
        for result in [folder, completed] {
            XCTAssertEqual(result.instanceCount, files.count)
            let written = try DicomDirectoryReader.read(from: result.directoryFileURL)
            XCTAssertEqual(written.patients.map(\.patientID), ["PATIENT1"])
            XCTAssertEqual(written.patients.map(\.patientName), ["SILVA^JOAO^CARLOS^^"])
            let studies = written.patients.flatMap(\.studies)
            XCTAssertEqual(studies.map(\.studyTime), ["101530.123"])
            XCTAssertEqual(studies.map(\.studyDescription), ["HEAD"])
            XCTAssertEqual(Set(studies.flatMap(\.series).compactMap(\.modality)), ["SR", "CT", "KO", "RTSTRUCT"])
        }
    }

    func test_imagesOfOneStudyWithDifferentPatientIDs_areRefused() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.dcm")
        let second = root.appendingPathComponent("second.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1").write(to: first)
        try makePart10Data(sopInstanceUID: "2.25.2", patientID: "PATIENT2").write(to: second)
        let destination = root.appendingPathComponent("DICOM.ZIP")
        let folder = root.appendingPathComponent("folder")

        await XCTAssertThrowsErrorAsync(
            try await DicomFileSet.build(files: [first, second], destination: folder, fileSetID: "ISIS_EXPORT")
        ) { error in
            guard case DicomFileSet.Error.inconsistentFileSet = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        await XCTAssertThrowsErrorAsync(
            try await DicomFileSetExporter().export(files: [first, second], to: destination)
        ) { error in
            guard case DicomFileSetExporter.ExportError.inconsistentHierarchy = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    /// IsiX issue #3870: a study de-identified by the app, or received without Patient ID, had no DICOMDIR.
    func test_studiesWithoutPatientID_getARecordEachAndKeepTheirFiles() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        // Two files of one study, one with an empty attribute and one without it, and another study of the same name.
        let sources = [
            try makePart10Data(sopInstanceUID: "2.25.1", patientID: nil, patientName: "ANONYMOUS"),
            try makePart10Data(sopInstanceUID: "2.25.2", patientID: "", patientName: "ANONYMOUS"),
            try makePart10Data(sopInstanceUID: "2.25.3", patientID: nil, patientName: "ANONYMOUS",
                               studyInstanceUID: "2.25.20", seriesInstanceUID: "2.25.21"),
            try makePart10Data(sopInstanceUID: "2.25.4", studyInstanceUID: "2.25.30", seriesInstanceUID: "2.25.31")
        ]
        let files = try sources.enumerated().map { index, data in
            let file = root.appendingPathComponent("\(index).dcm")
            try data.write(to: file)
            return file
        }
        let destination = root.appendingPathComponent("DICOM.ZIP")

        _ = try await DicomFileSetExporter().export(files: files, to: destination)
        let folder = try await DicomFileSet.build(files: files, destination: root.appendingPathComponent("folder"), fileSetID: "ISIS_EXPORT")

        let archive = try Archive(url: destination, accessMode: .read)
        func contents(_ path: String) throws -> Data {
            var data = Data()
            _ = try archive.extract(try XCTUnwrap(archive[path])) { data.append($0) }
            return data
        }
        let exported = try Array(archive).map(\.path).filter { $0 != "DICOMDIR" }.map(contents)
        XCTAssertEqual(Set(exported), Set(sources))
        for data in [try contents("DICOMDIR"), try Data(contentsOf: folder.directoryFileURL)] {
            let patients = try DicomDirectoryReader.read(data: data).patients
            XCTAssertEqual(Set(patients.map(\.patientID)), ["2.25.10", "2.25.20", "PATIENT1"])
            XCTAssertEqual(patients.count, 3)
            XCTAssertTrue(patients.allSatisfy { $0.studies.count == 1 })
            let study = patients.first { $0.patientID == "2.25.10" }?.studies.first
            XCTAssertEqual(study?.series.first?.images.count, 2)
        }
    }

    func testExportRejectsConflictingPatientNamesWithinAStudyWithoutLeavingArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.dcm")
        let second = root.appendingPathComponent("second.dcm")
        try makePart10Data(sopInstanceUID: "2.25.1").write(to: first)
        try makePart10Data(sopInstanceUID: "2.25.2", patientName: "Doe^Jane^M").write(to: second)
        let destination = root.appendingPathComponent("DICOM.ZIP")

        await XCTAssertThrowsErrorAsync(
            try await DicomFileSetExporter().export(files: [first, second], to: destination)
        ) { error in
            guard case DicomFileSetExporter.ExportError.inconsistentHierarchy = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testExportHonorsCancellationWithoutLeavingArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("image.dcm")
        try makePart10Data().write(to: source)
        let destination = root.appendingPathComponent("DICOM.ZIP")
        let task = Task {
            try await DicomFileSetExporter().export(files: [source], to: destination)
        }
        task.cancel()

        await XCTAssertThrowsErrorAsync(try await task.value) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testExportExternalFixtureWhenConfigured() async throws {
        guard let sourcePath = ProcessInfo.processInfo.environment["DICOM_FILESET_FIXTURE"] else {
            throw XCTSkip("Set DICOM_FILESET_FIXTURE to validate a real Part 10 instance.")
        }
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("DICOM.ZIP")

        let result = try await DicomFileSetExporter().export(
            files: [URL(fileURLWithPath: sourcePath)],
            to: destination
        )

        XCTAssertEqual(result.instanceCount, 1)
        XCTAssertNotNil(try Archive(url: destination, accessMode: .read)["DICOMDIR"])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dicom-fileset-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makePart10Data(
        sopClassUID: String = "1.2.840.10008.5.1.4.1.1.2",
        sopInstanceUID: String = "2.25.1",
        instanceNumber: Int? = 1,
        modality: String = "CT",
        fileMetaSOPClassUID: String? = nil,
        patientID: String? = "PATIENT1",
        patientName: String = "Doe^Jane",
        studyInstanceUID: String = "2.25.10",
        seriesInstanceUID: String = "2.25.11",
        studyTime: String = "120000",
        studyDescription: String = "HEAD",
        characterSet: String? = nil,
        extra: [DicomDataElement] = []
    ) throws -> Data {
        var dataSet = DicomDataSet(elements: [
            string(.sopClassUID, .UI, sopClassUID),
            string(.sopInstanceUID, .UI, sopInstanceUID),
            string(.patientName, .PN, patientName),
            string(.studyInstanceUID, .UI, studyInstanceUID),
            string(.studyID, .SH, "STUDY1"),
            string(.studyDate, .DA, "20260824"),
            string(.studyTime, .TM, studyTime),
            string(.studyDescription, .LO, studyDescription),
            string(.accessionNumber, .SH, "ACC1"),
            string(.seriesInstanceUID, .UI, seriesInstanceUID),
            string(.modality, .CS, modality),
            DicomDataElement(tag: DicomTag.seriesNumber.rawValue, vr: .IS, value: .signedIntegers([1])),
            DicomDataElement(tag: DicomTag.instanceNumber.rawValue, vr: .IS, value: .signedIntegers([instanceNumber ?? 1])),
            DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
            string(.photometricInterpretation, .CS, "MONOCHROME2"),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16])),
            DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([16])),
            DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([15])),
            DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(Data([0x2A, 0x00])))
        ])
        if instanceNumber == nil { dataSet.remove(.instanceNumber) }
        if let patientID { dataSet.set(string(.patientID, .LO, patientID)) }
        for element in extra { dataSet.set(element) }
        if let characterSet { dataSet.set(string(.specificCharacterSet, .CS, characterSet)) }
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: fileMetaSOPClassUID ?? sopClassUID,
                mediaStorageSOPInstanceUID: sopInstanceUID
            )
        )
    }

    private func occurrences(of text: String, in data: Data) -> Int {
        String(decoding: data, as: UTF8.self).components(separatedBy: text).count - 1
    }

    private func string(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ errorHandler: (any Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Expected expression to throw")
    } catch {
        errorHandler(error)
    }
}
