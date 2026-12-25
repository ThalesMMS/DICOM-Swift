//
//  DicomDirectory.swift
//  DicomCore
//
//  A leaf directory record below a SERIES: an IMAGE by default, or any other PS3.3 Annex F leaf
//  record type (PRESENTATION, SR DOCUMENT, KEY OBJECT DOC, RT DOSE, RT STRUCTURE SET, RT PLAN,
//  WAVEFORM, ENCAP DOC, ...) with its record selection keys carried in `keys`.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

public struct DicomDirectory: Equatable, Sendable {
    public var fileSetID: String?
    public var patients: [DicomDirectoryPatient]

    public init(fileSetID: String? = nil, patients: [DicomDirectoryPatient]) {
        self.fileSetID = fileSetID
        self.patients = patients
    }
}

public struct DicomDirectoryPatient: Equatable, Sendable {
    public var patientID: String?
    public var patientName: String?
    public var studies: [DicomDirectoryStudy]

    public init(patientID: String? = nil, patientName: String? = nil, studies: [DicomDirectoryStudy]) {
        self.patientID = patientID
        self.patientName = patientName
        self.studies = studies
    }
}

public struct DicomDirectoryStudy: Equatable, Sendable {
    public var studyInstanceUID: String?
    public var studyID: String?
    public var studyDate: String?
    public var studyTime: String?
    public var studyDescription: String?
    public var accessionNumber: String?
    public var series: [DicomDirectorySeries]

    public init(studyInstanceUID: String? = nil,
                studyID: String? = nil,
                studyDate: String? = nil,
                studyTime: String? = nil,
                studyDescription: String? = nil,
                accessionNumber: String? = nil,
                series: [DicomDirectorySeries]) {
        self.studyInstanceUID = studyInstanceUID
        self.studyID = studyID
        self.studyDate = studyDate
        self.studyTime = studyTime
        self.studyDescription = studyDescription
        self.accessionNumber = accessionNumber
        self.series = series
    }
}

public struct DicomDirectorySeries: Equatable, Sendable {
    public var seriesInstanceUID: String?
    public var modality: String?
    public var seriesNumber: Int?
    public var images: [DicomDirectoryImage]

    public init(seriesInstanceUID: String? = nil,
                modality: String? = nil,
                seriesNumber: Int? = nil,
                images: [DicomDirectoryImage]) {
        self.seriesInstanceUID = seriesInstanceUID
        self.modality = modality
        self.seriesNumber = seriesNumber
        self.images = images
    }
}

/// A leaf directory record below a SERIES: an IMAGE by default, or any other PS3.3 Annex F leaf record type
/// (PRESENTATION, SR DOCUMENT, KEY OBJECT DOC, RT DOSE, RT STRUCTURE SET, RT PLAN, WAVEFORM, ENCAP DOC, ...)
/// with its record selection keys carried in `keys`.
public struct DicomDirectoryImage: Equatable, Sendable {
    public var referencedFileID: [String]
    public var referencedSOPClassUID: String?
    public var referencedSOPInstanceUID: String?
    public var referencedTransferSyntaxUID: String?
    public var instanceNumber: Int?
    /// Directory Record Type (0004,1430) of the leaf record.
    public var recordType: String
    /// Record selection keys other than the references and Instance Number (PS3.3 F.5), in tag order.
    public var keys: [DicomDataElement]

    public init(referencedFileID: [String],
                referencedSOPClassUID: String? = nil,
                referencedSOPInstanceUID: String? = nil,
                referencedTransferSyntaxUID: String? = nil,
                instanceNumber: Int? = nil,
                recordType: String = "IMAGE",
                keys: [DicomDataElement] = []) {
        self.referencedFileID = referencedFileID
        self.referencedSOPClassUID = referencedSOPClassUID
        self.referencedSOPInstanceUID = referencedSOPInstanceUID
        self.referencedTransferSyntaxUID = referencedTransferSyntaxUID
        self.instanceNumber = instanceNumber
        self.recordType = recordType
        self.keys = keys.sorted { $0.tag < $1.tag }
    }

    public func resolvedFileURL(relativeTo root: URL) throws -> URL {
        try DicomDirectoryPathResolver.resolve(referencedFileID, relativeTo: root)
    }
}

public enum DicomDirectoryError: Error, Equatable, Sendable {
    case invalidDICOMDIR(String)
    case unsafeReferencedFileID([String])
}

public enum DicomDirectoryPathResolver {
    public static func resolve(_ fileID: [String], relativeTo root: URL) throws -> URL {
        guard !fileID.isEmpty,
              fileID.allSatisfy({ isSafeComponent($0) }) else {
            throw DicomDirectoryError.unsafeReferencedFileID(fileID)
        }

        let rootURL = root.standardizedFileURL
        let candidate = fileID.reduce(rootURL) { url, component in
            url.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL

        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard candidate.path == rootURL.path || candidate.path.hasPrefix(rootPath) else {
            throw DicomDirectoryError.unsafeReferencedFileID(fileID)
        }
        return candidate
    }

    private static func isSafeComponent(_ component: String) -> Bool {
        !component.isEmpty &&
            component != "." &&
            component != ".." &&
            !component.contains("/") &&
            !component.contains("\\")
    }
}

/// Structural findings of a DICOMDIR read: the offset chains are followed as written and every deviation is
/// reported instead of being repaired silently.
public struct DicomDirectoryDiagnostic: Equatable, Sendable {
    public enum Code: String, Sendable {
        /// An offset chain returned to an already visited record; the chain was cut there.
        case cycleDetected
        /// An offset points outside the Directory Record Sequence or not at a record item.
        case danglingOffset
        /// A record under a directory entity has a type that does not belong at that level.
        case unexpectedRecordType
        /// Record In-use Flag (0004,1410) is not FFFFH.
        case recordNotInUse
        /// The root offsets are absent or unusable; the records were read in sequence order instead.
        case sequentialFallback
        /// Offset of the Last Directory Record of the Root Directory Entity does not name the last root record reached.
        case lastRootOffsetMismatch
        /// The lower-level chains of the generic record tree nest deeper than the reader follows; the chain was cut there.
        case depthLimitExceeded
    }

