//
//  DicomSegmentationBuilder.swift
//  DicomSEG
//
//  Builds the dataset of a Segmentation or Label Map Segmentation object from the segment model.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import DicomObjects
import Foundation

/// Builder for synthetic or application-generated DICOM Segmentation datasets. The output composes
/// the Segmentation IOD (PS3.3 A.51): Patient/Study/Series, Enhanced General Equipment, General
/// Image, Segmentation Series/Image, Multi-frame Functional Groups with Dimension Index and
/// Segment Identification per frame, Derivation Image with the A.51.5.1 codes and Common Instance
/// Reference for the referenced series.
public enum DicomSegmentationBuilder {
    public static let labelMapSegmentationStorageSOPClassUID = "1.2.840.10008.5.1.4.1.1.66.7"
    public static let segmentationStorageSOPClassUID = "1.2.840.10008.5.1.4.1.1.66.4"

    /// Whether a reference is to a segmentation, which one made from another cites beside its source images.
    static func isSegmentation(sopClassUID: String?) -> Bool {
        sopClassUID == segmentationStorageSOPClassUID || sopClassUID == labelMapSegmentationStorageSOPClassUID
    }

    /// (113076, DCM, "Segmentation") and (121322, DCM, "Source image for image processing operation").
    package static let derivationCode = DicomCodedConcept(codeValue: "113076", codingSchemeDesignator: "DCM", codeMeaning: "Segmentation")
    package static let sourcePurposeCode = DicomCodedConcept(codeValue: "121322", codingSchemeDesignator: "DCM",
                                                     codeMeaning: "Source image for image processing operation")

    /// The dataset with native Pixel Data, to be written in Explicit VR Little Endian.
    public static func dataSet(
        from segmentation: DicomSegmentation,
        studyInstanceUID: String,
        seriesInstanceUID: String,
        sopInstanceUID: String? = nil,
        contentLabel: String = "SEGMENTATION",
        options: DicomSegmentationBuildOptions = DicomSegmentationBuildOptions()
    ) -> DicomDataSet {
        makeDataSet(from: segmentation, studyInstanceUID: studyInstanceUID, seriesInstanceUID: seriesInstanceUID,
                    sopInstanceUID: sopInstanceUID, contentLabel: contentLabel, options: options) { bitsAllocated in
            [bytes(.pixelData, vr: bitsAllocated == 16 ? .OW : .OB, pixelData(from: segmentation))]
        }
    }

    /// The dataset with its Pixel Data in `encoding` where the segmentation allows it, and the transfer syntax to
    /// write it with. Encapsulated frames are encoded one at a time, so the native Pixel Data is never
    /// held whole.
    public static func encodedDataSet(
        from segmentation: DicomSegmentation,
        studyInstanceUID: String,
        seriesInstanceUID: String,
        sopInstanceUID: String? = nil,
        contentLabel: String = "SEGMENTATION",
        encoding: DicomSegmentationPixelEncoding,
        options: DicomSegmentationBuildOptions = DicomSegmentationBuildOptions()
    ) throws -> (dataSet: DicomDataSet, transferSyntax: DicomTransferSyntax) {
        let applied = encoding.applied(to: segmentation.segmentationType)
        let dataSet = try makeDataSet(from: segmentation, studyInstanceUID: studyInstanceUID,
                                      seriesInstanceUID: seriesInstanceUID, sopInstanceUID: sopInstanceUID,
                                      contentLabel: contentLabel, options: options) { bitsAllocated in
            guard applied.encapsulatesFrames else {
                return [bytes(.pixelData, vr: bitsAllocated == 16 ? .OW : .OB, pixelData(from: segmentation))]
            }
            return try encapsulatedPixelDataElements(from: segmentation, bitsAllocated: bitsAllocated, encoding: applied)
        }
        return (dataSet, applied.transferSyntax)
    }

