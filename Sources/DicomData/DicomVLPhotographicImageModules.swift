//
//  DicomVLPhotographicImageModules.swift
//  DicomData
//
//  The VL Image (C.8.12.1) and Acquisition Context (C.7.6.14) modules of the VL Photographic Image IOD (A.32.4),
//  with the value constraints of C.8.12.1.1. The optional VL Photographic Equipment, Acquisition and Geolocation
//  modules are not composed, so the SOP Class is not a qualified profile.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The VL Image (C.8.12.1) and Acquisition Context (C.7.6.14) modules of the VL Photographic Image IOD (A.32.4),
/// with the value constraints of C.8.12.1.1. The optional VL Photographic Equipment, Acquisition and Geolocation
/// modules are not composed, so the SOP Class is not a qualified profile.
public enum DicomVLPhotographicImageModules {
    public static let sopClassUID = "1.2.840.10008.5.1.4.1.1.77.1.4"

    public static func rules(for dataSet: DicomDataSet,
                             conditions: DicomCompositeImageModules.Conditions = .init()) -> [DicomAttributeRule] {
        let context = DicomEnhancedImageTableRules.Context(root: dataSet, sopClassUID: sopClassUID, shared: nil, frame: nil,
                                                            frames: [], facts: conditions)
        // C.8.12.1.1: the values a VL image may hold. Image Type values 1 and 2 are checked apart, value 3 is free.
        let values: [Int: [DicomAttributeRule.Constraint]] = [
            0x00080008: [.requiredCondition(.known(imageType(in: dataSet)))],
            0x00280004: [.strings(["MONOCHROME2", "RGB", "YBR_FULL_422", "YBR_PARTIAL_420", "YBR_RCT", "YBR_ICT"])],
            0x00280100: [.integers([8])],
            0x00280101: [.integers([8])],
            0x00280102: [.integers([7])],
            0x00280103: [.integers([0])],
            0x00280002: [.integers([1, 3])],
            0x00280006: [.integers([0])],
            0x00282110: [.strings(["00", "01"])]
        ]
        let tables = ["C.8.12.1", "C.7.6.14"].flatMap { DicomEnhancedImageTableRules.rules(table: $0, context: context) }
        return tables.map { rule in
            guard let extra = values[rule.tag] else { return rule }
            return .init(tag: rule.tag, requirement: rule.requirement, condition: rule.condition,
                         mayBePresentOtherwise: rule.mayBePresentOtherwise, itemRules: rule.itemRules,
                         constraints: rule.constraints + extra)
        }
    }

    public static func validate(_ dataSet: DicomDataSet, conditions: DicomCompositeImageModules.Conditions = .init(),
                                limits: DicomAttributeValidator.Limits = .init()) -> DicomValidationReport {
        DicomAttributeValidator.validate(dataSet, rules: rules(for: dataSet, conditions: conditions), limits: limits)
    }

    private static func imageType(in dataSet: DicomDataSet) -> DicomAttributeRule.Truth {
        guard let element = dataSet[0x00080008], element.vr == .CS, case .strings(let values) = element.value else {
            return .undetermined
        }
        let trimmed = values.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ")) }
        guard trimmed.count >= 2 else { return .unsatisfied }
        return ["ORIGINAL", "DERIVED"].contains(trimmed[0]) && ["PRIMARY", "SECONDARY"].contains(trimmed[1])
            ? .satisfied : .unsatisfied
    }
}