    public let code: Code
    /// Byte offset of the record item concerned, when known.
    public let offset: Int?
    public let detail: String

    public init(code: Code, offset: Int? = nil, detail: String) { self.code = code; self.offset = offset; self.detail = detail }
}

public struct DicomDirectoryReadResult: Equatable, Sendable {
    public let directory: DicomDirectory
    public let diagnostics: [DicomDirectoryDiagnostic]
    /// True when the offset chains were followed without any deviation.
    public var isStructurallyConsistent: Bool { diagnostics.isEmpty }
}

public enum DicomDirectoryReader {
    public static func read(from url: URL) throws -> DicomDirectory {
        try readWithDiagnostics(from: url).directory
    }

    public static func read(data: Data) throws -> DicomDirectory {
        try readWithDiagnostics(data: data).directory
    }

    public static func readWithDiagnostics(from url: URL) throws -> DicomDirectoryReadResult {
        try readWithDiagnostics(data: try Data(contentsOf: url))
    }

    public static func readWithDiagnostics(data: Data) throws -> DicomDirectoryReadResult {
        let parsed = try DicomDirectoryDataSetParser.parsePart10DataWithDirectoryRecordOffsets(data)
        return try directory(from: parsed.dataSet, recordItemOffsets: parsed.directoryRecordItemOffsets)
    }

    private static func directory(from dataSet: DicomDataSet, recordItemOffsets: [Int]) throws -> DicomDirectoryReadResult {
        let recordItems = dataSet.sequenceItems(for: DicomDirectoryTags.directoryRecordSequence)
        let records = recordItems.enumerated().map { index, item in
            DicomDirectoryRecord(
                dataSet: item.dataSet,
                itemOffset: recordItemOffsets.indices.contains(index) ? recordItemOffsets[index] : nil
            )
        }
        guard !records.isEmpty else {
            throw DicomDirectoryError.invalidDICOMDIR("Directory Record Sequence is missing or empty")
        }
        var diagnostics: [DicomDirectoryDiagnostic] = []
        for record in records where record.dataSet.int(for: DicomDirectoryTags.recordInUseFlag) != 0xFFFF {
            diagnostics.append(.init(code: .recordNotInUse, offset: record.itemOffset, detail: "\(record.recordType) record"))
        }

        if let patients = offsetLinkedHierarchy(from: dataSet, records: records, diagnostics: &diagnostics), !patients.isEmpty {
            return .init(directory: DicomDirectory(fileSetID: dataSet.string(for: DicomDirectoryTags.fileSetID), patients: patients),
                         diagnostics: diagnostics)
        }

        diagnostics.append(.init(code: .sequentialFallback, detail: "root offsets absent or unusable; records read in sequence order"))
        let patients = flatHierarchy(from: records)
        return .init(directory: DicomDirectory(fileSetID: dataSet.string(for: DicomDirectoryTags.fileSetID), patients: patients),
                     diagnostics: diagnostics)
    }

    /// Leaf record types accepted below a SERIES (PS3.3 F.4).
    public static let leafRecordTypes: Set<String> = [
        "IMAGE", "PRESENTATION", "SR DOCUMENT", "KEY OBJECT DOC", "RT DOSE", "RT STRUCTURE SET", "RT PLAN", "RT TREAT RECORD",
        "WAVEFORM", "ENCAP DOC", "RAW DATA", "SPECTROSCOPY", "REGISTRATION", "FIDUCIAL", "HANGING PROTOCOL", "STEREOMETRIC",
        "HL7 STRUC DOC", "VALUE MAP", "MEASUREMENT", "SURFACE", "IMPLANT", "IMPLANT ASSY", "IMPLANT GROUP", "PLAN", "SURFACE SCAN",
        "TRACT", "ASSESSMENT", "RADIOTHERAPY", "ANNOTATION", "INVENTORY", "WF PRESENTATION", "PRIVATE"
    ]

