//
//  DCMDecoder+EnhancedMultiframe.swift
//  DicomCore
//
//  Adds enhanced multiframe support to DCMDecoder.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

extension DCMDecoder {
    public var enhancedMultiframeFunctionalGroups: DicomEnhancedMultiframeFunctionalGroups? {
        synchronized {
            if let cachedFunctionalGroups { return cachedFunctionalGroups }
            let groups = parseFunctionalGroupsUnsafe()
            if fileReadSucceeded { cachedFunctionalGroups = .some(groups) }
            return groups
        }
    }

    private func parseFunctionalGroupsUnsafe() -> DicomEnhancedMultiframeFunctionalGroups? {
        let sharedItems = parseFunctionalGroupItemsUnsafe(for: .sharedFunctionalGroupsSequence)
        let perFrameItems = parseFunctionalGroupItemsUnsafe(for: .perFrameFunctionalGroupsSequence)
        guard !sharedItems.isEmpty || !perFrameItems.isEmpty else { return nil }
        if (sharedItems + perFrameItems).contains(where: DicomEnhancedMultiframeParser.declaresZeroRescaleSlope) {
            logger.warning("Corrected data: Rescale Slope (0028,1053) of a functional group is 0; treated as 1")
        }
        // Only declared frames without an item of their own have to be checked against the Pixel Data.
        let storableFrames = perFrameItems.count < nImages ? storableFrameCount : nImages
        let dimensionOrganizationItems = parseFunctionalGroupItemsUnsafe(for: .dimensionOrganizationSequence)
        let dimensionIndexItems = parseFunctionalGroupItemsUnsafe(for: .dimensionIndexSequence)
        return DicomEnhancedMultiframeParser.makeFunctionalGroups(
            sharedItems: sharedItems,
            perFrameItems: perFrameItems,
            declaredFrameCount: max(1, nImages),
            storableFrameCount: storableFrames,
            dimensionOrganizationItems: dimensionOrganizationItems,
            dimensionIndexItems: dimensionIndexItems,
            littleEndian: littleEndian
        )
    }

    public func enhancedFrameGeometry(at index: Int) -> DicomFrameGeometry? {
        enhancedMultiframeFunctionalGroups?.geometry(forFrame: index)
    }

    private func parseFunctionalGroupItemsUnsafe(for tag: DicomTag) -> [DicomSequenceItem] {
        sequenceItemsUnsafe(for: tag, valueLengthLimit: Self.voiLUTValueLengthLimit, context: contextualVRContextUnsafe())
    }
}
