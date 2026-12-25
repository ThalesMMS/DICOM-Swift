//
//  DicomEnhancedMultiframeFunctionalGroups.swift
//  DicomCore
//
//  Parsed Enhanced Multi-frame functional groups with resolved per-frame metadata.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation
import simd

/// Parsed Enhanced Multi-frame functional groups with resolved per-frame metadata.
public struct DicomEnhancedMultiframeFunctionalGroups: Equatable, Sendable {
    public let shared: DicomFrameFunctionalGroups?
    public let perFrame: [DicomFrameFunctionalGroups]
    public let declaredFrameCount: Int
    public let frames: [DicomEnhancedFrame]
    public let dimensionOrganization: DicomEnhancedDimensionOrganization?

    /// - Parameter storableFrameCount: The most frames the Pixel Data can hold. Declared frames past it that have no
    ///   item in `perFrame` are left out of `frames`.
    public init(
        shared: DicomFrameFunctionalGroups?,
        perFrame: [DicomFrameFunctionalGroups],
        declaredFrameCount: Int,
        dimensionOrganization: DicomEnhancedDimensionOrganization? = nil,
        storableFrameCount: Int = .max
    ) {
        let frameCount = max(min(declaredFrameCount, storableFrameCount), perFrame.count)
        self.shared = shared
        self.perFrame = perFrame
        self.declaredFrameCount = declaredFrameCount
        self.dimensionOrganization = dimensionOrganization
        self.frames = (0..<frameCount).map { index in
            let resolved = perFrame[safe: index]?.resolving(shared: shared) ?? DicomFrameFunctionalGroups().resolving(shared: shared)
            return DicomEnhancedFrame(index: index, functionalGroups: resolved)
        }
    }

    public var frameCount: Int {
        frames.count
    }

    /// Frames sorted for volume/MPR construction using patient-space position when available.
    public var framesInSpatialOrder: [DicomEnhancedFrame] {
        frames.sorted { lhs, rhs in
            if lhs.functionalGroups.frameContent?.stackID != rhs.functionalGroups.frameContent?.stackID {
                return (lhs.functionalGroups.frameContent?.stackID ?? "") < (rhs.functionalGroups.frameContent?.stackID ?? "")
            }
            if let left = lhs.geometry?.positionAlongNormal,
               let right = rhs.geometry?.positionAlongNormal,
               left != right {
                return left < right
            }
            if let left = lhs.functionalGroups.frameContent?.inStackPositionNumber,
               let right = rhs.functionalGroups.frameContent?.inStackPositionNumber,
               left != right {
                return left < right
            }
            return lhs.index < rhs.index
        }
    }

    /// Frames sorted for cine/playback using temporal frame content when available.
    public var framesInTemporalOrder: [DicomEnhancedFrame] {
        frames.sorted { lhs, rhs in
            if let left = lhs.functionalGroups.frameContent?.temporalPositionIndex,
               let right = rhs.functionalGroups.frameContent?.temporalPositionIndex,
               left != right {
                return left < right
            }
            if let left = lhs.functionalGroups.frameContent?.frameAcquisitionNumber,
               let right = rhs.functionalGroups.frameContent?.frameAcquisitionNumber,
               left != right {
                return left < right
            }
            return lhs.index < rhs.index
        }
    }

    public func geometry(forFrame index: Int) -> DicomFrameGeometry? {
        frames[safe: index]?.geometry
    }
}

/// Dimension Organization and Dimension Index definitions that describe how
/// Enhanced frames are partitioned into logical stacks and other dimensions.
public struct DicomEnhancedDimensionOrganization: Equatable, Sendable {
    public let organizationUIDs: [String]
    public let indexes: [DicomEnhancedDimensionIndex]

    public init(organizationUIDs: [String], indexes: [DicomEnhancedDimensionIndex]) {
        self.organizationUIDs = organizationUIDs
        self.indexes = indexes
    }
}

