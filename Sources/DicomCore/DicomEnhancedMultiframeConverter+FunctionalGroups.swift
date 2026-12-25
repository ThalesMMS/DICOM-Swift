//
//  DicomEnhancedMultiframeConverter+FunctionalGroups.swift
//  DicomCore
//
//  Writes the acquisition functional groups of an Enhanced CT/MR frame as attributes of the classic
//  instance, and names the groups that have no place in it.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

extension DicomEnhancedMultiframeConverter {
    private static let frameContent = DicomTag.frameContentSequence.rawValue
    private static let frameAnatomy = 0x0020_9071

    /// Groups the converter writes from their typed form, or restores element by element.
    private static let groupsWrittenElsewhere: Set<Int> = [
        DicomTag.pixelMeasuresSequence.rawValue,
        DicomTag.planePositionSequence.rawValue,
        DicomTag.planeOrientationSequence.rawValue,
        DicomTag.pixelValueTransformationSequence.rawValue,
        unassignedSharedConvertedAttributesSequence,
        unassignedPerFrameConvertedAttributesSequence
    ]

    /// Groups that are themselves an attribute of the classic image: Referenced Image and Real World Value Mapping.
    private static let groupsKeptAsSequence: Set<Int> = [0x0008_1140, 0x0040_9096]

    /// Groups with one item whose attributes describe the image and keep their meaning at its top level.
    private static let groupsWithImageAttributes: Set<Int> = [
        frameContent,
        frameAnatomy,
        0x0018_9477, // Irradiation Event Identification
        0x0018_9118, // Cardiac Synchronization
        0x0020_9253, // Respiratory Synchronization
        0x0018_9329, // CT Image Frame Type
        0x0018_9301, // CT Acquisition Type
        0x0018_9304, // CT Acquisition Details
        0x0018_9308, // CT Table Dynamics
        0x0018_9326, // CT Position
        0x0018_9312, // CT Geometry
        0x0018_9314, // CT Reconstruction
        0x0018_9321, // CT Exposure
        0x0018_9325, // CT X-Ray Details
        0x0018_9226, // MR Image Frame Type
        0x0018_9112, // MR Timing and Related Parameters
        0x0018_9125, // MR FOV/Geometry
        0x0018_9114, // MR Echo
        0x0018_9115, // MR Modifier
        0x0018_9006, // MR Imaging Modifier
        0x0018_9042, // MR Receive Coil
        0x0018_9049, // MR Transmit Coil
        0x0018_9119, // MR Averages
        0x0018_9117  // MR Diffusion
    ]

    /// Place of the frame in the multiframe object, which the order of the classic instances replaces.
    private static let framePlaceElements: Set<Int> = [
        DicomTag.stackID.rawValue, DicomTag.inStackPositionNumber.rawValue, DicomTag.dimensionIndexValues.rawValue
    ]

    /// Identity, pixel structure and multiframe attributes, which a functional group never sets on the classic instance.
    static let attributesNeverRestored: Set<Int> = [
        DicomTag.sopClassUID.rawValue, DicomTag.sopInstanceUID.rawValue, DicomTag.seriesInstanceUID.rawValue, DicomTag.studyInstanceUID.rawValue,
        DicomTag.frameOfReferenceUID.rawValue, DicomTag.instanceNumber.rawValue, DicomTag.imageType.rawValue, DicomTag.pixelData.rawValue,
        DicomTag.numberOfFrames.rawValue, DicomTag.rows.rawValue, DicomTag.columns.rawValue, DicomTag.bitsAllocated.rawValue,
        DicomTag.bitsStored.rawValue, DicomTag.highBit.rawValue, DicomTag.pixelRepresentation.rawValue, DicomTag.samplesPerPixel.rawValue,
        DicomTag.photometricInterpretation.rawValue, DicomTag.sharedFunctionalGroupsSequence.rawValue, DicomTag.perFrameFunctionalGroupsSequence.rawValue,
        DicomTag.sourceImageSequence.rawValue
    ]

