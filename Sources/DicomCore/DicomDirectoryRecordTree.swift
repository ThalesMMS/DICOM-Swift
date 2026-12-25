//
//  DicomDirectoryRecordTree.swift
//  DicomCore
//
//  The records of a DICOMDIR as the tree its offsets describe (PS3.3 F.3), without assuming the
//  PATIENT / STUDY / SERIES / leaf shape: any Directory Record Type at any level, with every
//  record key kept. `DicomDirectory` remains the typed view of the common hierarchy.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The Directory Record Sequence of a DICOMDIR as a tree of records of any type (PS3.3 F.3, F.4).
public struct DicomDirectoryRecordTree: Equatable, Sendable {
    public var fileSetID: String?
    /// The records of the Root Directory Entity, in the order of their chain.
    public var roots: [DicomDirectoryRecordNode]

    public init(fileSetID: String? = nil, roots: [DicomDirectoryRecordNode]) {
        self.fileSetID = fileSetID
        self.roots = roots
    }

    /// Every record, each parent before its lower-level records.
    public var flattened: [DicomDirectoryRecordNode] { roots.flatMap(\.flattened) }
}

/// One directory record and the records of its lower-level directory entity.
public struct DicomDirectoryRecordNode: Equatable, Sendable {
    /// Directory Record Type (0004,1430).
    public var recordType: String
    /// Record In-use Flag (0004,1410) is FFFFH.
    public var isInUse: Bool
    /// Every element of the record but its type, its in-use flag and its two offsets, in tag order.
    public var keys: [DicomDataElement]
    public var children: [DicomDirectoryRecordNode]

    public init(recordType: String, isInUse: Bool = true, keys: [DicomDataElement] = [],
                children: [DicomDirectoryRecordNode] = []) {
        self.recordType = recordType
        self.isInUse = isInUse
        self.keys = keys.filter { !Self.linkageTags.contains($0.tag) }.sorted { $0.tag < $1.tag }
        self.children = children
    }

    static let linkageTags: Set<Int> = [
        DicomDirectoryTags.offsetOfNextDirectoryRecord, DicomDirectoryTags.recordInUseFlag,
        DicomDirectoryTags.offsetOfLowerLevelDirectoryEntity, DicomDirectoryTags.directoryRecordType
    ]

    /// Referenced File ID (0004,1500); empty for a record that references no file.
    public var referencedFileID: [String] { dataSet.strings(for: DicomDirectoryTags.referencedFileID) }
    public var referencedSOPClassUID: String? { string(for: DicomDirectoryTags.referencedSOPClassUIDInFile) }
    public var referencedSOPInstanceUID: String? { string(for: DicomDirectoryTags.referencedSOPInstanceUIDInFile) }
    public var referencedTransferSyntaxUID: String? { string(for: DicomDirectoryTags.referencedTransferSyntaxUIDInFile) }

    public func string(for tag: Int) -> String? { dataSet.string(for: tag) }

    /// The referenced file under `root`, or nil when the record references none.
    public func resolvedFileURL(relativeTo root: URL) throws -> URL? {
        let fileID = referencedFileID
        return fileID.isEmpty ? nil : try DicomDirectoryPathResolver.resolve(fileID, relativeTo: root)
    }

    /// This record, then its lower-level records, each parent first.
    public var flattened: [DicomDirectoryRecordNode] { [self] + children.flatMap(\.flattened) }

    private var dataSet: DicomDataSet { DicomDataSet(elements: keys) }
}

public struct DicomDirectoryRecordTreeReadResult: Equatable, Sendable {
    public let tree: DicomDirectoryRecordTree
    public let diagnostics: [DicomDirectoryDiagnostic]
    /// True when the offset chains were followed without any deviation.
    public var isStructurallyConsistent: Bool { diagnostics.isEmpty }
}

public extension DicomDirectoryReader {
    /// Lower-level entities nested deeper than this are cut with `depthLimitExceeded`; PS3.3 F.4 defines four levels.
    static let maximumRecordTreeDepth = 32

    static func readRecordTree(from url: URL) throws -> DicomDirectoryRecordTreeReadResult {
        try readRecordTree(data: try Data(contentsOf: url))
    }