    private static func offsetLinkedHierarchy(from dataSet: DicomDataSet,
                                              records: [DicomDirectoryRecord],
                                              diagnostics: inout [DicomDirectoryDiagnostic]) -> [DicomDirectoryPatient]? {
        guard let firstRootOffset = dataSet.int(for: DicomDirectoryTags.offsetOfFirstRootRecord),
              firstRootOffset > 0 else {
            return nil
        }

        let recordsByOffset = Dictionary(uniqueKeysWithValues: records.compactMap { record -> (Int, DicomDirectoryRecord)? in
            guard let itemOffset = record.itemOffset else { return nil }
            return (itemOffset, record)
        })
        guard !recordsByOffset.isEmpty else { return nil }

        // One set per level for the whole hierarchy: a record belongs to a single directory entity, and records that
        // share a lower-level list would otherwise expand it once each, at every level (issue #4065). The levels do
        // not share a set: a chain that runs into records of another level only reports them, and their own parent
        // still places them.
        var visitedPatients: Set<Int> = []
        var visitedStudies: Set<Int> = []
        var visitedSeries: Set<Int> = []
        var visitedLeaves: Set<Int> = []
        func siblingRecords(startingAt offset: Int,
                            expecting types: Set<String>,
                            visited visitedOffsets: inout Set<Int>) -> [DicomDirectoryRecord] {
            var siblings: [DicomDirectoryRecord] = []
            var currentOffset = offset

            while currentOffset > 0 {
                guard !visitedOffsets.contains(currentOffset) else {
                    diagnostics.append(.init(code: .cycleDetected, offset: currentOffset, detail: "offset chain revisits record"))
                    break
                }
                guard let record = recordsByOffset[currentOffset] else {
                    diagnostics.append(.init(code: .danglingOffset, offset: currentOffset, detail: "no directory record item starts here"))
                    break
                }
                visitedOffsets.insert(currentOffset)
                if !types.contains(record.recordType) {
                    diagnostics.append(.init(code: .unexpectedRecordType, offset: currentOffset,
                                             detail: "\(record.recordType) among \(types.sorted().joined(separator: "/"))"))
                }
                siblings.append(record)
                currentOffset = record.nextRecordOffset
            }
            return siblings
        }

        let roots = siblingRecords(startingAt: firstRootOffset, expecting: ["PATIENT"], visited: &visitedPatients)
        if let last = dataSet.int(for: DicomDirectoryTags.offsetOfLastRootRecord), let reached = roots.last?.itemOffset, last != reached {
            diagnostics.append(.init(code: .lastRootOffsetMismatch, offset: last, detail: "last root record reached at \(reached)"))
        }
        return roots.compactMap { patientRecord in
            guard patientRecord.recordType == "PATIENT" else { return nil }
            let studies = siblingRecords(startingAt: patientRecord.lowerRecordOffset, expecting: ["STUDY"], visited: &visitedStudies).compactMap { studyRecord -> DicomDirectoryStudy? in
                guard studyRecord.recordType == "STUDY" else { return nil }
                let series = siblingRecords(startingAt: studyRecord.lowerRecordOffset, expecting: ["SERIES"], visited: &visitedSeries).compactMap { seriesRecord -> DicomDirectorySeries? in
                    guard seriesRecord.recordType == "SERIES" else { return nil }
                    let images = siblingRecords(startingAt: seriesRecord.lowerRecordOffset, expecting: leafRecordTypes, visited: &visitedLeaves).compactMap { imageRecord -> DicomDirectoryImage? in
                        guard leafRecordTypes.contains(imageRecord.recordType) else { return nil }
                        return image(from: imageRecord)
                    }
                    return DicomDirectorySeries(
                        seriesInstanceUID: seriesRecord.dataSet.string(for: DicomTag.seriesInstanceUID),
                        modality: seriesRecord.dataSet.string(for: DicomTag.modality),
                        seriesNumber: seriesRecord.dataSet.integerString(for: DicomTag.seriesNumber),
                        images: images
                    )
                }
                return DicomDirectoryStudy(
                    studyInstanceUID: studyRecord.dataSet.string(for: DicomTag.studyInstanceUID),
                    studyID: studyRecord.dataSet.string(for: DicomTag.studyID),
                    studyDate: studyRecord.dataSet.string(for: DicomTag.studyDate),
                    studyTime: studyRecord.dataSet.string(for: DicomTag.studyTime),
                    studyDescription: studyRecord.dataSet.string(for: DicomTag.studyDescription),
                    accessionNumber: studyRecord.dataSet.string(for: DicomTag.accessionNumber),
                    series: series
                )
            }
            return DicomDirectoryPatient(
                patientID: patientRecord.dataSet.string(for: DicomTag.patientID),
                patientName: patientRecord.dataSet.string(for: DicomTag.patientName),
                studies: studies
            )
        }
    }

    private static func flatHierarchy(from records: [DicomDirectoryRecord]) -> [DicomDirectoryPatient] {
        var patients: [DicomDirectoryPatient] = []
        var currentPatient: DicomDirectoryPatient?
        var currentStudy: DicomDirectoryStudy?
        var currentSeries: DicomDirectorySeries?

        func flushSeries() {
            guard let series = currentSeries else { return }
            currentStudy?.series.append(series)
            currentSeries = nil
        }

        func flushStudy() {
            flushSeries()
            guard let study = currentStudy else { return }
            currentPatient?.studies.append(study)
            currentStudy = nil
        }

        func flushPatient() {
            flushStudy()
            guard let patient = currentPatient else { return }
            patients.append(patient)
            currentPatient = nil
        }

        for record in records {
            switch record.recordType {
            case "PATIENT":
                flushPatient()
                currentPatient = DicomDirectoryPatient(
                    patientID: record.dataSet.string(for: DicomTag.patientID),
                    patientName: record.dataSet.string(for: DicomTag.patientName),
                    studies: []
                )
            case "STUDY":
                if currentPatient == nil {
                    currentPatient = DicomDirectoryPatient(studies: [])
                }
                flushStudy()
                currentStudy = DicomDirectoryStudy(
                    studyInstanceUID: record.dataSet.string(for: DicomTag.studyInstanceUID),
                    studyID: record.dataSet.string(for: DicomTag.studyID),
                    studyDate: record.dataSet.string(for: DicomTag.studyDate),
                    studyTime: record.dataSet.string(for: DicomTag.studyTime),
                    studyDescription: record.dataSet.string(for: DicomTag.studyDescription),
                    accessionNumber: record.dataSet.string(for: DicomTag.accessionNumber),
                    series: []
                )
            case "SERIES":
                if currentPatient == nil {
                    currentPatient = DicomDirectoryPatient(studies: [])
                }
                if currentStudy == nil {
                    currentStudy = DicomDirectoryStudy(series: [])
                }
                flushSeries()
                currentSeries = DicomDirectorySeries(
                    seriesInstanceUID: record.dataSet.string(for: DicomTag.seriesInstanceUID),
                    modality: record.dataSet.string(for: DicomTag.modality),
                    seriesNumber: record.dataSet.integerString(for: DicomTag.seriesNumber),
                    images: []
                )
            case let type where leafRecordTypes.contains(type):
                if currentPatient == nil {
                    currentPatient = DicomDirectoryPatient(studies: [])
                }
                if currentStudy == nil {
                    currentStudy = DicomDirectoryStudy(series: [])
                }
                if currentSeries == nil {
                    currentSeries = DicomDirectorySeries(images: [])
                }
                currentSeries?.images.append(image(from: record))
            default:
                continue
            }
        }
        flushPatient()

        return patients
    }

