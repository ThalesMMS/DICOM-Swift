//
//  DicomDirectorySharedListFixture.swift
//  DicomCoreTests
//
//  A DICOMDIR whose records share their lower-level lists: every PATIENT names the same list of studies, every
//  STUDY the same list of series and every SERIES the same list of images (issue #4065).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
@testable import DicomCore

enum DicomDirectorySharedListFixture {
    /// The image records reference `IMAGES/IMG0`, `IMAGES/IMG1` and so on.
    static func data(recordsPerLevel count: Int) throws -> Data {
        let images = (0..<count).map {
            DicomDirectoryImage(referencedFileID: ["IMAGES", "IMG\($0)"], referencedSOPInstanceUID: "1.2.6.\($0)", instanceNumber: $0)
        }
        let series = (0..<count).map {
            DicomDirectorySeries(seriesInstanceUID: "1.2.5.\($0)", modality: "CT", seriesNumber: $0, images: $0 == 0 ? images : [])
        }
        let studies = (0..<count).map {
            DicomDirectoryStudy(studyInstanceUID: "1.2.4.\($0)", studyID: "S\($0)", series: $0 == 0 ? series : [])
        }
        let patients = (0..<count).map {
            DicomDirectoryPatient(patientID: "P\($0)", patientName: "Synthetic^\($0)", studies: $0 == 0 ? studies : [])
        }
        var data = try DicomDirectoryWriter.part10Data(from: DicomDirectory(patients: patients))

        // The first record of each type is the only one with a list below it; the others take its offset.
        let parsed = try DicomDirectoryDataSetParser.parsePart10DataWithDirectoryRecordOffsets(data)
        let lowerOffsetHeader = Data([0x04, 0x00, 0x20, 0x14, 0x55, 0x4C, 0x04, 0x00])
        var sharedLists: [String: UInt32] = [:]
        for (item, itemOffset) in zip(parsed.dataSet.sequenceItems(for: 0x0004_1220), parsed.directoryRecordItemOffsets) {
            let type = item.dataSet.string(for: 0x0004_1430) ?? ""
            let list = sharedLists[type] ?? UInt32(item.dataSet.int(for: 0x0004_1420) ?? 0)
            sharedLists[type] = list
            guard let header = data[itemOffset...].range(of: lowerOffsetHeader) else { continue }
            withUnsafeBytes(of: list.littleEndian) {
                data.replaceSubrange(header.upperBound..<header.upperBound + 4, with: $0)
            }
        }
        return data
    }
}
