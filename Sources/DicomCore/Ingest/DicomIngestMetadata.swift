//
//  DicomIngestMetadata.swift
//  DicomCore
//
//  Reads the DICOM identifiers and metadata required for ingest registration.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public struct DicomIngestMetadata: Sendable {
    public let studyInstanceUID: String
    public let seriesInstanceUID: String
    public let sopInstanceUID: String
    public let sopClassUID: String
    public let transferSyntaxUID: String
    public let dataSet: DicomDataSet
    public let attributes: [Int: String]

    // issue #2532: bounded range reads skip Pixel Data instead of loading a whole file for a preview.
    /// `characterSet` is for a file whose Specific Character Set is absent or wrong: its text is read in that set, as
    /// `DCMDecoder.init(contentsOf:requiresImage:readingTextIn:)` reads it.
    public static func read(at path: URL, fallbackCharacterSet: DicomSpecificCharacterSet? = nil,
                            readingTextIn characterSet: DicomSpecificCharacterSet? = nil) async throws -> Self {
        let source = try await DicomByteSource.openFile(path)
        let metadata: Self
        do {
            metadata = try await read(from: source, fallbackCharacterSet: fallbackCharacterSet)
            await source.close()
        } catch { await source.close(); throw error }
        guard let characterSet else { return metadata }
        let set = try DCMDecoder(contentsOf: path, requiresImage: false, readingTextIn: characterSet).dataSetWithoutPixelData
        return .init(studyInstanceUID: metadata.studyInstanceUID, seriesInstanceUID: metadata.seriesInstanceUID,
                     sopInstanceUID: metadata.sopInstanceUID, sopClassUID: metadata.sopClassUID,
                     transferSyntaxUID: metadata.transferSyntaxUID, dataSet: set, attributes: attributes(of: set))
    }

    static func read(from source: DicomByteSource,
                     fallbackCharacterSet: DicomSpecificCharacterSet? = nil) async throws -> Self {
        let metadata = try await DicomSourceMetadata.readPart10(from: source, fallbackCharacterSet: fallbackCharacterSet)
        let set = metadata.dataSet
        guard let study = set.string(for: .studyInstanceUID), !study.isEmpty,
              let series = set.string(for: .seriesInstanceUID), !series.isEmpty,
              let sop = set.string(for: .sopInstanceUID), !sop.isEmpty,
              let sopClass = set.string(for: .sopClassUID), !sopClass.isEmpty,
              metadata.fileMetaInformation.string(for: 0x00020003) == sop,
              metadata.fileMetaInformation.string(for: 0x00020002) == sopClass else {
            throw DicomIngestError.invalidIdentity
        }
        return .init(studyInstanceUID: study, seriesInstanceUID: series, sopInstanceUID: sop,
                     sopClassUID: sopClass, transferSyntaxUID: metadata.transferSyntax.rawValue,
                     dataSet: set, attributes: attributes(of: set))
    }

    private static func attributes(of set: DicomDataSet) -> [Int: String] {
        let tags = [0x00100010, 0x00100020, 0x00100021, 0x00100030, 0x00100040,
                    0x00080020, 0x00080030, 0x00080050, 0x00080060, 0x00080080,
                    0x00080090, 0x00081030, 0x0008103E, 0x00181030, 0x00200010, 0x00200011, 0x00200013]
        return Dictionary(uniqueKeysWithValues: tags.compactMap { tag in set.string(for: tag).map { (tag, $0) } })
    }
}