    private static func image(from record: DicomDirectoryRecord) -> DicomDirectoryImage {
        DicomDirectoryImage(
            referencedFileID: record.referencedFileID,
            referencedSOPClassUID: record.dataSet.string(for: DicomDirectoryTags.referencedSOPClassUIDInFile),
            referencedSOPInstanceUID: record.dataSet.string(for: DicomDirectoryTags.referencedSOPInstanceUIDInFile),
            referencedTransferSyntaxUID: record.dataSet.string(for: DicomDirectoryTags.referencedTransferSyntaxUIDInFile),
            instanceNumber: record.dataSet.integerString(for: DicomTag.instanceNumber),
            recordType: record.recordType,
            keys: record.dataSet.elements.filter { $0.group != 0x0004 && $0.tag != DicomTag.instanceNumber.rawValue }
        )
    }
}

public enum DicomDirectoryWriter {
    public static let mediaStorageDirectoryStorageSOPClassUID = "1.2.840.10008.1.3.10"

    public static func part10Data(
        from directory: DicomDirectory,
        mediaStorageSOPInstanceUID: String? = nil
    ) throws -> Data {
        let records = makeRecords(from: directory)
        let dataSet = DicomDataSet(elements: [
            DicomDataElement(tag: DicomDirectoryTags.fileSetID, vr: .CS, value: directory.fileSetID.map { .strings([$0]) } ?? .empty),
            DicomDataElement(tag: DicomDirectoryTags.offsetOfFirstRootRecord, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.offsetOfLastRootRecord, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.fileSetConsistencyFlag, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.directoryRecordSequence,
                             vr: .SQ,
                             value: .sequence(records.map { DicomSequenceItem(dataSet: $0.dataSet) }))
        ])

        var data = try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: .explicitVRLittleEndian,
                mediaStorageSOPClassUID: mediaStorageDirectoryStorageSOPClassUID,
                mediaStorageSOPInstanceUID: mediaStorageSOPInstanceUID ?? self.mediaStorageSOPInstanceUID(for: directory)
            )
        )
        let rootRecordIndices = records.indices.filter {
            records[$0].dataSet.string(for: DicomDirectoryTags.directoryRecordType) == "PATIENT"
        }
        try patchRecordOffsets(records: records, rootRecordIndices: rootRecordIndices, in: &data)
        return data
    }

    public static func write(
        _ directory: DicomDirectory,
        to url: URL,
        mediaStorageSOPInstanceUID: String? = nil
    ) throws {
        try part10Data(
            from: directory,
            mediaStorageSOPInstanceUID: mediaStorageSOPInstanceUID
        ).write(to: url, options: [.atomic])
    }

    private static func makeRecords(from directory: DicomDirectory) -> [WritableDicomDirectoryRecord] {
        var records: [WritableDicomDirectoryRecord] = []
        var previousPatientIndex: Int?

        for patient in directory.patients {
            let patientIndex = records.count
            if let previousPatientIndex {
                records[previousPatientIndex].nextRecordIndex = patientIndex
            }
            previousPatientIndex = patientIndex
            records.append(.patient(patient))

            var previousStudyIndex: Int?
            for study in patient.studies {
                let studyIndex = records.count
                records[patientIndex].lowerRecordIndex = records[patientIndex].lowerRecordIndex ?? studyIndex
                if let previousStudyIndex {
                    records[previousStudyIndex].nextRecordIndex = studyIndex
                }
                previousStudyIndex = studyIndex
                records.append(.study(study))

                var previousSeriesIndex: Int?
                for series in study.series {
                    let seriesIndex = records.count
                    records[studyIndex].lowerRecordIndex = records[studyIndex].lowerRecordIndex ?? seriesIndex
                    if let previousSeriesIndex {
                        records[previousSeriesIndex].nextRecordIndex = seriesIndex
                    }
                    previousSeriesIndex = seriesIndex
                    records.append(.series(series))

                    var previousImageIndex: Int?
                    for image in series.images {
                        let imageIndex = records.count
                        records[seriesIndex].lowerRecordIndex = records[seriesIndex].lowerRecordIndex ?? imageIndex
                        if let previousImageIndex {
                            records[previousImageIndex].nextRecordIndex = imageIndex
                        }
                        previousImageIndex = imageIndex
                        records.append(.image(image))
                    }
                }
            }
        }
        return records
    }

    private static func mediaStorageSOPInstanceUID(for directory: DicomDirectory) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037

        func append(_ value: String?) {
            for byte in (value ?? "").utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0xFF
            hash &*= 1_099_511_628_211
        }

        append(directory.fileSetID)
        for patient in directory.patients {
            append(patient.patientID)
            append(patient.patientName)
            for study in patient.studies {
                append(study.studyInstanceUID)
                append(study.studyID)
                append(study.studyDate)
                for series in study.series {
                    append(series.seriesInstanceUID)
                    append(series.modality)
                    append(series.seriesNumber.map(String.init))
                    for image in series.images {
                        image.referencedFileID.forEach { append($0) }
                        append(image.referencedSOPClassUID)
                        append(image.referencedSOPInstanceUID)
                        append(image.referencedTransferSyntaxUID)
                        append(image.instanceNumber.map(String.init))
                    }
                }
            }
        }

        return "2.25.\(hash)"
    }

    static func patchRecordOffsets(records: [WritableDicomDirectoryRecord], rootRecordIndices: [Int],
                                   in data: inout Data) throws {
        let itemOffsets = findDirectoryRecordItemOffsets(in: data)
        guard itemOffsets.count == records.count else {
            throw DicomDirectoryError.invalidDICOMDIR("Unable to locate encoded directory record items")
        }

        for (index, record) in records.enumerated() {
            let elements = itemOffsets[index].itemStart + 8..<itemOffsets[index].itemEnd
            let nextOffset = record.nextRecordIndex.map { UInt32(itemOffsets[$0].itemStart) } ?? 0
            let lowerOffset = record.lowerRecordIndex.map { UInt32(itemOffsets[$0].itemStart) } ?? 0
            try patchUL(tag: DicomDirectoryTags.offsetOfNextDirectoryRecord,
                        value: nextOffset,
                        in: &data,
                        range: elements)
            try patchUL(tag: DicomDirectoryTags.offsetOfLowerLevelDirectoryEntity,
                        value: lowerOffset,
                        in: &data,
                        range: elements)
        }

        let firstRootOffset = rootRecordIndices.first.map { UInt32(itemOffsets[$0].itemStart) } ?? 0
        let lastRootOffset = rootRecordIndices.last.map { UInt32(itemOffsets[$0].itemStart) } ?? 0
        try patchUL(tag: DicomDirectoryTags.offsetOfFirstRootRecord,
                    value: firstRootOffset,
                    in: &data,
                    range: fileElements(of: data))
        try patchUL(tag: DicomDirectoryTags.offsetOfLastRootRecord,
                    value: lastRootOffset,
                    in: &data,
                    range: fileElements(of: data))
    }

    /// `output` is `source`, a DICOMDIR, after a rewrite of its data set that kept every directory record in its
    /// place: the root, next-record and lower-level offsets of `output` still name byte positions of `source`, and
    /// each is replaced by the position the same record has in `output` (issue #3438). An offset of `source` that
    /// names no record is left as it is.
    static func relinkingRecordOffsets(in output: Data, from source: Data) throws -> Data {
        let before = try DicomDirectoryDataSetParser.parsePart10DataWithDirectoryRecordOffsets(source)
        let after = try DicomDirectoryDataSetParser.parsePart10DataWithDirectoryRecordOffsets(output)
        let items = before.dataSet.sequenceItems(for: DicomDirectoryTags.directoryRecordSequence)
        guard before.directoryRecordItemOffsets.count == items.count,
              after.directoryRecordItemOffsets.count == items.count else {
            throw DicomDirectoryError.invalidDICOMDIR("A rewrite of a DICOMDIR cannot add or remove directory records")
        }
        // The nested records have offsets of their own, and only those of the records of the directory are moved here.
        guard items.allSatisfy({ $0.dataSet.sequenceItems(for: DicomDirectoryTags.directoryRecordSequence).isEmpty }) else {
            throw DicomDirectoryError.invalidDICOMDIR("A rewrite cannot relink records with a nested Directory Record Sequence")
        }
        let moved = Dictionary(zip(before.directoryRecordItemOffsets, after.directoryRecordItemOffsets),
                               uniquingKeysWith: { first, _ in first })
        var data = output
        func relink(_ tag: Int, in dataSet: DicomDataSet, range: Range<Int>) throws {
            guard let old = dataSet.int(for: tag), let new = moved[old] else { return }
            try patchUL(tag: tag, value: UInt32(new), in: &data, range: range)
        }
        for (index, item) in items.enumerated() {
            let start = after.directoryRecordItemOffsets[index] + 8
            let end = index + 1 < items.count ? after.directoryRecordItemOffsets[index + 1] : data.count
            try relink(DicomDirectoryTags.offsetOfNextDirectoryRecord, in: item.dataSet, range: start..<end)
            try relink(DicomDirectoryTags.offsetOfLowerLevelDirectoryEntity, in: item.dataSet, range: start..<end)
        }
        try relink(DicomDirectoryTags.offsetOfFirstRootRecord, in: before.dataSet, range: fileElements(of: data))
        try relink(DicomDirectoryTags.offsetOfLastRootRecord, in: before.dataSet, range: fileElements(of: data))
        return data
    }

    private static func findDirectoryRecordItemOffsets(in data: Data) -> [(itemStart: Int, itemEnd: Int)] {
        var offsets: [(Int, Int)] = []
        var searchOffset = 0
        let itemTag = Data([0xFE, 0xFF, 0x00, 0xE0])
        while let range = data[searchOffset..<data.count].range(of: itemTag) {
            let itemStart = range.lowerBound
            guard itemStart + 8 <= data.count else { break }
            guard let encodedLength = data.dicomIntegerIfPresent(
                at: itemStart + 4,
                as: UInt32.self,
                littleEndian: true
            ) else { break }
            let length = Int(encodedLength)
            let itemEnd = itemStart + 8 + length
            guard itemEnd <= data.count else { break }
            offsets.append((itemStart, itemEnd))
            searchOffset = itemEnd
        }
        return offsets
    }

    /// The File Meta Information and the root data set of a DICOMDIR, after its preamble and prefix.
    private static func fileElements(of data: Data) -> Range<Int> { min(132, data.count)..<data.count }

    /// `range` starts at an element in Explicit VR Little Endian. The element to patch is found by going from one to the
    /// next, without looking into their values: a sequence inside a directory record can hold an offset with the same tag.
    private static func patchUL(tag: Int, value: UInt32, in data: inout Data, range: Range<Int>) throws {
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound,
              let group = data.dicomIntegerIfPresent(at: offset, as: UInt16.self, littleEndian: true),
              let element = data.dicomIntegerIfPresent(at: offset + 2, as: UInt16.self, littleEndian: true),
              let vr = DicomVR(code: String(decoding: data[offset + 4..<offset + 6], as: UTF8.self)),
              let shortLength = data.dicomIntegerIfPresent(at: offset + 6, as: UInt16.self, littleEndian: true) {
            offset += 8
            var length = Int(shortLength)
            if vr.uses32BitLength {
                guard let longLength = data.dicomIntegerIfPresent(at: offset, as: UInt32.self, littleEndian: true) else { break }
                length = Int(longLength)
                offset += 4
            }
            if Int(group) << 16 | Int(element) == tag {
                guard vr == .UL, length == 4, offset + 4 <= range.upperBound else { break }
                writeUInt32LittleEndian(value, to: &data, at: offset)
                return
            }
            offset += length
        }
        throw DicomDirectoryError.invalidDICOMDIR("Unable to patch directory record offset")
    }

    private static func writeUInt32LittleEndian(_ value: UInt32, to data: inout Data, at offset: Int) {
        data[offset] = UInt8(value & 0x000000FF)
        data[offset + 1] = UInt8((value >> 8) & 0x000000FF)
        data[offset + 2] = UInt8((value >> 16) & 0x000000FF)
        data[offset + 3] = UInt8(value >> 24)
    }
}

