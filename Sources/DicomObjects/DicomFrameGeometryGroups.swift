//
//  DicomFrameGeometryGroups.swift
//  DicomObjects
//
//  The functional group macros that place one frame and name its source images, as one Shared or Per-Frame
//  Functional Groups item holds them.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData

/// The functional group macros that place one frame and name its source images (Frame Content, Pixel Measures,
/// Plane Position, Plane Orientation and Derivation Image), as one Shared or Per-Frame Functional Groups item holds
/// them.
package struct DicomFrameGeometryGroups: Equatable, Sendable {
    package var frameContent: DicomFrameContent?
    package var pixelMeasures: DicomPixelMeasures?
    package var planePosition: DicomPlanePosition?
    package var planeOrientation: DicomPlaneOrientation?
    package var derivationImage: DicomDerivationImage?

    package init(
        frameContent: DicomFrameContent? = nil,
        pixelMeasures: DicomPixelMeasures? = nil,
        planePosition: DicomPlanePosition? = nil,
        planeOrientation: DicomPlaneOrientation? = nil,
        derivationImage: DicomDerivationImage? = nil
    ) {
        self.frameContent = frameContent
        self.pixelMeasures = pixelMeasures
        self.planePosition = planePosition
        self.planeOrientation = planeOrientation
        self.derivationImage = derivationImage
    }

    /// The macros of one functional groups item.
    package init(dataSet: DicomDataSet) {
        func nested(_ tag: DicomTag) -> DicomDataSet? { dataSet.sequenceItems(for: tag).first?.dataSet }
        self.init(
            frameContent: nested(.frameContentSequence).flatMap(Self.frameContent),
            pixelMeasures: nested(.pixelMeasuresSequence).flatMap(Self.pixelMeasures),
            planePosition: nested(.planePositionSequence).flatMap(Self.planePosition),
            planeOrientation: nested(.planeOrientationSequence).flatMap(Self.planeOrientation),
            derivationImage: Self.derivationImage(from: dataSet.sequenceItems(for: .derivationImageSequence))
        )
    }

    /// These macros, each taken from `shared` when this item does not hold it.
    package func resolving(shared: DicomFrameGeometryGroups?) -> DicomFrameGeometryGroups {
        DicomFrameGeometryGroups(
            frameContent: frameContent ?? shared?.frameContent,
            pixelMeasures: pixelMeasures ?? shared?.pixelMeasures,
            planePosition: planePosition ?? shared?.planePosition,
            planeOrientation: planeOrientation ?? shared?.planeOrientation,
            derivationImage: derivationImage ?? shared?.derivationImage
        )
    }

    private static func frameContent(from dataSet: DicomDataSet) -> DicomFrameContent? {
        let dimensionIndexValues = dataSet.ints(for: .dimensionIndexValues)
        let stackID = dataSet.string(for: .stackID)
        let inStackPositionNumber = dataSet.int(for: .inStackPositionNumber)
        let temporalPositionIndex = dataSet.int(for: .temporalPositionIndex)
        let frameAcquisitionNumber = dataSet.int(for: .frameAcquisitionNumber)
        guard !dimensionIndexValues.isEmpty ||
              stackID != nil ||
              inStackPositionNumber != nil ||
              temporalPositionIndex != nil ||
              frameAcquisitionNumber != nil else {
            return nil
        }
        return DicomFrameContent(
            dimensionIndexValues: dimensionIndexValues,
            stackID: stackID,
            inStackPositionNumber: inStackPositionNumber,
            temporalPositionIndex: temporalPositionIndex,
            frameAcquisitionNumber: frameAcquisitionNumber
        )
    }

    private static func pixelMeasures(from dataSet: DicomDataSet) -> DicomPixelMeasures? {
        let spacing = dataSet.decimalStrings(for: .pixelSpacing)
        let pixelSpacing = spacing.count >= 2 ? SIMD2<Double>(spacing[0], spacing[1]) : nil
        let sliceThickness = dataSet.decimalString(for: .sliceThickness)
        let spacingBetweenSlices = dataSet.decimalString(for: .sliceSpacing)
        guard pixelSpacing != nil || sliceThickness != nil || spacingBetweenSlices != nil else {
            return nil
        }
        return DicomPixelMeasures(
            pixelSpacing: pixelSpacing,
            sliceThickness: sliceThickness,
            spacingBetweenSlices: spacingBetweenSlices
        )
    }

    private static func planePosition(from dataSet: DicomDataSet) -> DicomPlanePosition? {
        let values = dataSet.decimalStrings(for: .imagePositionPatient)
        guard values.count >= 3 else { return nil }
        return DicomPlanePosition(imagePositionPatient: SIMD3<Double>(values[0], values[1], values[2]))
    }

    private static func planeOrientation(from dataSet: DicomDataSet) -> DicomPlaneOrientation? {
        let values = dataSet.decimalStrings(for: .imageOrientationPatient)
        guard values.count >= 6 else { return nil }
        return DicomPlaneOrientation(
            row: SIMD3<Double>(values[0], values[1], values[2]),
            column: SIMD3<Double>(values[3], values[4], values[5])
        )
    }

    private static func derivationImage(from items: [DicomSequenceItem]) -> DicomDerivationImage? {
        let sources = items.flatMap { item in
            item.dataSet.sequenceItems(for: .sourceImageSequence).map { source in
                sourceImageReference(from: source, derivationCode: item.dataSet[0x00089215]?.sequenceItems.first
                    .flatMap { DicomCodedConcept(dataSet: $0.dataSet) })
            }
        }
        return sources.isEmpty ? nil : DicomDerivationImage(sourceImages: sources)
    }

    private static func sourceImageReference(from item: DicomSequenceItem, derivationCode: DicomCodedConcept?) -> DicomSourceImageReference {
        DicomSourceImageReference(
            referencedSOPClassUID: item.dataSet.string(for: .referencedSOPClassUID),
            referencedSOPInstanceUID: item.dataSet.string(for: .referencedSOPInstanceUID),
            referencedFrameNumbers: item.dataSet.ints(for: .referencedFrameNumber),
            referencedSegmentNumbers: item.dataSet.ints(for: 0x0062000B),
            referencedWaveformChannels: item.dataSet.ints(for: 0x0040A0B0),
            derivationCode: derivationCode,
            purposeOfReferenceCode: item.dataSet[0x0040A170]?.sequenceItems.first
                .flatMap { DicomCodedConcept(dataSet: $0.dataSet) }
        )
    }
}