/// One top-level Dimension Index Sequence item. Optional fields are preserved
/// so the volume validator can reject malformed definitions instead of
/// silently dropping them during parsing.
public struct DicomEnhancedDimensionIndex: Hashable, Sendable {
    public let organizationUID: String?
    public let dimensionIndexPointer: Int?
    public let functionalGroupPointer: Int?
    public let dimensionIndexPrivateCreator: String?
    public let functionalGroupPrivateCreator: String?
    public let descriptionLabel: String?

    public init(
        organizationUID: String?,
        dimensionIndexPointer: Int?,
        functionalGroupPointer: Int?,
        dimensionIndexPrivateCreator: String? = nil,
        functionalGroupPrivateCreator: String? = nil,
        descriptionLabel: String? = nil
    ) {
        self.organizationUID = organizationUID
        self.dimensionIndexPointer = dimensionIndexPointer
        self.functionalGroupPointer = functionalGroupPointer
        self.dimensionIndexPrivateCreator = dimensionIndexPrivateCreator
        self.functionalGroupPrivateCreator = functionalGroupPrivateCreator
        self.descriptionLabel = descriptionLabel
    }
}

/// Functional group macros resolved for one frame.
public struct DicomFrameFunctionalGroups: Equatable, Sendable {
    public let frameContent: DicomFrameContent?
    public let pixelMeasures: DicomPixelMeasures?
    public let planePosition: DicomPlanePosition?
    public let planeOrientation: DicomPlaneOrientation?
    public let derivationImage: DicomDerivationImage?
    public let pixelValueTransformation: DicomPixelValueTransformation?
    public let frameVOI: DicomFrameVOI?
    /// Imager Pixel Spacing (0018,1164) of the Frame Pixel Data Properties macro of an Enhanced XA or XRF image: the
    /// row spacing, then the column spacing, at the detector.
    public let imagerPixelSpacing: SIMD2<Double>?

    public init(
        frameContent: DicomFrameContent? = nil,
        pixelMeasures: DicomPixelMeasures? = nil,
        planePosition: DicomPlanePosition? = nil,
        planeOrientation: DicomPlaneOrientation? = nil,
        derivationImage: DicomDerivationImage? = nil,
        pixelValueTransformation: DicomPixelValueTransformation? = nil,
        frameVOI: DicomFrameVOI? = nil,
        imagerPixelSpacing: SIMD2<Double>? = nil
    ) {
        self.frameContent = frameContent
        self.pixelMeasures = pixelMeasures
        self.planePosition = planePosition
        self.planeOrientation = planeOrientation
        self.derivationImage = derivationImage
        self.pixelValueTransformation = pixelValueTransformation
        self.frameVOI = frameVOI
        self.imagerPixelSpacing = imagerPixelSpacing
    }

    public func resolving(shared: DicomFrameFunctionalGroups?) -> DicomFrameFunctionalGroups {
        DicomFrameFunctionalGroups(
            frameContent: frameContent ?? shared?.frameContent,
            pixelMeasures: pixelMeasures ?? shared?.pixelMeasures,
            planePosition: planePosition ?? shared?.planePosition,
            planeOrientation: planeOrientation ?? shared?.planeOrientation,
            derivationImage: derivationImage ?? shared?.derivationImage,
            pixelValueTransformation: pixelValueTransformation ?? shared?.pixelValueTransformation,
            frameVOI: frameVOI ?? shared?.frameVOI,
            imagerPixelSpacing: imagerPixelSpacing ?? shared?.imagerPixelSpacing
        )
    }
}

/// One zero-based Enhanced Multi-frame frame with resolved functional groups.
public struct DicomEnhancedFrame: Equatable, Sendable {
    public let index: Int
    public let functionalGroups: DicomFrameFunctionalGroups
    public let geometry: DicomFrameGeometry?

    public init(index: Int, functionalGroups: DicomFrameFunctionalGroups) {
        self.index = index
        self.functionalGroups = functionalGroups
        self.geometry = DicomFrameGeometry(frameIndex: index, functionalGroups: functionalGroups)
    }
}

/// Pixel Value Transformation Functional Group rescale values.
public struct DicomPixelValueTransformation: Equatable, Sendable {
    public let rescaleIntercept: Double
    public let rescaleSlope: Double
    /// Rescale Type (0028,1054), the unit of the rescaled values, when the group declares it (issue #3037).
    public let rescaleType: String?