    /// Writes the groups of one frame that `flatten` does not, the frame's own over the shared ones, and returns the
    /// tags of the groups whose content the classic instance does not hold.
    func restoreFunctionalGroups(
        _ typed: DicomFrameFunctionalGroups,
        shared: DicomSequenceItem?,
        perFrame: DicomSequenceItem?,
        into dataSet: inout DicomDataSet
    ) -> Set<Int> {
        var unmapped = Set<Int>()
        let tags = Set((shared?.dataSet.elements ?? []).map(\.tag)).union((perFrame?.dataSet.elements ?? []).map(\.tag))
        for tag in tags.sorted() {
            let own: DicomDataElement? = perFrame?[tag].flatMap { Self.isEmpty($0) ? nil : $0 }
            guard let group = own ?? shared?[tag], !Self.isEmpty(group), !Self.groupsWrittenElsewhere.contains(tag),
                  tag & 0xFFFF != 0, !(group.isPrivate && tag & 0xFFFF <= 0xFF) else { continue }
            if tag == DicomTag.frameVOILUTSequence.rawValue {
                if !restoreVOILUTs(typed.frameVOI, own: own, shared: shared?[tag], into: &dataSet) { unmapped.insert(tag) }
            } else if Self.groupsKeptAsSequence.contains(tag) {
                dataSet.set(group)
            } else if Self.groupsWithImageAttributes.contains(tag), let item = group.sequenceItems.first,
                      group.sequenceItems.dropFirst().allSatisfy({ $0 == item }) {
                for element in item.dataSet.elements where element.element != 0 {
                    if element.isPrivate {
                        unmapped.insert(tag)
                    } else if !Self.attributesNeverRestored.contains(element.tag), !Self.framePlaceElements.contains(element.tag) {
                        dataSet.set(element)
                    }
                }
                setClassicEquivalents(of: item, into: &dataSet)
            } else {
                unmapped.insert(tag)
            }
        }
        return unmapped
    }

    private static func isEmpty(_ group: DicomDataElement) -> Bool {
        switch group.value {
        case .empty: true
        case .sequence(let items): items.isEmpty
        default: false
        }
    }

    /// The windows come from the typed group. False when the group has a LUT that could not be read.
    private func restoreVOILUTs(
        _ frameVOI: DicomFrameVOI?, own: DicomDataElement?, shared: DicomDataElement?, into dataSet: inout DicomDataSet
    ) -> Bool {
        let sources = [own, shared].compactMap { $0?.sequenceItems.first?[.voiLUTSequence] }.filter { !Self.isEmpty($0) }
        guard let source = sources.first else { return true }
        guard let frameVOI, !frameVOI.voiLUTs.isEmpty else {
            // A frame with windows of its own replaces the LUT of the shared group.
            return own != nil && own?.sequenceItems.first?[.voiLUTSequence] == nil && frameVOI != nil
        }
        dataSet.set(source)
        return true
    }

    /// Classic CT and MR name some of these values with another attribute, VR or term.
    private func setClassicEquivalents(of item: DicomSequenceItem, into dataSet: inout DicomDataSet) {
        func number(_ tag: Int) -> Double? { item[tag]?.floatValue.flatMap { $0.isFinite ? $0 : nil } }
        func text(_ tag: Int) -> String? {
            item[tag]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        }
        func set(_ tag: Int, _ vr: DicomVR, _ value: String) {
            dataSet.set(DicomDataElement(tag: tag, vr: vr, value: .strings([value])))
        }

        // Effective Echo Time, Inversion Times, Transmitter Frequency, Nominal Cardiac Trigger Delay Time.
        for (source, classic) in [
            (0x0018_9082, 0x0018_0081), (0x0018_9079, 0x0018_0082), (0x0018_9098, 0x0018_0084), (0x0020_9153, 0x0018_1060)
        ] {
            if let value = number(source), item[source]?.floatValues.count == 1 { set(classic, .DS, decimal(value)) }
        }
        // Exposure Time in ms, X-Ray Tube Current in mA and Exposure in mAs are whole numbers in a classic CT.
        for (source, classic) in [(0x0018_9328, 0x0018_1150), (0x0018_9330, 0x0018_1151), (0x0018_9332, 0x0018_1152)] {
            if let value = number(source)?.rounded(), value >= 1, value <= Double(Int32.max) {
                set(classic, .IS, String(Int(value)))
            }
        }
        // In-plane Phase Encoding Direction.
        switch text(0x0018_1312) {
        case "COLUMN": set(0x0018_1312, .CS, "COL")
        case "OTHER": dataSet.remove(0x0018_1312)
        default: break
        }
        // Frame Laterality.
        if let laterality = text(0x0020_9072), ["R", "L", "U", "B"].contains(laterality) {
            set(0x0020_0062, .CS, laterality)
            if laterality == "R" || laterality == "L" { set(0x0020_0060, .CS, laterality) }
        }
        // Frame Acquisition DateTime, or the Frame Reference DateTime when the first is absent.
        if let dateTime = text(0x0018_9074) ?? text(0x0018_9151), dateTime.count >= 8, dateTime.prefix(8).allSatisfy(\.isNumber) {
            set(0x0008_002A, .DT, dateTime)
            set(0x0008_0022, .DA, String(dateTime.prefix(8)))
            let time = dateTime.dropFirst(8).prefix(while: { $0.isNumber || $0 == "." })
            if time.count >= 2 { set(0x0008_0032, .TM, String(time)) }
        }
    }
}
