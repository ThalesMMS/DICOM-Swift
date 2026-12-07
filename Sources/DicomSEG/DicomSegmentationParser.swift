//
//  DicomSegmentationParser.swift
//  DicomSEG
//
//  Builds the segment model of a Segmentation or Label Map Segmentation object from its parsed header and Pixel
//  Data.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import DicomObjects
import Foundation

/// Builds the segment model of a Segmentation or Label Map Segmentation object from its parsed header and Pixel Data.
package enum DicomSegmentationParser {
    /// The segmentation `source` holds; nil when it is not a segmentation object or its native Pixel Data is
    /// missing or too short for its frames.
    package static func makeSegmentation(from source: DicomSegmentationSource) -> DicomSegmentation? {
        make(from: source, decodingFrames: true)
    }

    /// What `source` says before its Pixel Data, which is not read; nil when it is not a segmentation object.
    package static func makeDescription(from source: DicomSegmentationSource) -> DicomSegmentationDescription? {
        make(from: source, decodingFrames: false).map {
            DicomSegmentationDescription($0, transferSyntaxUID: source.transferSyntaxUID,
                                         numberOfFrames: max(1, source.numberOfFrames),
                                         bitsAllocated: source.bitsAllocated)
        }
    }

    /// The segmentation of `source`. Without `decodingFrames` the Pixel Data is not read: the frames carry what
    /// their functional groups say and no stored values, and the checks that need the values are left out.
    private static func make(from source: DicomSegmentationSource, decodingFrames: Bool) -> DicomSegmentation? {
        guard isSegmentationObject(source) else { return nil }
        let rows = source.rows
        let columns = source.columns
        let declaredFrameCount = max(1, source.numberOfFrames)
        let bitsAllocated = source.bitsAllocated
        let maximumFractionalValue = source.integer(DicomTag.maximumFractionalValue.rawValue) ?? 255

        guard rows > 0, columns > 0 else { return nil }
        let segmentationType = DicomSegmentationType(
            rawValue: source.text(DicomTag.segmentationType.rawValue).dicomSegTrimmedValue) ?? .unknown
        var diagnostics: [DicomSegmentationDiagnostic] = []
        if segmentationType == .unknown { diagnostics.append(.init(code: .unknownSegmentationType)) }

        let segmentItems = source.sequenceItems(.segmentSequence)
        let segments = segmentItems.compactMap(segment)

        let sharedItems = source.sequenceItems(.sharedFunctionalGroupsSequence)
        let perFrameItems = source.sequenceItems(.perFrameFunctionalGroupsSequence)
        let hasFunctionalGroups = !sharedItems.isEmpty || !perFrameItems.isEmpty
        let sharedGeometry = sharedItems.first.map { DicomFrameGeometryGroups(dataSet: $0.dataSet) }
        // Undecoded frames are bounded by the items that describe them, not by the declared count alone.
        let frameCount = decodingFrames ? declaredFrameCount
            : min(declaredFrameCount, max(1, perFrameItems.count))

        // A refused compressed object retains metadata and diagnostics, but no partial masks.
        var encapsulated: DicomSegmentationEncapsulatedFrames?
        var refused = false
        if decodingFrames, case .encapsulated(let makeFrames) = source.pixelData {
            do {
                encapsulated = try makeFrames()
            } catch {
                refused = true
                diagnostics.append(error as? DicomSegmentationDiagnostic
                    ?? .init(code: .compressedFrameDecodeFailed, transferSyntaxUID: source.transferSyntaxUID))
            }
        }
        var frames: [DicomSegmentationFrame] = []
        frames.reserveCapacity(frameCount)
        for frameIndex in 0..<frameCount {
            if refused { break }
            var pixelData = DicomSegmentationPixelData.uninterpreted(Data())
            if decodingFrames {
                do {
                    guard let decoded = try framePixelData(
                        source: source,
                        encapsulated: encapsulated,
                        frameIndex: frameIndex,
                        rows: rows,
                        columns: columns,
                        segmentationType: segmentationType,
                        maximumFractionalValue: maximumFractionalValue,
                        bitsAllocated: bitsAllocated
                    ) else { return nil }
                    pixelData = decoded
                } catch {
                    diagnostics.append(error as? DicomSegmentationDiagnostic
                        ?? .init(code: .compressedFrameDecodeFailed, frameIndex: frameIndex,
                                 transferSyntaxUID: source.transferSyntaxUID))
                    frames.removeAll()
                    break
                }
            }

            let declared = (perFrameItems[safe: frameIndex]?.dataSet[0x0062000A]
                ?? sharedItems.first?.dataSet[0x0062000A])?.sequenceItems.first?.dataSet.int(for: .referencedSegmentNumber)
            let number = declared ?? (segments.count == 1 ? segments[0].number : 0)
            let attribution: DicomSegmentationSegmentAttribution
            if segmentationType == .labelmap {
                attribution = .unattributed
            } else if let declared, segments.contains(where: { $0.number == declared }) {
                attribution = .declared
            } else if declared == nil, segments.count == 1 {
                attribution = .inferredSingleSegment
            } else {
                attribution = .unattributed
                diagnostics.append(.init(code: .frameWithoutSegment, frameIndex: frameIndex))
            }

            let geometry = hasFunctionalGroups
                ? DicomFrameGeometry(
                    frameIndex: frameIndex,
                    groups: (perFrameItems[safe: frameIndex].map { DicomFrameGeometryGroups(dataSet: $0.dataSet) }
                        ?? DicomFrameGeometryGroups()).resolving(shared: sharedGeometry))
                : nil
            frames.append(DicomSegmentationFrame(
                index: frameIndex,
                segmentNumber: segmentationType == .labelmap ? 0 : number,
                geometry: geometry,
                sourceImageReferences: geometry?.sourceImageReferences ?? [],
                pixelData: pixelData,
                segmentAttribution: attribution
            ))
        }

        var hierarchy: [String: [DicomSourceImageReference]] = [:]
        let seriesItems = source.sequenceItems(.referencedSeriesSequence)
        for item in seriesItems {
            guard let uid = item.dataSet.string(for: .seriesInstanceUID) else { continue }
            hierarchy[uid, default: []].append(contentsOf: (item.dataSet[0x0008114A]?.sequenceItems ?? []).map {
                DicomSourceImageReference(referencedSOPClassUID: $0.dataSet.string(for: .referencedSOPClassUID),
                    referencedSOPInstanceUID: $0.dataSet.string(for: .referencedSOPInstanceUID),
                    referencedFrameNumbers: $0.dataSet.ints(for: .referencedFrameNumber))
            })
        }
        let overlap = DicomSegmentsOverlap(rawValue: source.text(0x00620013).dicomSegTrimmedValue)
        let knownNumbers = Set(segments.map(\.number))
        // Every (SOP Instance UID, SOP Class UID) pair of the hierarchy, looked up once per frame reference.
        let knownInstances = Set(hierarchy.values.flatMap { $0 }.map {
            DicomSourceImageReferenceIdentity($0, includesFrames: false, includesContentSelectors: false)
        })
        // One histogram pass per plane checks every stored value and records which labels occur.
        var labelBins: [Int] = []
        var presentLabels = Set<Int>()
        for frame in frames {
            if frame.geometry?.imagePositionPatient == nil || frame.geometry?.imageOrientationPatient == nil
                || frame.geometry?.pixelMeasures?.pixelSpacing == nil {
                diagnostics.append(.init(code: .frameGeometryMissing, frameIndex: frame.index))
            }
            if case .fractional(let values, let maximum) = frame.pixelData, values.contains(where: { Int($0) > maximum }) {
                diagnostics.append(.init(code: .fractionalValueAboveMaximum, frameIndex: frame.index))
            }
            if let plane = frame.pixelData.labelmapPlane {
                let binCount = plane.bitsAllocated == 8 ? 256 : 65_536
                if labelBins.count != binCount { labelBins = [Int](repeating: 0, count: binCount) }
                plane.accumulateHistogram(into: &labelBins)
                var undeclared = false
                for value in labelBins.indices where labelBins[value] > 0 {
                    presentLabels.insert(value)
                    if !knownNumbers.contains(value) { undeclared = true }
                    labelBins[value] = 0
                }
                if undeclared {
                    diagnostics.append(.init(code: .labelmapValueWithoutSegment, frameIndex: frame.index))
                }
            }
            if !seriesItems.isEmpty, frame.sourceImageReferences.contains(where: { reference in
                !knownInstances.contains(DicomSourceImageReferenceIdentity(reference, includesFrames: false,
                                                                           includesContentSelectors: false))
            }) {
                diagnostics.append(.init(code: .referencedInstanceNotInReferencedSeries, frameIndex: frame.index))
            }
        }
        // Which labels a label map stores is known only from its values.
        for (index, segment) in segments.enumerated() where decodingFrames || segmentationType != .labelmap {
            let present = segmentationType == .labelmap
                ? presentLabels.contains(segment.number)
                : frames.contains { $0.segmentAttribution != .unattributed && $0.segmentNumber == segment.number }
            if !present { diagnostics.append(.init(code: .segmentWithoutFrames, segmentIndex: index)) }
        }
        if decodingFrames, overlap == .no, segmentationType == .binary || segmentationType == .fractional {
            for (index, frame) in frames.enumerated() {
                guard frame.segmentAttribution != .unattributed, let geometry = frame.geometry,
                      geometry.imagePositionPatient != nil, geometry.imageOrientationPatient != nil,
                      geometry.pixelMeasures?.pixelSpacing != nil else { continue }
                for other in frames.prefix(index) where other.segmentNumber != frame.segmentNumber
                    && other.segmentAttribution != .unattributed {
                    guard let otherGeometry = other.geometry,
                          geometry.imagePositionPatient == otherGeometry.imagePositionPatient,
                          geometry.imageOrientationPatient == otherGeometry.imageOrientationPatient,
                          geometry.pixelMeasures == otherGeometry.pixelMeasures,
                          geometry.frameContent?.temporalPositionIndex == otherGeometry.frameContent?.temporalPositionIndex
                    else { continue }
                    if zip(frame.pixelData.storedValues, other.pixelData.storedValues).contains(where: { $0 != 0 && $1 != 0 }) {
                        diagnostics.append(.init(code: .segmentsOverlapDeclaredNoButOverlapping, frameIndex: frame.index))
                        break
                    }
                }
            }
        }
        let sharedGroups = Set(DicomSegmentationFunctionalGroup.allCases.filter {
            sharedItems.first?.dataSet.contains($0.rawValue) == true
        })
        let photometricInterpretation = source.text(DicomTag.photometricInterpretation.rawValue).dicomSegTrimmedValue
        // The original palette/ICC attributes are kept as stored.
        let paletteElements = photometricInterpretation == "PALETTE COLOR" ? source.paletteColorElements() : []

        return DicomSegmentation(
            sopInstanceUID: source.text(DicomTag.sopInstanceUID.rawValue),
            frameOfReferenceUID: source.text(0x00200052).dicomSegNonEmptyValue,
            segmentationType: segmentationType,
            fractionalType: DicomSegmentationFractionalType(
                rawValue: source.text(DicomTag.segmentationFractionalType.rawValue).dicomSegTrimmedValue),
            maximumFractionalValue: maximumFractionalValue,
            rows: rows,
            columns: columns,
            referencedSeriesInstanceUIDs: seriesItems
                .compactMap { $0.dataSet.string(for: .seriesInstanceUID)?.dicomSegNonEmptyValue },
            segments: segments,
            frames: frames,
            segmentsOverlap: overlap,
            contentLabel: source.text(DicomTag.contentLabel.rawValue).dicomSegNonEmptyValue,
            contentDescription: source.text(0x00700081).dicomSegNonEmptyValue,
            contentCreatorName: source.text(0x00700084).dicomSegNonEmptyValue,
            referencedInstancesBySeries: hierarchy,
            sharedFunctionalGroups: sharedGroups,
            diagnostics: diagnostics,
            photometricInterpretation: photometricInterpretation,
            pixelPaddingValue: source.integer(0x00280120).flatMap(UInt16.init(exactly:)),
            paletteColorElements: paletteElements
        )
    }

    /// Series Instance UIDs of the Referenced Series Sequence items.
    package static func referencedSeriesInstanceUIDs(in items: [DicomSequenceItem]) -> [String] {
        items.compactMap { $0.dataSet.string(for: .seriesInstanceUID)?.dicomSegNonEmptyValue }
    }

    private static func isSegmentationObject(_ source: DicomSegmentationSource) -> Bool {
        [DicomSegmentationBuilder.segmentationStorageSOPClassUID, DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID]
            .contains(source.text(DicomTag.sopClassUID.rawValue).dicomSegTrimmedValue) ||
            source.text(DicomTag.modality.rawValue).dicomSegTrimmedValue == "SEG" ||
            source.hasSegmentSequence
    }

    private static func segment(from item: DicomSequenceItem) -> DicomSegment? {
        let dataSet = item.dataSet
        guard let number = dataSet.int(for: .segmentNumber),
              let label = dataSet.string(for: .segmentLabel)?.dicomSegNonEmptyValue else {
            return nil
        }

        return DicomSegment(
            number: number,
            label: label,
            description: dataSet.string(for: .segmentDescription),
            algorithmType: dataSet.string(for: .segmentAlgorithmType),
            algorithmName: dataSet.string(for: .segmentAlgorithmName),
            propertyCategory: dataSet.sequenceItems(for: .segmentedPropertyCategoryCodeSequence)
                .first
                .flatMap { DicomCodedConcept(dataSet: $0.dataSet) },
            propertyType: dataSet.sequenceItems(for: .segmentedPropertyTypeCodeSequence)
                .first
                .flatMap { DicomCodedConcept(dataSet: $0.dataSet) },
            trackingID: dataSet.string(for: .trackingID),
            trackingUID: dataSet.string(for: .trackingUID),
            recommendedDisplayCIELabValue: dataSet.ints(for: .recommendedDisplayCIELabValue).compactMap { UInt16(exactly: $0) },
            algorithmIdentification: dataSet[0x00620007]?.sequenceItems.first.flatMap { item in
                guard let family = item.dataSet[0x0066002F]?.sequenceItems.first
                    .flatMap({ DicomCodedConcept(dataSet: $0.dataSet) }) else { return nil }
                return DicomSegmentAlgorithmIdentification(name: item.dataSet[0x00660036]?.stringValue ?? "",
                    version: item.dataSet[0x00660031]?.stringValue ?? "", family: family,
                    parameters: item.dataSet[0x00660032]?.stringValue)
            },
            anatomicRegion: dataSet[0x00082218]?.sequenceItems.first.flatMap { DicomCodedConcept(dataSet: $0.dataSet) },
            anatomicRegionModifiers: (dataSet[0x00082218]?.sequenceItems.first?.dataSet[0x00082220]?.sequenceItems ?? [])
                .compactMap { DicomCodedConcept(dataSet: $0.dataSet) },
            propertyTypeModifiers: (dataSet[0x0062000F]?.sequenceItems.first?.dataSet[0x00620011]?.sequenceItems ?? [])
                .compactMap { DicomCodedConcept(dataSet: $0.dataSet) },
            recommendedDisplayGrayscaleValue: dataSet[0x0062000C]?.intValue.flatMap(UInt16.init(exactly:))
        )
    }

    private static func framePixelData(
        source: DicomSegmentationSource,
        encapsulated: DicomSegmentationEncapsulatedFrames?,
        frameIndex: Int,
        rows: Int,
        columns: Int,
        segmentationType: DicomSegmentationType,
        maximumFractionalValue: Int,
        bitsAllocated: Int
    ) throws -> DicomSegmentationPixelData? {
        let pixelCount = rows * columns
        func interpret(_ bytes: UnsafeRawBufferPointer, firstBit: Int, bigEndian: Bool) -> DicomSegmentationPixelData? {
            framePixelData(in: bytes, firstBit: firstBit, pixelCount: pixelCount, segmentationType: segmentationType,
                           maximumFractionalValue: maximumFractionalValue, bitsAllocated: bitsAllocated,
                           bigEndian: bigEndian)
        }
        if let encapsulated {
            // A decoded frame is little endian and, when BINARY, packed from its own first bit.
            return try encapsulated.frame(at: frameIndex).withUnsafeBytes { interpret($0, firstBit: 0, bigEndian: false) }
        }
        guard case .native(let data, let range, let bigEndian) = source.pixelData,
              let pixelDataRange = range else { return nil }
        // Native BINARY bits run on across frames; other frames start at their own byte.
        let frameStart: Int
        let firstBit: Int
        switch segmentationType {
        case .binary:
            frameStart = pixelDataRange.lowerBound
            firstBit = frameIndex * pixelCount
        case .unknown:
            let byteCount = (pixelCount * bitsAllocated + 7) / 8
            frameStart = min(pixelDataRange.upperBound, pixelDataRange.lowerBound + frameIndex * byteCount)
            firstBit = 0
        case .labelmap, .fractional:
            frameStart = pixelDataRange.lowerBound + frameIndex * pixelCount * max(1, bitsAllocated / 8)
            firstBit = 0
        }
        guard frameStart <= pixelDataRange.upperBound else { return nil }
        return data.withUnsafeBytes { raw in
            let base = data.startIndex
            return interpret(UnsafeRawBufferPointer(rebasing: raw[(frameStart - base)..<(pixelDataRange.upperBound - base)]),
                             firstBit: firstBit, bigEndian: bigEndian)
        }
    }

    /// One frame from the bytes that start with it, or with its first bit when BINARY; nil when they are too few.
    private static func framePixelData(
        in bytes: UnsafeRawBufferPointer,
        firstBit: Int,
        pixelCount: Int,
        segmentationType: DicomSegmentationType,
        maximumFractionalValue: Int,
        bitsAllocated: Int,
        bigEndian: Bool
    ) -> DicomSegmentationPixelData? {
        switch segmentationType {
        case .binary:
            guard bitsAllocated == 1, (firstBit + pixelCount + 7) / 8 <= bytes.count else { return nil }
            var values = [UInt8](repeating: 0, count: pixelCount)
            values.withUnsafeMutableBufferPointer { values in
                for pixelIndex in 0..<pixelCount {
                    let bitIndex = firstBit + pixelIndex
                    values[pixelIndex] = (bytes[bitIndex >> 3] >> UInt8(bitIndex & 7)) & 0x01
                }
            }
            return .binary(values)
        case .unknown:
            let byteCount = (pixelCount * bitsAllocated + 7) / 8
            return .uninterpreted(Data(bytes.prefix(byteCount)))
        case .labelmap:
            guard bitsAllocated == 8 || bitsAllocated == 16 else { return nil }
            let bytesPerPixel = bitsAllocated / 8
            guard pixelCount * bytesPerPixel <= bytes.count else { return nil }
            // Planes keep the stored width and are copied in one pass.
            let frame = UnsafeRawBufferPointer(rebasing: bytes.prefix(pixelCount * bytesPerPixel))
            guard bytesPerPixel == 2 else { return .labelmap(.uint8([UInt8](frame))) }
            var values = [UInt16](repeating: 0, count: pixelCount)
            values.withUnsafeMutableBytes { $0.copyMemory(from: frame) }
            if bigEndian == (UInt16(littleEndian: 1) == 1) {
                values = values.map(\.byteSwapped)
            }
            return .labelmap(.uint16(values))
        case .fractional:
            guard bitsAllocated == 8, pixelCount <= bytes.count else { return nil }
            return .fractional(values: [UInt8](bytes.prefix(pixelCount)), maximumFractionalValue: maximumFractionalValue)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