    public init(rescaleIntercept: Double, rescaleSlope: Double, rescaleType: String? = nil) {
        self.rescaleIntercept = rescaleIntercept
        self.rescaleSlope = rescaleSlope
        self.rescaleType = rescaleType
    }
}

extension DicomPlaneOrientation {
    /// The direction cosines scaled to unit length; nil when they are not finite, are more than 1e-2 from unit
    /// length or more than 1e-3 from orthogonal. These are the limits the classic series loader applies to Image
    /// Orientation (Patient), and they accept cosines rounded to three decimals (issue #3362).
    var unitDirections: DicomPlaneOrientation? {
        let rowLength = simd_length(row), columnLength = simd_length(column)
        guard rowLength.isFinite, columnLength.isFinite,
              abs(rowLength - 1) <= 1e-2, abs(columnLength - 1) <= 1e-2 else { return nil }
        let unit = DicomPlaneOrientation(row: row / rowLength, column: column / columnLength)
        let dot = simd_dot(unit.row, unit.column)
        guard dot.isFinite, abs(dot) <= 1e-3 else { return nil }
        return unit
    }

    /// Whether two unit orientations point the same way, judged by the angle between their cosines: `1 - cos` at
    /// most 2e-6, about 0.11 degrees, the most two cosines rounded to three decimals independently can differ. The
    /// classic series loader compares slices the same way (issue #3324).
    func hasSameDirections(as other: DicomPlaneOrientation) -> Bool {
        1 - simd_dot(row, other.row) <= 2e-6 && 1 - simd_dot(column, other.column) <= 2e-6
    }
}

extension DicomFrameGeometry {
    public init?(frameIndex: Int, functionalGroups: DicomFrameFunctionalGroups) {
        self.init(frameIndex: frameIndex, groups: DicomFrameGeometryGroups(
            frameContent: functionalGroups.frameContent,
            pixelMeasures: functionalGroups.pixelMeasures,
            planePosition: functionalGroups.planePosition,
            planeOrientation: functionalGroups.planeOrientation,
            derivationImage: functionalGroups.derivationImage
        ))
    }
}

enum DicomEnhancedMultiframeParser {
    static func makeFunctionalGroups(
        sharedItems: [DicomSequenceItem],
        perFrameItems: [DicomSequenceItem],
        declaredFrameCount: Int,
        storableFrameCount: Int = .max,
        dimensionOrganizationItems: [DicomSequenceItem] = [],
        dimensionIndexItems: [DicomSequenceItem] = [],
        littleEndian: Bool = true
    ) -> DicomEnhancedMultiframeFunctionalGroups? {
        guard !sharedItems.isEmpty || !perFrameItems.isEmpty else { return nil }
        return DicomEnhancedMultiframeFunctionalGroups(
            shared: sharedItems.first.map { functionalGroups(from: $0.dataSet, littleEndian: littleEndian) },
            perFrame: perFrameItems.map { functionalGroups(from: $0.dataSet, littleEndian: littleEndian) },
            declaredFrameCount: declaredFrameCount,
            dimensionOrganization: dimensionOrganization(
                organizationItems: dimensionOrganizationItems,
                indexItems: dimensionIndexItems
            ),
            storableFrameCount: storableFrameCount
        )
    }

    private static func dimensionOrganization(
        organizationItems: [DicomSequenceItem],
        indexItems: [DicomSequenceItem]
    ) -> DicomEnhancedDimensionOrganization? {
        guard !organizationItems.isEmpty || !indexItems.isEmpty else { return nil }
        return DicomEnhancedDimensionOrganization(
            organizationUIDs: organizationItems.compactMap {
                $0.dataSet.string(for: .dimensionOrganizationUID)
            },
            indexes: indexItems.map { item in
                DicomEnhancedDimensionIndex(
                    organizationUID: item.dataSet.string(for: .dimensionOrganizationUID),
                    dimensionIndexPointer: item.dataSet.int(for: .dimensionIndexPointer),
                    functionalGroupPointer: item.dataSet.int(for: .functionalGroupPointer),
                    dimensionIndexPrivateCreator: item.dataSet.string(for: 0x0020_9213),
                    functionalGroupPrivateCreator: item.dataSet.string(for: 0x0020_9238),
                    descriptionLabel: item.dataSet.string(for: 0x0020_9421)
                )
            }
        )
    }