struct DicomDirectoryRecord {
    let dataSet: DicomDataSet
    let itemOffset: Int?

    var recordType: String {
        dataSet.string(for: DicomDirectoryTags.directoryRecordType) ?? ""
    }

    var referencedFileID: [String] {
        dataSet.strings(for: DicomDirectoryTags.referencedFileID)
    }

    var nextRecordOffset: Int {
        dataSet.int(for: DicomDirectoryTags.offsetOfNextDirectoryRecord) ?? 0
    }

    var lowerRecordOffset: Int {
        dataSet.int(for: DicomDirectoryTags.offsetOfLowerLevelDirectoryEntity) ?? 0
    }
}

struct WritableDicomDirectoryRecord {
    var dataSet: DicomDataSet
    var nextRecordIndex: Int?
    var lowerRecordIndex: Int?

    /// A record declares the character set of its own text (issue #3866): one record inherits nothing from another.
    static func patient(_ patient: DicomDirectoryPatient) -> WritableDicomDirectoryRecord {
        WritableDicomDirectoryRecord(dataSet: DicomDataSet(elements: baseElements(type: "PATIENT") + [
            requiredString(DicomTag.patientID.rawValue, .LO, patient.patientID),
            requiredString(DicomTag.patientName.rawValue, .PN, patient.patientName)
        ]).declaringCharacterSetForText())
    }