    static func makeDataSet(
        from segmentation: DicomSegmentation,
        studyInstanceUID: String,
        seriesInstanceUID: String,
        sopInstanceUID: String?,
        contentLabel: String,
        options: DicomSegmentationBuildOptions,
        pixelDataElements: (_ bitsAllocated: Int) throws -> [DicomDataElement]
    ) rethrows -> DicomDataSet {
        let instanceUID = sopInstanceUID?.dicomSegNonEmptyValue
            ?? segmentation.sopInstanceUID
            ?? DicomDataSetWriter.makeUID()
        let isLabelmap = segmentation.segmentationType == .labelmap
        let bitsAllocated = segmentation.segmentationType == .binary ? 1 : (isLabelmap && labelmapNeedsSixteenBits(segmentation) ? 16 : 8)
        let highBit = bitsAllocated - 1
        let now = DicomLocalDateTime.values()
        let dimensionUID = options.dimensionOrganizationUID ?? derivedUID(from: instanceUID, suffix: 1)
        let positions = distinctPositions(in: segmentation)

        var frameItems = segmentation.frames.map { frameDataSet($0, segmentation: segmentation, positions: positions) }
        var sharedElements: [DicomDataElement] = []
        for group in segmentation.sharedFunctionalGroups.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let first = frameItems.first?[group.rawValue],
                  frameItems.allSatisfy({ $0[group.rawValue] == first }) else { continue }
            sharedElements.append(first)
            frameItems = frameItems.map { item in
                DicomDataSet(elements: item.elements.filter { $0.tag != group.rawValue })
            }
        }
        var elements: [DicomDataElement] = [
            string(.sopClassUID, vr: .UI, isLabelmap ? labelMapSegmentationStorageSOPClassUID : segmentationStorageSOPClassUID),
            string(.sopInstanceUID, vr: .UI, instanceUID),
            string(.studyInstanceUID, vr: .UI, studyInstanceUID),
            string(.seriesInstanceUID, vr: .UI, seriesInstanceUID),
            text(0x00100010, vr: .PN, options.patientName),
            text(0x00100020, vr: .LO, options.patientID),
            text(0x00100030, vr: .DA, options.patientBirthDate),
            text(0x00100040, vr: .CS, options.patientSex),
            text(0x00080020, vr: .DA, options.studyDate),
            text(0x00080030, vr: .TM, options.studyTime),
            text(0x00080090, vr: .PN, options.referringPhysicianName),
            text(0x00200010, vr: .SH, options.studyID),
            text(0x00080050, vr: .SH, options.accessionNumber),
            string(.modality, vr: .CS, "SEG"),
            text(0x00200011, vr: .IS, String(options.seriesNumber)),
            text(0x00200013, vr: .IS, String(options.instanceNumber)),
            text(0x00080023, vr: .DA, options.contentDate ?? now.date),
            text(0x00080033, vr: .TM, options.contentTime ?? now.time),
            DicomDataElement(tag: 0x00080008, vr: .CS, value: .strings(["DERIVED", "PRIMARY"])),
            text(0x00080070, vr: .LO, options.manufacturer),
            text(0x00081090, vr: .LO, options.manufacturerModelName),
            text(0x00181000, vr: .LO, options.deviceSerialNumber),
            text(0x00181020, vr: .LO, options.softwareVersions),
            string(.contentLabel, vr: .CS, segmentation.contentLabel ?? contentLabel),
            text(0x00700081, vr: .LO, segmentation.contentDescription ?? options.contentDescription),
            us(.samplesPerPixel, 1),
            string(.photometricInterpretation, vr: .CS, segmentation.photometricInterpretation),
            string(.numberOfFrames, vr: .IS, String(segmentation.frames.count)),
            us(.rows, segmentation.rows),
            us(.columns, segmentation.columns),
            us(.bitsAllocated, bitsAllocated),
            us(.bitsStored, bitsAllocated),
            us(.highBit, highBit),
            us(.pixelRepresentation, 0),
            text(0x00282110, vr: .CS, "00"),
            string(.segmentationType, vr: .CS, segmentation.segmentationType.rawValue),
            sequence(.segmentSequence, segmentation.segments.map { segmentDataSet($0, options: options,
                palette: isLabelmap && segmentation.photometricInterpretation == "PALETTE COLOR") }),
            sequence(0x00209221, [DicomDataSet(elements: [text(0x00209164, vr: .UI, dimensionUID)])]),
            sequence(0x00209222, dimensionIndexItems(dimensionUID: dimensionUID, hasPositions: !positions.isEmpty, labelmap: isLabelmap)),
            sequence(0x52009229, [DicomDataSet(elements: sharedElements)]),
            sequence(.perFrameFunctionalGroupsSequence, frameItems)
        ]
        elements.append(contentsOf: try pixelDataElements(bitsAllocated))
        if let offset = options.timezoneOffsetFromUTC {
            elements.append(text(0x00080201, vr: .SH, offset))
        }
        if let description = options.seriesDescription?.dicomSegNonEmptyValue {
            elements.append(text(0x0008103E, vr: .LO, description))
        }
        if let characterSet = options.specificCharacterSet?.dicomSegNonEmptyValue {
            elements.append(text(0x00080005, vr: .CS, characterSet))
        }
        if let contentCreatorName = segmentation.contentCreatorName ?? options.contentCreatorName {
            elements.append(text(0x00700084, vr: .PN, contentCreatorName))
        }
        if let overlap = isLabelmap ? DicomSegmentsOverlap.no : segmentation.segmentsOverlap {
            elements.append(text(0x00620013, vr: .CS, overlap.rawValue))
        }
        if isLabelmap, let padding = segmentation.pixelPaddingValue {
            elements.append(DicomDataElement(tag: 0x00280120, vr: .US, value: .unsignedIntegers([UInt(padding)])))
        }
        elements.append(contentsOf: segmentation.paletteColorElements)
        if let frameOfReferenceUID = segmentation.frameOfReferenceUID {
            elements.append(text(0x00200052, vr: .UI, frameOfReferenceUID))
            elements.append(text(0x00201040, vr: .LO, options.positionReferenceIndicator))
        }
        let seriesUIDs = segmentation.referencedSeriesInstanceUIDs + segmentation.referencedInstancesBySeries.keys.sorted()
            .filter { !segmentation.referencedSeriesInstanceUIDs.contains($0) }
        let referencedSeries = seriesUIDs.compactMap {
            referencedSeriesDataSet($0, segmentation: segmentation, options: options)
        }
        if !referencedSeries.isEmpty {
            elements.append(sequence(.referencedSeriesSequence, referencedSeries))
        }
        if segmentation.segmentationType == .fractional {
            elements.append(string(
                .segmentationFractionalType,
                vr: .CS,
                segmentation.fractionalType?.rawValue ?? DicomSegmentationFractionalType.probability.rawValue
            ))
            elements.append(us(.maximumFractionalValue, segmentation.maximumFractionalValue))
        }
        return DicomDataSet(elements: elements)
    }

    /// C.7.6.17: the segment index (Referenced Segment Number) and, with geometry, the plane position.
    private static func dimensionIndexItems(dimensionUID: String, hasPositions: Bool, labelmap: Bool) -> [DicomDataSet] {
        var items = [DicomDataSet(elements: [
            text(0x00209164, vr: .UI, dimensionUID),
            DicomDataElement(tag: 0x00209165, vr: .AT, value: .unsignedIntegers([0x0062000B])),
            DicomDataElement(tag: 0x00209167, vr: .AT, value: .unsignedIntegers([0x0062000A]))
        ])]
        if labelmap { items = [] }
        if hasPositions {
            items.append(DicomDataSet(elements: [
                text(0x00209164, vr: .UI, dimensionUID),
                DicomDataElement(tag: 0x00209165, vr: .AT, value: .unsignedIntegers([0x00200032])),
                DicomDataElement(tag: 0x00209167, vr: .AT, value: .unsignedIntegers([0x00209113]))
            ]))
        }
        return items
    }

    /// Distinct Image Position (Patient) values in order of first appearance, indexed from 1.
    private static func distinctPositions(in segmentation: DicomSegmentation) -> [String: Int] {
        // A position dimension is meaningful only when every frame can supply its index.
        guard segmentation.frames.allSatisfy({ $0.geometry?.imagePositionPatient != nil }) else { return [:] }
        var positions: [String: Int] = [:]
        for frame in segmentation.frames {
            guard let position = frame.geometry?.imagePositionPatient else { continue }
            let key = positionKey(position)
            if positions[key] == nil { positions[key] = positions.count + 1 }
        }
        return positions
    }

    private static func positionKey(_ position: SIMD3<Double>) -> String {
        [position.x, position.y, position.z].map { String($0) }.joined(separator: "\\")
    }

    /// C.12.2: the referenced instances of one series, from the options or from the frames when the
    /// segmentation references a single series. A segmentation the frames derive from is of another one.
    private static func referencedSeriesDataSet(_ uid: String, segmentation: DicomSegmentation,
                                                options: DicomSegmentationBuildOptions) -> DicomDataSet? {
        var references = (segmentation.referencedInstancesBySeries[uid] ?? options.referencedInstancesBySeries[uid] ?? []).filter {
            $0.referencedSOPClassUID != nil && $0.referencedSOPInstanceUID != nil
        }
        if references.isEmpty, segmentation.referencedInstancesBySeries[uid] == nil,
           segmentation.referencedSeriesInstanceUIDs.count == 1 {
            var seen = Set<String>()
            for reference in segmentation.frames.flatMap(\.sourceImageReferences) {
                guard let instance = reference.referencedSOPInstanceUID, reference.referencedSOPClassUID != nil,
                      !isSegmentation(sopClassUID: reference.referencedSOPClassUID),
                      seen.insert(instance).inserted else { continue }
                references.append(reference)
            }
        }
        guard !references.isEmpty else { return nil }
        var elements = [string(.seriesInstanceUID, vr: .UI, uid)]
        elements.append(sequence(0x0008114A, references.map { reference in
            var item = [
                string(.referencedSOPClassUID, vr: .UI, reference.referencedSOPClassUID ?? ""),
                string(.referencedSOPInstanceUID, vr: .UI, reference.referencedSOPInstanceUID ?? "")
            ]
            if segmentation.referencedInstancesBySeries[uid] != nil, !reference.referencedFrameNumbers.isEmpty {
                item.append(DicomDataElement(tag: 0x00081160, vr: .IS,
                                             value: .strings(reference.referencedFrameNumbers.map(String.init))))
            }
            return DicomDataSet(elements: item)
        }))
        return DicomDataSet(elements: elements)
    }

    private static func derivedUID(from uid: String, suffix: Int) -> String {
        let candidate = uid + "." + String(suffix)
        return candidate.utf8.count <= 64 ? candidate : DicomDataSetWriter.makeUID()
    }

    private static func segmentDataSet(_ segment: DicomSegment, options: DicomSegmentationBuildOptions,
                                       palette: Bool) -> DicomDataSet {
        var elements: [DicomDataElement] = [
            us(.segmentNumber, segment.number),
            string(.segmentLabel, vr: .LO, segment.label)
        ]
        if let description = segment.description {
            elements.append(string(.segmentDescription, vr: .ST, description))
        }
        if let algorithmType = segment.algorithmType ?? options.defaultAlgorithmType {
            elements.append(string(.segmentAlgorithmType, vr: .CS, algorithmType))
        }
        if let algorithmName = segment.algorithmName {
            elements.append(string(.segmentAlgorithmName, vr: .LO, algorithmName))
        }
        if let category = segment.propertyCategory ?? options.defaultPropertyCategory {
            elements.append(sequence(.segmentedPropertyCategoryCodeSequence, [codedConceptDataSet(category)]))
        }
        if let type = segment.propertyType ?? options.defaultPropertyType {
            var item = codedConceptDataSet(type).elements
            if !segment.propertyTypeModifiers.isEmpty {
                item.append(sequence(0x00620011, segment.propertyTypeModifiers.map(codedConceptDataSet)))
            }
            elements.append(sequence(.segmentedPropertyTypeCodeSequence, [DicomDataSet(elements: item)]))
        }
        if let trackingID = segment.trackingID {
            elements.append(string(.trackingID, vr: .UT, trackingID))
        }
        if let trackingUID = segment.trackingUID {
            elements.append(string(.trackingUID, vr: .UI, trackingUID))
        }
        if let anatomy = segment.anatomicRegion {
            var item = codedConceptDataSet(anatomy).elements
            if !segment.anatomicRegionModifiers.isEmpty {
                item.append(sequence(0x00082220, segment.anatomicRegionModifiers.map(codedConceptDataSet)))
            }
            elements.append(sequence(0x00082218, [DicomDataSet(elements: item)]))
        }
        if let algorithm = segment.algorithmIdentification {
            var item = [text(0x00660036, vr: .LO, algorithm.name), text(0x00660031, vr: .LO, algorithm.version),
                        sequence(0x0066002F, [codedConceptDataSet(algorithm.family)])]
            if let parameters = algorithm.parameters { item.append(text(0x00660032, vr: .LT, parameters)) }
            elements.append(sequence(0x00620007, [DicomDataSet(elements: item)]))
        }
        if let grayscale = segment.recommendedDisplayGrayscaleValue {
            elements.append(DicomDataElement(tag: 0x0062000C, vr: .US, value: .unsignedIntegers([UInt(grayscale)])))
        }
        if !palette, !segment.recommendedDisplayCIELabValue.isEmpty {
            elements.append(DicomDataElement(
                tag: DicomTag.recommendedDisplayCIELabValue.rawValue,
                vr: .US,
                value: .unsignedIntegers(segment.recommendedDisplayCIELabValue.map(UInt.init))
            ))
        }
        return DicomDataSet(elements: elements)
    }

    private static func frameDataSet(_ frame: DicomSegmentationFrame, segmentation: DicomSegmentation,
                                     positions: [String: Int]) -> DicomDataSet {
        var elements = [
            sequence(.segmentIdentificationSequence, [
                DicomDataSet(elements: [
                    us(.referencedSegmentNumber, frame.segmentNumber)
                ])
            ])
        ]
        if segmentation.segmentationType == .labelmap || frame.segmentAttribution == .unattributed { elements = [] }
        // C.7.6.16.2.2: Dimension Index Values follow the Dimension Index Sequence (segment, then position).
        let dimensionCount = (segmentation.segmentationType == .labelmap ? 0 : 1) + (positions.isEmpty ? 0 : 1)
        var dimensionIndexValues = frame.geometry?.frameContent?.dimensionIndexValues ?? []
        if dimensionIndexValues.count != dimensionCount {
            let segmentIndex = (segmentation.segments.firstIndex { $0.number == frame.segmentNumber } ?? 0) + 1
            dimensionIndexValues = segmentation.segmentationType == .labelmap ? [] : [segmentIndex]
            if let position = frame.geometry?.imagePositionPatient, let positionIndex = positions[positionKey(position)] {
                dimensionIndexValues.append(positionIndex)
            }
        }
        var contentElements = [ul(.dimensionIndexValues, dimensionIndexValues)]
        if let frameContent = frame.geometry?.frameContent {
            if let stackID = frameContent.stackID {
                contentElements.append(string(.stackID, vr: .SH, stackID))
            }
            if let inStackPositionNumber = frameContent.inStackPositionNumber {
                contentElements.append(ul(.inStackPositionNumber, [inStackPositionNumber]))
            }
            if let temporalPositionIndex = frameContent.temporalPositionIndex {
                contentElements.append(ul(.temporalPositionIndex, [temporalPositionIndex]))
            }
            if let frameAcquisitionNumber = frameContent.frameAcquisitionNumber {
                contentElements.append(ul(.frameAcquisitionNumber, [frameAcquisitionNumber]))
            }
        }
        elements.append(sequence(.frameContentSequence, [DicomDataSet(elements: contentElements)]))

        if let geometry = frame.geometry {
            if let position = geometry.imagePositionPatient {
                elements.append(sequence(.planePositionSequence, [
                    DicomDataSet(elements: [
                        ds(.imagePositionPatient, [position.x, position.y, position.z])
                    ])
                ]))
            }
            if let orientation = geometry.imageOrientationPatient {
                elements.append(sequence(.planeOrientationSequence, [
                    DicomDataSet(elements: [
                        ds(.imageOrientationPatient, [
                            orientation.row.x,
                            orientation.row.y,
                            orientation.row.z,
                            orientation.column.x,
                            orientation.column.y,
                            orientation.column.z
                        ])
                    ])
                ]))
            }
            if let measures = geometry.pixelMeasures {
                var measureElements: [DicomDataElement] = []
                if let spacing = measures.pixelSpacing {
                    measureElements.append(ds(.pixelSpacing, [spacing.x, spacing.y]))
                }
                if let thickness = measures.sliceThickness {
                    measureElements.append(ds(.sliceThickness, [thickness]))
                }
                if let spacingBetweenSlices = measures.spacingBetweenSlices {
                    measureElements.append(ds(.sliceSpacing, [spacingBetweenSlices]))
                }
                if !measureElements.isEmpty {
                    elements.append(sequence(.pixelMeasuresSequence, [DicomDataSet(elements: measureElements)]))
                }
            }
        }

        if !frame.sourceImageReferences.isEmpty {
            // A.51.5.1: (113076, DCM, "Segmentation") derivation from (121322, DCM) source images.
            var groups: [(DicomCodedConcept, [DicomSourceImageReference])] = []
            for reference in frame.sourceImageReferences {
                let code = reference.derivationCode ?? derivationCode
                if let last = groups.indices.last, groups[last].0 == code {
                    groups[last].1.append(reference)
                } else {
                    groups.append((code, [reference]))
                }
            }
            elements.append(sequence(.derivationImageSequence, groups.map { code, references in
                DicomDataSet(elements: [
                    sequence(0x00089215, [codedConceptDataSet(code)]),
                    sequence(.sourceImageSequence, references.map(sourceImageDataSet))
                ])
            }))
        }

        return DicomDataSet(elements: elements)
    }

    private static func codedConceptDataSet(_ concept: DicomCodedConcept) -> DicomDataSet {
        var elements = concept.codeElements
        if let meaning = concept.codeMeaning {
            elements.append(string(.codeMeaning, vr: .LO, meaning))
        }
        if let version = concept.codingSchemeVersion {
            elements.append(text(0x00080103, vr: .SH, version))
        }
        return DicomDataSet(elements: elements)
    }

    private static func sourceImageDataSet(_ reference: DicomSourceImageReference) -> DicomDataSet {
        var elements: [DicomDataElement] = []
        if let sopClassUID = reference.referencedSOPClassUID {
            elements.append(string(.referencedSOPClassUID, vr: .UI, sopClassUID))
        }
        if let sopInstanceUID = reference.referencedSOPInstanceUID {
            elements.append(string(.referencedSOPInstanceUID, vr: .UI, sopInstanceUID))
        }
        if !reference.referencedFrameNumbers.isEmpty {
            elements.append(DicomDataElement(
                tag: DicomTag.referencedFrameNumber.rawValue,
                vr: .IS,
                value: .strings(reference.referencedFrameNumbers.map(String.init))
            ))
        } else if isSegmentation(sopClassUID: reference.referencedSOPClassUID), !reference.referencedSegmentNumbers.isEmpty {
            // Table 10-3: a reference to some segments of a segmentation names them when it names no frames.
            elements.append(DicomDataElement(
                tag: DicomTag.referencedSegmentNumber.rawValue, vr: .US,
                value: .unsignedIntegers(reference.referencedSegmentNumbers.compactMap(UInt.init(exactly:)))
            ))
        }
        elements.append(sequence(0x0040A170, [codedConceptDataSet(reference.purposeOfReferenceCode ?? sourcePurposeCode)]))
        return DicomDataSet(elements: elements)
    }

    /// Labels above 255 (declared or stored) need 16-bit LABELMAP pixels. An 8-bit plane cannot hold one, so only
    /// 16-bit planes are scanned.
    private static func labelmapNeedsSixteenBits(_ segmentation: DicomSegmentation) -> Bool {
        (segmentation.segments.map(\.number).max() ?? 0) > 255 || segmentation.frames.contains { frame in
            guard case .uint16(let values)? = frame.pixelData.labelmapPlane else { return false }
            return values.contains { $0 > 255 }
        }
    }

    private static func pixelData(from segmentation: DicomSegmentation) -> Data {
        pixelData(of: segmentation.frames, in: segmentation, wideLabels: labelmapNeedsSixteenBits(segmentation))
    }

    /// Native bytes of `frames`, one after another: BINARY bits run on from one frame to the next, so one frame on
    /// its own is packed from bit 0.
    static func pixelData(of frames: some Collection<DicomSegmentationFrame>, in segmentation: DicomSegmentation,
                          wideLabels: Bool) -> Data {
        let pixelCount = segmentation.rows * segmentation.columns
        switch segmentation.segmentationType {
        case .binary:
            let bitCount = pixelCount * frames.count
            var bytes = [UInt8](repeating: 0, count: (bitCount + 7) / 8)
            bytes.withUnsafeMutableBufferPointer { bytes in
                var bitIndex = 0
                for frame in frames {
                    let values = frame.pixelData.storedValues
                    let valueCount = min(values.count, pixelCount)
                    values.withUnsafeBufferPointer { values in
                        for pixelIndex in 0..<valueCount where values[pixelIndex] != 0 {
                            let bit = bitIndex + pixelIndex
                            bytes[bit >> 3] |= UInt8(1 << (bit & 7))
                        }
                    }
                    bitIndex += pixelCount
                }
            }
            return Data(bytes)
        case .unknown:
            return frames.reduce(into: Data()) { data, frame in
                if case .uninterpreted(let bytes) = frame.pixelData { data.append(bytes) }
            }
        case .labelmap:
            let wide = wideLabels
            let bytesPerPixel = wide ? 2 : 1
            var data = Data(capacity: frames.count * pixelCount * bytesPerPixel)
            var narrow = [UInt8]()
            var widened = [UInt16]()
            for frame in frames {
                switch (frame.pixelData.labelmapPlane, wide) {
                case (.uint8(let values)?, false):
                    appendPrefix(of: values, count: pixelCount, to: &data)
                case (.uint16(let values)?, false):
                    narrow.removeAll(keepingCapacity: true)
                    narrow.append(contentsOf: values.prefix(pixelCount).lazy.map { UInt8(truncatingIfNeeded: $0) })
                    appendPrefix(of: narrow, count: pixelCount, to: &data)
                case (.uint16(let values)?, true):
                    widened.removeAll(keepingCapacity: true)
                    widened.append(contentsOf: values.prefix(pixelCount).lazy.map { $0.littleEndian })
                    appendPrefix(of: widened, count: pixelCount, to: &data)
                case (.uint8(let values)?, true):
                    widened.removeAll(keepingCapacity: true)
                    widened.append(contentsOf: values.prefix(pixelCount).lazy.map { UInt16($0).littleEndian })
                    appendPrefix(of: widened, count: pixelCount, to: &data)
                case (nil, _):
                    break
                }
                // A frame shorter than Rows × Columns is zero-filled so the next frames stay aligned.
                let written = min(frame.pixelData.labelmapPlane?.count ?? 0, pixelCount)
                if written < pixelCount { data.append(Data(count: (pixelCount - written) * bytesPerPixel)) }
            }
            return data
        case .fractional:
            var data = Data(capacity: frames.count * pixelCount)
            for frame in frames {
                let values = frame.pixelData.storedValues
                appendPrefix(of: values, count: pixelCount, to: &data)
                if values.count < pixelCount { data.append(Data(count: pixelCount - values.count)) }
            }
            return data
        }
    }

    /// Copies the first `count` elements' bytes at once instead of appending them one by one.
    private static func appendPrefix<Element>(of values: [Element], count: Int, to data: inout Data) {
        values.withUnsafeBufferPointer { buffer in
            data.append(UnsafeBufferPointer(rebasing: buffer.prefix(count)))
        }
    }

    private static func sequence(_ tag: DicomTag, _ dataSets: [DicomDataSet]) -> DicomDataElement {
        sequence(tag.rawValue, dataSets)
    }

    private static func sequence(_ tag: Int, _ dataSets: [DicomDataSet]) -> DicomDataElement {
        DicomDataElement(
            tag: tag,
            vr: .SQ,
            value: .sequence(dataSets.map { DicomSequenceItem(dataSet: $0) })
        )
    }

    private static func text(_ tag: Int, vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: vr, value: .strings([value]))
    }

    private static func string(_ tag: DicomTag, vr: DicomVR, _ value: String) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
    }

    private static func us(_ tag: DicomTag, _ value: Int) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([UInt(clamping: value)]))
    }

    private static func ul(_ tag: DicomTag, _ values: [Int]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .UL, value: .unsignedIntegers(values.map { UInt(clamping: $0) }))
    }

    private static func ds(_ tag: DicomTag, _ values: [Double]) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: .DS, value: .floats(values))
    }

    private static func bytes(_ tag: DicomTag, vr: DicomVR, _ value: Data) -> DicomDataElement {
        DicomDataElement(tag: tag.rawValue, vr: vr, value: .bytes(value))
    }
}