    /// Follows the root, next-record and lower-level offsets as written. Without usable root offsets every record
    /// becomes a root, in sequence order, with `sequentialFallback`. A record is placed once: an offset that
    /// returns to a record already placed cuts its chain with `cycleDetected`.
    static func readRecordTree(data: Data) throws -> DicomDirectoryRecordTreeReadResult {
        let parsed = try DicomDirectoryDataSetParser.parsePart10DataWithDirectoryRecordOffsets(data)
        let offsets = parsed.directoryRecordItemOffsets
        let records = parsed.dataSet.sequenceItems(for: DicomDirectoryTags.directoryRecordSequence).enumerated().map { index, item in
            DicomDirectoryRecord(dataSet: item.dataSet, itemOffset: offsets.indices.contains(index) ? offsets[index] : nil)
        }
        guard !records.isEmpty else {
            throw DicomDirectoryError.invalidDICOMDIR("Directory Record Sequence is missing or empty")
        }
        var diagnostics: [DicomDirectoryDiagnostic] = []
        for record in records where record.dataSet.int(for: DicomDirectoryTags.recordInUseFlag) != 0xFFFF {
            diagnostics.append(.init(code: .recordNotInUse, offset: record.itemOffset, detail: "\(record.recordType) record"))
        }
        let fileSetID = parsed.dataSet.string(for: DicomDirectoryTags.fileSetID)
        let recordsByOffset = Dictionary(records.compactMap { record in record.itemOffset.map { ($0, record) } },
                                         uniquingKeysWith: { first, _ in first })
        guard let firstRootOffset = parsed.dataSet.int(for: DicomDirectoryTags.offsetOfFirstRootRecord), firstRootOffset > 0,
              !recordsByOffset.isEmpty else {
            diagnostics.append(.init(code: .sequentialFallback, detail: "root offsets absent or unusable; records read in sequence order"))
            return .init(tree: .init(fileSetID: fileSetID, roots: records.map { node(from: $0, children: []) }),
                         diagnostics: diagnostics)
        }

        var placed: Set<Int> = []
        var lastRootOffset: Int?
        func entity(startingAt offset: Int, depth: Int) -> [DicomDirectoryRecordNode] {
            var nodes: [DicomDirectoryRecordNode] = []
            var currentOffset = offset
            while currentOffset > 0 {
                guard let record = recordsByOffset[currentOffset] else {
                    diagnostics.append(.init(code: .danglingOffset, offset: currentOffset, detail: "no directory record item starts here"))
                    break
                }
                guard placed.insert(currentOffset).inserted else {
                    diagnostics.append(.init(code: .cycleDetected, offset: currentOffset, detail: "offset chain revisits record"))
                    break
                }
                if depth == 0 { lastRootOffset = currentOffset }
                var children: [DicomDirectoryRecordNode] = []
                if record.lowerRecordOffset > 0 {
                    if depth + 1 < maximumRecordTreeDepth {
                        children = entity(startingAt: record.lowerRecordOffset, depth: depth + 1)
                    } else {
                        diagnostics.append(.init(code: .depthLimitExceeded, offset: currentOffset,
                                                 detail: "lower-level entities nest deeper than \(maximumRecordTreeDepth)"))
                    }
                }
                nodes.append(node(from: record, children: children))
                currentOffset = record.nextRecordOffset
            }
            return nodes
        }

        let roots = entity(startingAt: firstRootOffset, depth: 0)
        if let last = parsed.dataSet.int(for: DicomDirectoryTags.offsetOfLastRootRecord), let reached = lastRootOffset, last != reached {
            diagnostics.append(.init(code: .lastRootOffsetMismatch, offset: last, detail: "last root record reached at \(reached)"))
        }
        return .init(tree: .init(fileSetID: fileSetID, roots: roots), diagnostics: diagnostics)
    }

    private static func node(from record: DicomDirectoryRecord, children: [DicomDirectoryRecordNode]) -> DicomDirectoryRecordNode {
        DicomDirectoryRecordNode(recordType: record.recordType,
                                 isInUse: record.dataSet.int(for: DicomDirectoryTags.recordInUseFlag) == 0xFFFF,
                                 keys: record.dataSet.elements, children: children)
    }
}

public extension DicomDirectoryWriter {
    /// A DICOMDIR whose Directory Record Sequence holds `tree`, each parent before its lower-level records, with
    /// the root, next-record and lower-level offsets patched. The keys of each record are written as given: the
    /// keys PS3.3 F.5 requires of a record type are the caller's to supply.
    static func part10Data(from tree: DicomDirectoryRecordTree, mediaStorageSOPInstanceUID: String? = nil) throws -> Data {
        var records: [WritableDicomDirectoryRecord] = []
        func append(_ nodes: [DicomDirectoryRecordNode]) -> [Int] {
            var indices: [Int] = []
            for node in nodes {
                let index = records.count
                if let previous = indices.last { records[previous].nextRecordIndex = index }
                indices.append(index)
                records.append(.init(dataSet: DicomDataSet(elements:
                    WritableDicomDirectoryRecord.baseElements(type: node.recordType, inUse: node.isInUse) + node.keys)))
                records[index].lowerRecordIndex = append(node.children).first
            }
            return indices
        }
        let rootRecordIndices = append(tree.roots)
        let dataSet = DicomDataSet(elements: [
            DicomDataElement(tag: DicomDirectoryTags.fileSetID, vr: .CS, value: tree.fileSetID.map { .strings([$0]) } ?? .empty),
            DicomDataElement(tag: DicomDirectoryTags.offsetOfFirstRootRecord, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.offsetOfLastRootRecord, vr: .UL, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.fileSetConsistencyFlag, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomDirectoryTags.directoryRecordSequence, vr: .SQ,
                             value: .sequence(records.map { DicomSequenceItem(dataSet: $0.dataSet) }))
        ])
        // Without a given UID, the same tree gives the same one: a hash of the data set before its offsets are patched.
        let instanceUID = try mediaStorageSOPInstanceUID ?? {
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in try DicomDataSetWriter.dataSetData(from: dataSet, transferSyntax: .explicitVRLittleEndian) {
                hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
            }
            return "2.25.\(hash)"
        }()
        var data = try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(transferSyntax: .explicitVRLittleEndian,
                                              mediaStorageSOPClassUID: mediaStorageDirectoryStorageSOPClassUID,
                                              mediaStorageSOPInstanceUID: instanceUID)
        )
        try patchRecordOffsets(records: records, rootRecordIndices: rootRecordIndices, in: &data)
        return data
    }

    static func write(_ tree: DicomDirectoryRecordTree, to url: URL, mediaStorageSOPInstanceUID: String? = nil) throws {
        try part10Data(from: tree, mediaStorageSOPInstanceUID: mediaStorageSOPInstanceUID).write(to: url, options: [.atomic])
    }
}