    static func study(_ study: DicomDirectoryStudy) -> WritableDicomDirectoryRecord {
        WritableDicomDirectoryRecord(dataSet: DicomDataSet(elements: baseElements(type: "STUDY") + [
            requiredString(DicomTag.studyDate.rawValue, .DA, study.studyDate),
            requiredString(DicomTag.studyTime.rawValue, .TM, study.studyTime),
            requiredString(DicomTag.accessionNumber.rawValue, .SH, study.accessionNumber),
            requiredString(DicomTag.studyDescription.rawValue, .LO, study.studyDescription),
            requiredString(DicomTag.studyInstanceUID.rawValue, .UI, study.studyInstanceUID),
            requiredString(DicomTag.studyID.rawValue, .SH, study.studyID)
        ]).declaringCharacterSetForText())
    }

    static func series(_ series: DicomDirectorySeries) -> WritableDicomDirectoryRecord {
        WritableDicomDirectoryRecord(dataSet: DicomDataSet(elements: baseElements(type: "SERIES") + [
            requiredString(DicomTag.modality.rawValue, .CS, series.modality),
            requiredString(DicomTag.seriesInstanceUID.rawValue, .UI, series.seriesInstanceUID),
            series.seriesNumber.map {
                DicomDataElement(tag: DicomTag.seriesNumber.rawValue, vr: .IS, value: .signedIntegers([$0]))
            } ?? DicomDataElement(tag: DicomTag.seriesNumber.rawValue, vr: .IS, value: .empty)
        ]).declaringCharacterSetForText())
    }

    static func image(_ image: DicomDirectoryImage) -> WritableDicomDirectoryRecord {
        WritableDicomDirectoryRecord(dataSet: DicomDataSet(elements: baseElements(type: image.recordType) + image.keys.filter { $0.group != 0x0004 } + [
            DicomDataElement(tag: DicomDirectoryTags.referencedFileID, vr: .CS, value: .strings(image.referencedFileID)),
            optionalString(DicomDirectoryTags.referencedSOPClassUIDInFile, .UI, image.referencedSOPClassUID),
            optionalString(DicomDirectoryTags.referencedSOPInstanceUIDInFile, .UI, image.referencedSOPInstanceUID),
            optionalString(DicomDirectoryTags.referencedTransferSyntaxUIDInFile, .UI, image.referencedTransferSyntaxUID),
            image.instanceNumber.map {
                DicomDataElement(tag: DicomTag.instanceNumber.rawValue, vr: .IS, value: .signedIntegers([$0]))
            } ?? DicomDataElement(tag: DicomTag.instanceNumber.rawValue, vr: .IS, value: .empty)
        ].compactMap { $0 }))
    }