    private static func functionalGroups(
        from dataSet: DicomDataSet,
        littleEndian: Bool
    ) -> DicomFrameFunctionalGroups {
        let geometry = DicomFrameGeometryGroups(dataSet: dataSet)
        return DicomFrameFunctionalGroups(
            frameContent: geometry.frameContent,
            pixelMeasures: geometry.pixelMeasures,
            planePosition: geometry.planePosition,
            planeOrientation: geometry.planeOrientation,
            derivationImage: geometry.derivationImage,
            pixelValueTransformation: dataSet.firstNestedDataSet(for: .pixelValueTransformationSequence)
                .flatMap(pixelValueTransformation),
            frameVOI: dataSet.firstNestedDataSet(for: .frameVOILUTSequence).flatMap {
                frameVOI(from: $0, littleEndian: littleEndian)
            },
            // Frame Pixel Data Properties Sequence
            imagerPixelSpacing: dataSet.sequenceItems(for: 0x0028_9443).first.flatMap {
                let spacing = $0.dataSet.decimalStrings(for: 0x0018_1164)
                return spacing.count >= 2 ? SIMD2<Double>(spacing[0], spacing[1]) : nil
            }
        )
    }

    private static func frameVOI(
        from dataSet: DicomDataSet,
        littleEndian: Bool
    ) -> DicomFrameVOI? {
        let centers = dataSet.decimalStrings(for: .windowCenter)
        let widths = dataSet.decimalStrings(for: .windowWidth)
        let explanations = dataSet.strings(for: .windowCenterWidthExplanation)
        let windows = (0..<min(centers.count, widths.count)).compactMap { index in
            DicomFrameVOIWindow(
                center: centers[index],
                width: widths[index],
                explanation: explanations[safe: index]
            )
        }
        let voiLUTs = DicomVOILUTValidator.validate(
            items: dataSet.sequenceItems(for: .voiLUTSequence),
            littleEndian: littleEndian
        ).accepted
        guard !windows.isEmpty || !voiLUTs.isEmpty else { return nil }
        let normalizedFunction = dataSet.string(for: .voiLUTFunction)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let lutFunction = normalizedFunction?.isEmpty == false ? normalizedFunction : nil
        return DicomFrameVOI(windows: windows, voiLUTs: voiLUTs, lutFunction: lutFunction)
    }

    /// Whether the Pixel Value Transformation of a functional groups item has the Rescale Slope 0 that is read as 1.
    static func declaresZeroRescaleSlope(_ item: DicomSequenceItem) -> Bool {
        item.dataSet.firstNestedDataSet(for: .pixelValueTransformationSequence)?.decimalString(for: .rescaleSlope) == 0
    }

    private static func pixelValueTransformation(from dataSet: DicomDataSet) -> DicomPixelValueTransformation? {
        let intercept = dataSet.decimalString(for: .rescaleIntercept)
        let slope = dataSet.decimalString(for: .rescaleSlope)
        guard intercept != nil || slope != nil else { return nil }
        // A Rescale Slope of 0 maps every sample to the intercept; the classic object's is read as 1 too (issues #3053,
        // #4444). The items of the data set keep the value.
        let usableSlope = slope == 0 ? 1 : slope ?? 1
        let rescaleType = dataSet.string(for: .rescaleType)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DicomPixelValueTransformation(
            rescaleIntercept: intercept ?? 0,
            rescaleSlope: usableSlope,
            rescaleType: rescaleType?.isEmpty == false ? rescaleType : nil
        )
    }
}

private extension DicomDataSet {
    func firstNestedDataSet(for tag: DicomTag) -> DicomDataSet? {
        sequenceItems(for: tag).first?.dataSet
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
