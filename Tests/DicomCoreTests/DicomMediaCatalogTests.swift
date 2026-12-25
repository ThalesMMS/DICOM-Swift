//
//  DicomMediaCatalogTests.swift
//  DicomCoreTests
//
//  Checks ZIP media cataloging, temporary-directory ownership, and classification of non-renderable
//  objects.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation
import XCTest
import ZIPFoundation
@testable import DicomCore

final class DicomMediaCatalogTests: XCTestCase {
    func testCatalogsDirectoryMediaAsRenderableSeries() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-directory")
        defer { try? FileManager.default.removeItem(at: root) }

        let imageURL = root.appendingPathComponent("image-1.dcm")
        try makePart10Image(patientName: "DOE^JANE",
                            patientID: "P-1",
                            studyInstanceUID: "2.25.1",
                            seriesInstanceUID: "2.25.2",
                            sopInstanceUID: "2.25.3")
            .write(to: imageURL)

        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: root)
        let instance = try XCTUnwrap(catalog.instances.first)

        XCTAssertEqual(catalog.sourceKind, .directory)
        XCTAssertEqual(catalog.instances.count, 1)
        XCTAssertEqual(instance.fileURL?.standardizedFileURL, imageURL.standardizedFileURL)
        XCTAssertEqual(instance.patientName, "DOE^JANE")
        XCTAssertEqual(instance.patientID, "P-1")
        XCTAssertEqual(instance.modality, "CT")
        XCTAssertTrue(instance.hasRenderablePixels)
        XCTAssertFalse(instance.isSpecialObject)
    }

    func testCatalogsDICOMDIRThroughReferencedFiles() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-dicomdir")
        let imageDirectory = root.appendingPathComponent("IMAGES", isDirectory: true)
        let imageURL = imageDirectory.appendingPathComponent("IMG0001")
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        try makePart10Image(patientName: "DOE^JANE",
                            patientID: "P-1",
                            studyInstanceUID: "2.25.10",
                            seriesInstanceUID: "2.25.11",
                            sopInstanceUID: "2.25.12")
            .write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: root) }

        let directory = DicomDirectory(fileSetID: "MEDIA",
                                       patients: [
                                        DicomDirectoryPatient(
                                            patientID: "P-1",
                                            patientName: "DOE^JANE",
                                            studies: [
                                                DicomDirectoryStudy(
                                                    studyInstanceUID: "2.25.10",
                                                    studyID: "STUDY1",
                                                    studyDate: "20260529",
                                                    series: [
                                                        DicomDirectorySeries(
                                                            seriesInstanceUID: "2.25.11",
                                                            modality: "CT",
                                                            seriesNumber: 1,
                                                            images: [
                                                                DicomDirectoryImage(
                                                                    referencedFileID: ["IMAGES", "IMG0001"],
                                                                    referencedSOPClassUID: DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID,
                                                                    referencedSOPInstanceUID: "2.25.12",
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
        try DicomDirectoryWriter.write(directory, to: root.appendingPathComponent("DICOMDIR"))

        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: root)
        let instance = try XCTUnwrap(catalog.instances.first)

        XCTAssertEqual(catalog.sourceKind, .dicomDirectory)
        XCTAssertEqual(catalog.instances.count, 1)
        XCTAssertEqual(instance.fileURL, imageURL.standardizedFileURL)
        XCTAssertEqual(instance.studyInstanceUID, "2.25.10")
        XCTAssertEqual(instance.seriesInstanceUID, "2.25.11")
        XCTAssertEqual(instance.instanceNumber, 1)
        XCTAssertTrue(instance.hasRenderablePixels)
    }

    func test_dicomDirectoryOfUndefinedLength_listsTheSameInstances() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-undefined-length")
        defer { try? FileManager.default.removeItem(at: root) }
        try makePart10Image(patientName: "DOE^JANE", patientID: "P-1", studyInstanceUID: "2.25.40", seriesInstanceUID: "2.25.41",
                            sopInstanceUID: "2.25.42").write(to: root.appendingPathComponent("IMG1"))
        let directory = DicomDirectory(patients: (1...2).map { patient in
            DicomDirectoryPatient(patientID: "P-\(patient)", studies: [
                DicomDirectoryStudy(studyInstanceUID: "2.25.\(patient)40", series: [
                    DicomDirectorySeries(seriesInstanceUID: "2.25.\(patient)41", modality: "CT", images: [
                        DicomDirectoryImage(referencedFileID: ["IMG\(patient)"], referencedSOPInstanceUID: "2.25.\(patient)42")
                    ])
                ])
            ])
        })
        let directoryURL = root.appendingPathComponent("DICOMDIR")
        try DicomDirectoryWriter.write(directory, to: directoryURL)
        let expected = try DicomMediaCatalogBuilder().catalogSynchronously(from: root)
        XCTAssertEqual(expected.instances.count, 2)

        for (sequence, items) in [(true, true), (true, false), (false, true)] {
            try DicomDirectoryUndefinedLengthFixture.data(from: directory, undefinedSequence: sequence, undefinedItems: items)
                .write(to: directoryURL)
            XCTAssertEqual(try DicomMediaCatalogBuilder().catalogSynchronously(from: root), expected,
                           "undefined sequence \(sequence), undefined items \(items)")
        }
    }

    func test_dicomDirectory_doesNotReadLinkedFilesOutsideTheMediaOrExposeFolders() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-confined")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("MEDIA", isDirectory: true)
        let outside = root.appendingPathComponent("MEDIAOTHER", isDirectory: true)
        for directory in [folder, outside, folder.appendingPathComponent("FOLDER")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try makePart10Image(patientName: "OUTSIDE", patientID: "OTHER",
                            studyInstanceUID: "2.25.12", seriesInstanceUID: "2.25.13",
                            sopInstanceUID: "2.25.14").write(to: outside.appendingPathComponent("IMG"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("LINK"), withDestinationURL: outside)
        let records = [
            DicomDirectoryImage(referencedFileID: ["LINK", "IMG"], referencedSOPInstanceUID: "2.25.10"),
            DicomDirectoryImage(referencedFileID: ["FOLDER"], referencedSOPInstanceUID: "2.25.11")
        ]
        let series = DicomDirectorySeries(seriesInstanceUID: "2.25.2", images: records)
        let study = DicomDirectoryStudy(studyInstanceUID: "2.25.1", series: [series])
        let patient = DicomDirectoryPatient(patientID: "INSIDE", studies: [study])
        try DicomDirectoryWriter.write(DicomDirectory(patients: [patient]), to: folder.appendingPathComponent("DICOMDIR"))
        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: folder)
        XCTAssertEqual(catalog.instances.count, 2)
        XCTAssertTrue(catalog.instances.allSatisfy { $0.fileURL == nil && $0.patientID == "INSIDE" })
    }

    /// Issue #3939: a disc copied with its names in lowercase. The path the catalog gives is the one on the media, which
    /// holds also where the volume tells the cases apart.
    func test_dicomDirectory_findsFilesWhoseNamesDifferOnlyInCase() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-lowercase")
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("media", isDirectory: true)
        let folder = media.appendingPathComponent("dicom", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        for directory in [folder, outside] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func image(_ sopInstanceUID: String) throws -> Data {
            try makePart10Image(patientName: "DOE^JANE", patientID: "P-1", studyInstanceUID: "2.25.39390",
                                seriesInstanceUID: "2.25.39391", sopInstanceUID: sopInstanceUID)
        }
        try image("2.25.1").write(to: folder.appendingPathComponent("im000001"))
        try image("2.25.2").write(to: folder.appendingPathComponent("IM000002"))
        try image("2.25.3").write(to: outside.appendingPathComponent("im000003"))
        try FileManager.default.createSymbolicLink(
            at: media.appendingPathComponent("link"), withDestinationURL: outside
        )
        let fileIDs = [["DICOM", "IM000001"], ["DICOM", "IM000002"], ["LINK", "IM000003"], ["DICOM", "IM000004"]]
        let images = fileIDs.enumerated().map { index, fileID in
            DicomDirectoryImage(referencedFileID: fileID, referencedSOPInstanceUID: "2.25.\(index + 1)")
        }
        let directory = DicomDirectory(patients: [DicomDirectoryPatient(patientID: "P-1", studies: [
            DicomDirectoryStudy(studyInstanceUID: "2.25.39390", series: [
                DicomDirectorySeries(seriesInstanceUID: "2.25.39391", modality: "CT", images: images)
            ])
        ])])
        try DicomDirectoryWriter.write(directory, to: media.appendingPathComponent("dicomdir"))

        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: media.appendingPathComponent("dicomdir"))

        let paths = Dictionary(uniqueKeysWithValues: catalog.instances.map {
            ($0.sopInstanceUID, $0.fileURL?.pathComponents.suffix(2).joined(separator: "/"))
        })
        XCTAssertEqual(paths, ["2.25.1": "dicom/im000001", "2.25.2": "dicom/IM000002", "2.25.3": nil, "2.25.4": nil])
        XCTAssertEqual(catalog.instances.filter { $0.fileSize > 0 }.count, 2)
    }

    /// Two entries that differ only in case, which a volume that ignores it cannot hold, so the listing says so.
    func test_dicomDirectory_withNamesThatDifferOnlyInCase_takesTheExactOneOrNone() throws {
        for (names, expected) in [(["Im1", "iM1"], nil), (["Im1", "IM1"], "IM1"), (["im1"], "im1")] as [([String], String?)] {
            let root = try makeTemporaryDirectory(prefix: "catalog-ambiguous")
            defer { try? FileManager.default.removeItem(at: root) }
            try makePart10Image(patientName: "DOE^JANE", patientID: "P-1", studyInstanceUID: "2.25.39392",
                                seriesInstanceUID: "2.25.39393", sopInstanceUID: "2.25.39394")
                .write(to: root.appendingPathComponent(expected ?? "Im1"))
            let directory = DicomDirectory(patients: [DicomDirectoryPatient(patientID: "P-1", studies: [
                DicomDirectoryStudy(studyInstanceUID: "2.25.39392", series: [
                    DicomDirectorySeries(seriesInstanceUID: "2.25.39393", modality: "CT", images: [
                        DicomDirectoryImage(referencedFileID: ["IM1"], referencedSOPInstanceUID: "2.25.39394")
                    ])
                ])
            ])])
            try DicomDirectoryWriter.write(directory, to: root.appendingPathComponent("DICOMDIR"))

            let catalog = try DicomMediaCatalogBuilder(fileManager: ListingFileManager(names: names))
                .catalogSynchronously(from: root)

            XCTAssertEqual(catalog.instances.map { $0.fileURL?.lastPathComponent }, [expected], "\(names)")
        }
    }

    /// Issue #3940: the read of a large medium ends when nobody waits for it, and lists no image as missing.
    func test_cancelledTask_stopsTheReadOfAFolderWithAndWithoutDICOMDIR() async throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-cancelled")
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 1...2 {
            try makePart10Image(patientName: "DOE^JANE", patientID: "P-1", studyInstanceUID: "2.25.39400",
                                seriesInstanceUID: "2.25.39401", sopInstanceUID: "2.25.3940\(index)")
                .write(to: root.appendingPathComponent("IMG\(index)"))
        }
        func assertCancelled(_ message: String) async {
            let read = Task { () throws -> DicomMediaCatalog in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await DicomMediaCatalogBuilder().catalog(from: root)
            }
            do {
                let catalog = try await read.value
                XCTFail("\(message): read \(catalog.instances.count) instances")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(message): \(error)")
            }
        }

        await assertCancelled("folder")
        let images = (1...2).map {
            DicomDirectoryImage(referencedFileID: ["IMG\($0)"], referencedSOPInstanceUID: "2.25.3940\($0)")
        }
        try DicomDirectoryWriter.write(DicomDirectory(patients: [DicomDirectoryPatient(patientID: "P-1", studies: [
            DicomDirectoryStudy(studyInstanceUID: "2.25.39400", series: [
                DicomDirectorySeries(seriesInstanceUID: "2.25.39401", modality: "CT", images: images)
            ])
        ])]), to: root.appendingPathComponent("DICOMDIR"))
        await assertCancelled("DICOMDIR")
    }

    func test_dicomDirectoryWithSharedLists_readsEachImageRecordOnce() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-shared-lists")
        defer { try? FileManager.default.removeItem(at: root) }
        let images = root.appendingPathComponent("IMAGES", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        for index in 0..<4 {
            try makePart10Image(patientName: "DOE^JANE", patientID: "P-1", studyInstanceUID: "2.25.50", seriesInstanceUID: "2.25.51",
                                sopInstanceUID: "2.25.52\(index)").write(to: images.appendingPathComponent("IMG\(index)"))
        }
        try DicomDirectorySharedListFixture.data(recordsPerLevel: 4).write(to: root.appendingPathComponent("DICOMDIR"))

        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: root)

        // One instance per file read: without the cut, 4 patients x 4 studies x 4 series x 4 images.
        XCTAssertEqual(catalog.instances.map(\.sopInstanceUID).sorted(), ["2.25.520", "2.25.521", "2.25.522", "2.25.523"])
    }

    func testCatalogsZipMediaAndReturnsCleanupRoot() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let zipURL = root.appendingPathComponent("media.zip")
        let imageData = try makePart10Image(patientName: "DOE^JANE",
                                            patientID: "P-1",
                                            studyInstanceUID: "2.25.20",
                                            seriesInstanceUID: "2.25.21",
                                            sopInstanceUID: "2.25.22")
        try makeZip(at: zipURL, entries: ["MEDIA/IMAGES/IMG0001": imageData])

        let catalog = try DicomMediaCatalogBuilder().catalogSynchronously(from: zipURL)
        defer {
            if let temporaryDirectoryURL = catalog.temporaryDirectoryURL {
                try? FileManager.default.removeItem(at: temporaryDirectoryURL)
            }
        }

        XCTAssertEqual(catalog.sourceKind, .zip)
        XCTAssertEqual(catalog.instances.count, 1)
        XCTAssertNotNil(catalog.temporaryDirectoryURL)
        XCTAssertTrue(try XCTUnwrap(catalog.instances.first).hasRenderablePixels)
    }

    func test_zipWithAnUnreadableDICOMDIR_removesTheExtractedFolder() throws {
        let root = try makeTemporaryDirectory(prefix: "catalog-zip-unreadable")
        defer { try? FileManager.default.removeItem(at: root) }
        let zipURL = root.appendingPathComponent("media.zip")
        try makeZip(at: zipURL, entries: ["MEDIA/DICOMDIR": Data(count: 200)])
        let extraction = root.appendingPathComponent("extraction", isDirectory: true)
        let fileManager = TemporaryDirectoryFileManager(temporaryDirectory: extraction)

        XCTAssertThrowsError(try DicomMediaCatalogBuilder(fileManager: fileManager).catalogSynchronously(from: zipURL)) { error in
            XCTAssertEqual(error as? DicomDirectoryError, .invalidDICOMDIR("Missing DICM marker"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: extraction.path), [])
    }

    func testSpecialObjectsAreClassifiedAsNonRenderable() {
        let instance = DicomMediaCatalogInstance(
            fileURL: nil,
            patientName: "Unknown",
            patientID: "",
            studyInstanceUID: "2.25.30",
            studyDate: "",
            studyDescription: "",
            seriesInstanceUID: "2.25.31",
            seriesDescription: "",
            modality: "",
            sopClassUID: DicomSRDocument.keyObjectSelectionDocumentStorageSOPClassUID,
            sopInstanceUID: "2.25.32",
            instanceNumber: nil,
            fileSize: 0,
            hasRenderablePixels: false
        )

        XCTAssertTrue(instance.isSpecialObject)
        XCTAssertEqual(instance.objectKindLabel, "KOS")
        XCTAssertEqual(instance.displayModality, "KOS")
        XCTAssertFalse(instance.hasRenderablePixels)
    }

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makePart10Image(patientName: String,
                                 patientID: String,
                                 studyInstanceUID: String,
                                 seriesInstanceUID: String,
                                 sopInstanceUID: String) throws -> Data {
        let dataSet = DicomDataSet(elements: [
            string(DicomTag.sopClassUID.rawValue,
                   .UI,
                   DicomDataSetWriter.defaultSecondaryCaptureImageStorageSOPClassUID),
            string(DicomTag.sopInstanceUID.rawValue, .UI, sopInstanceUID),
            string(DicomTag.patientName.rawValue, .PN, patientName),
            string(DicomTag.patientID.rawValue, .LO, patientID),
            string(DicomTag.studyDate.rawValue, .DA, "20260529"),
            string(DicomTag.studyDescription.rawValue, .LO, "CT CHEST"),
            string(DicomTag.studyInstanceUID.rawValue, .UI, studyInstanceUID),
            string(DicomTag.seriesInstanceUID.rawValue, .UI, seriesInstanceUID),
            string(DicomTag.seriesDescription.rawValue, .LO, "AXIAL"),
            string(DicomTag.modality.rawValue, .CS, "CT"),
            string(DicomTag.conversionType.rawValue, .CS, "WSD"),
            DicomDataElement(tag: DicomTag.instanceNumber.rawValue, vr: .IS, value: .strings(["1"])),
            DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
            string(DicomTag.photometricInterpretation.rawValue, .CS, "MONOCHROME2"),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([8])),
            DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([8])),
            DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([7])),
            DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data([0x7F])))
        ])

        return try DicomDataSetWriter.part10Data(from: dataSet)
    }

    private func makeZip(at url: URL, entries: [String: Data]) throws {
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        for (path, data) in entries {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
    }

    private func string(_ tag: Int, _ vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }

    private final class TemporaryDirectoryFileManager: FileManager, @unchecked Sendable {
        private let directory: URL
        override var temporaryDirectory: URL { directory }

        init(temporaryDirectory: URL) {
            directory = temporaryDirectory
            super.init()
        }
    }
}

/// Lists every folder with the given names.
private final class ListingFileManager: FileManager, @unchecked Sendable {
    private let names: [String]

    init(names: [String]) {
        self.names = names
        super.init()
    }

    override func contentsOfDirectory(atPath path: String) throws -> [String] { names }
}