    static func baseElements(type: String, inUse: Bool = true) -> [DicomDataElement] {
        [
            DicomDataElement(tag: DicomDirectoryTags.offsetOfNextDirectoryRecord, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.recordInUseFlag, vr: .US, value: .unsignedIntegers([inUse ? 0xFFFF : 0])),
            DicomDataElement(tag: DicomDirectoryTags.offsetOfLowerLevelDirectoryEntity, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.directoryRecordType, vr: .CS, value: .strings([type]))
        ]
    }

    private static func optionalString(_ tag: Int, _ vr: DicomVR, _ value: String?) -> DicomDataElement? {
        guard let value, !value.isEmpty else { return nil }
        return DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }

    private static func requiredString(_ tag: Int, _ vr: DicomVR, _ value: String?) -> DicomDataElement {
        guard let value, !value.isEmpty else {
            return DicomDataElement(tag: tag, vr: vr, value: .empty)
        }
        return DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }
}

enum DicomDirectoryTags {
    static let fileSetID = 0x00041130
    static let offsetOfFirstRootRecord = 0x00041200
    static let offsetOfLastRootRecord = 0x00041202
    static let fileSetConsistencyFlag = 0x00041212
    static let directoryRecordSequence = 0x00041220
    static let offsetOfNextDirectoryRecord = 0x00041400
    static let recordInUseFlag = 0x00041410
    static let offsetOfLowerLevelDirectoryEntity = 0x00041420
    static let directoryRecordType = 0x00041430
    static let referencedFileID = 0x00041500
    static let referencedSOPClassUIDInFile = 0x00041510
    static let referencedSOPInstanceUIDInFile = 0x00041511
    static let referencedTransferSyntaxUIDInFile = 0x00041512
}

struct ParsedDicomDirectoryDataSet {
    let dataSet: DicomDataSet
    let directoryRecordItemOffsets: [Int]
}

enum DicomDirectoryDataSetParser {
    /// Length of a sequence or an item that ends at its delimitation item (PS3.5 7.5.2).
    private static let undefinedLength = 0xFFFF_FFFF

    static func parsePart10Data(_ data: Data) throws -> DicomDataSet {
        try parsePart10DataWithDirectoryRecordOffsets(data).dataSet
    }

    static func parsePart10DataWithDirectoryRecordOffsets(_ data: Data) throws -> ParsedDicomDirectoryDataSet {
        guard data.count >= 132,
              String(data: data[128..<132], encoding: .ascii) == "DICM" else {
            throw DicomDirectoryError.invalidDICOMDIR("Missing DICM marker")
        }

        var offset = 132
        var directoryRecordItemOffsets: [Int] = []
        let dataSet = try parseDataSet(
            data,
            offset: &offset,
            end: data.count,
            endsAtDelimiter: false,
            littleEndian: true,
            inheritedCharacterSet: .defaultCharacterSet,
            sequenceDepth: 0,
            directoryRecordItemOffsets: &directoryRecordItemOffsets
        )
        return ParsedDicomDirectoryDataSet(dataSet: dataSet,
                                           directoryRecordItemOffsets: directoryRecordItemOffsets)
    }

    /// With `endsAtDelimiter`, the data set is an item of undefined length: it ends at its Item Delimitation Item,
    /// which must come before `end`, the end of what holds the item.
    private static func parseDataSet(_ data: Data,
                                     offset: inout Int,
                                     end: Int,
                                     endsAtDelimiter: Bool,
                                     littleEndian: Bool,
                                     inheritedCharacterSet: DicomSpecificCharacterSet,
                                     sequenceDepth: Int,
                                     directoryRecordItemOffsets: inout [Int]) throws -> DicomDataSet {
        var elements: [DicomDataElement] = []
        var characterSet = inheritedCharacterSet
        while offset + 8 <= end {
            let tag = try readTag(data, offset: &offset, littleEndian: littleEndian)
            if endsAtDelimiter, tag == 0xFFFEE00D {
                offset += 4
                return DicomDataSet(elements: elements)
            }
            if tag == 0xFFFEE00D || tag == 0xFFFEE0DD {
                break
            }
            let vrCode = try readASCII(data, offset: &offset, length: 2)
            guard let vr = DicomVR(code: vrCode) else {
                throw DicomDirectoryError.invalidDICOMDIR("Unsupported explicit VR \(vrCode)")
            }

            let length: Int
            if vr.uses32BitLength {
                offset += 2
                length = Int(try readUInt32(data, offset: &offset, littleEndian: littleEndian))
            } else {
                length = Int(try readUInt16(data, offset: &offset, littleEndian: littleEndian))
            }
            let hasUndefinedLength = vr == .SQ && length == undefinedLength
            guard hasUndefinedLength || offset + length <= end else {
                throw DicomDirectoryError.invalidDICOMDIR("Element length exceeds DICOMDIR size")
            }

            if vr == .SQ {
                // Each level costs 20 bytes of file: without a limit, a few kilobytes exhaust the stack while the
                // levels are read or, later, while the nested items are released (issue #4064).
                let maximumDepth = DicomDataSetParseLimits.default.maximumSequenceDepth
                guard sequenceDepth < maximumDepth else {
                    throw DicomDirectoryError.invalidDICOMDIR("Sequences nest deeper than \(maximumDepth) levels")
                }
                let sequenceEnd = hasUndefinedLength ? end : offset + length
                let items = try parseSequenceItems(
                    data,
                    offset: &offset,
                    end: sequenceEnd,
                    endsAtDelimiter: hasUndefinedLength,
                    littleEndian: littleEndian,
                    characterSet: characterSet,
                    sequenceDepth: sequenceDepth + 1,
                    // The offsets pair with the records by index: a sequence nested in one would shift the later ones.
                    captureItemOffsets: sequenceDepth == 0 && tag == DicomDirectoryTags.directoryRecordSequence,
                    directoryRecordItemOffsets: &directoryRecordItemOffsets
                )
                elements.append(DicomDataElement(tag: tag, vr: vr, value: .sequence(items)))
            } else {
                let value = data[offset..<(offset + length)]
                offset += length
                let decodedValue = valueData(
                    vr: vr,
                    data: Data(value),
                    littleEndian: littleEndian,
                    characterSet: characterSet
                )
                elements.append(DicomDataElement(tag: tag, vr: vr, value: decodedValue))
                if tag == DicomTag.specificCharacterSet.rawValue,
                   case .strings(let terms) = decodedValue {
                    characterSet = DicomSpecificCharacterSet(terms.joined(separator: "\\"))
                }
            }
        }
        guard !endsAtDelimiter else {
            throw DicomDirectoryError.invalidDICOMDIR("Item of undefined length without its delimitation item")
        }
        return DicomDataSet(elements: elements)
    }

    private static func parseSequenceItems(_ data: Data,
                                           offset: inout Int,
                                           end: Int,
                                           endsAtDelimiter: Bool,
                                           littleEndian: Bool,
                                           characterSet: DicomSpecificCharacterSet,
                                           sequenceDepth: Int,
                                           captureItemOffsets: Bool,
                                           directoryRecordItemOffsets: inout [Int]) throws -> [DicomSequenceItem] {
        var items: [DicomSequenceItem] = []
        while offset + 8 <= end {
            let itemStart = offset
            let itemTag = try readTag(data, offset: &offset, littleEndian: littleEndian)
            let length = Int(try readUInt32(data, offset: &offset, littleEndian: littleEndian))
            if endsAtDelimiter, itemTag == 0xFFFEE0DD {
                return items
            }
            let hasUndefinedLength = length == undefinedLength
            guard itemTag == 0xFFFEE000,
                  hasUndefinedLength || offset + length <= end else {
                throw DicomDirectoryError.invalidDICOMDIR("Invalid sequence item")
            }
            if captureItemOffsets {
                directoryRecordItemOffsets.append(itemStart)
            }
            let itemEnd = hasUndefinedLength ? end : offset + length
            let dataSet = try parseDataSet(
                data,
                offset: &offset,
                end: itemEnd,
                endsAtDelimiter: hasUndefinedLength,
                littleEndian: littleEndian,
                inheritedCharacterSet: characterSet,
                sequenceDepth: sequenceDepth,
                directoryRecordItemOffsets: &directoryRecordItemOffsets
            )
            items.append(DicomSequenceItem(dataSet: dataSet))
            if !hasUndefinedLength {
                offset = itemEnd
            }
        }
        guard !endsAtDelimiter else {
            throw DicomDirectoryError.invalidDICOMDIR("Sequence of undefined length without its delimitation item")
        }
        return items
    }

    private static func valueData(
        vr: DicomVR,
        data: Data,
        littleEndian: Bool,
        characterSet: DicomSpecificCharacterSet
    ) -> DicomDataValue {
        switch vr {
        case .US:
            return .unsignedIntegers(stride(from: 0, to: data.count - data.count % 2, by: 2).map {
                UInt(readUInt16Value(data, at: $0, littleEndian: littleEndian))
            })
        case .OL, .UL:
            return .unsignedIntegers(stride(from: 0, to: data.count - data.count % 4, by: 4).map {
                UInt(readUInt32Value(data, at: $0, littleEndian: littleEndian))
            })
        case .SS:
            return .signedIntegers(stride(from: 0, to: data.count - data.count % 2, by: 2).map {
                Int(Int16(bitPattern: readUInt16Value(data, at: $0, littleEndian: littleEndian)))
            })
        case .SL:
            return .signedIntegers(stride(from: 0, to: data.count - data.count % 4, by: 4).map {
                Int(Int32(bitPattern: readUInt32Value(data, at: $0, littleEndian: littleEndian)))
            })
        case .OB, .OW, .OV, .UN:
            return .bytes(data)
        default:
            let text = characterSet.decode(data)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            let values = text.split(separator: "\\", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            }
            return values.isEmpty || (values.count == 1 && values[0].isEmpty) ? .empty : .strings(values)
        }
    }

    private static func readTag(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> Int {
        let group = try readUInt16(data, offset: &offset, littleEndian: littleEndian)
        let element = try readUInt16(data, offset: &offset, littleEndian: littleEndian)
        return Int(group) << 16 | Int(element)
    }

    private static func readASCII(_ data: Data, offset: inout Int, length: Int) throws -> String {
        guard offset + length <= data.count else {
            throw DicomDirectoryError.invalidDICOMDIR("Unexpected end of DICOMDIR")
        }
        let value = String(data: data[offset..<(offset + length)], encoding: .ascii) ?? ""
        offset += length
        return value
    }

    private static func readUInt16(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> UInt16 {
        guard offset + 2 <= data.count else {
            throw DicomDirectoryError.invalidDICOMDIR("Unexpected end of DICOMDIR")
        }
        let value = readUInt16Value(data, at: offset, littleEndian: littleEndian)
        offset += 2
        return value
    }

    private static func readUInt32(_ data: Data, offset: inout Int, littleEndian: Bool) throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw DicomDirectoryError.invalidDICOMDIR("Unexpected end of DICOMDIR")
        }
        let value = readUInt32Value(data, at: offset, littleEndian: littleEndian)
        offset += 4
        return value
    }

    private static func readUInt16Value(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt16 {
        data.dicomIntegerIfPresent(at: offset, as: UInt16.self, littleEndian: littleEndian) ?? 0
    }

    private static func readUInt32Value(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32 {
        data.dicomIntegerIfPresent(at: offset, as: UInt32.self, littleEndian: littleEndian) ?? 0
    }
}
