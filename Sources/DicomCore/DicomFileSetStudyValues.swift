//
//  DicomFileSetStudyValues.swift
//  DicomCore
//
//  Chooses the values that the PATIENT and STUDY records of a File-set take from the instances of
//  a study.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// What one instance states of its patient and study, for the PATIENT and STUDY records of a File-set.
struct DicomFileSetStudyValues {
    /// Images of one study that state it differently: no record could speak for both.
    struct Conflict: Error {
        let reason: String
    }

    var patientID: String?
    var patientName: String?
    var studyID: String?
    var studyDate: String?
    var studyTime: String?
    var studyDescription: String?
    var accessionNumber: String?
    /// Empty when the instance has none; it is then left out of every rule.
    let studyInstanceUID: String
    let seriesInstanceUID: String
    let sopInstanceUID: String
    let isImage: Bool

    /// The values with one set per study, the ones of its images. A report, key object, structure set or another
    /// document may state them otherwise or not at all; its file is not changed (IsiX issue #3921). The instances of
    /// `recordedStudies`, which already have their records, are returned as they are. Images that contradict one another
    /// are refused, or with `refusesConflicts` false the first one speaks for the study.
    static func resolved(
        _ values: [Self], recordedStudies: Set<String> = [], refusesConflicts: Bool = true
    ) throws -> [Self] {
        if refusesConflicts { try validate(values.filter { !recordedStudies.contains($0.studyInstanceUID) }) }
        let fields: [WritableKeyPath<Self, String?>] = [
            \.patientID, \.patientName, \.studyID, \.studyDate, \.studyTime, \.studyDescription, \.accessionNumber
        ]
        var result = values
        let studies = Dictionary(grouping: values.indices, by: { values[$0].studyInstanceUID })
        for (studyInstanceUID, study) in studies
        where !studyInstanceUID.isEmpty && !recordedStudies.contains(studyInstanceUID) {
            let ordered = study.sorted {
                let (left, right) = (values[$0], values[$1])
                if left.isImage != right.isImage { return left.isImage }
                // The image that identifies the patient speaks for the others, which come first without an ID.
                if (left.patientID == nil) != (right.patientID == nil) { return left.patientID != nil }
                return [left.patientID ?? "", left.seriesInstanceUID, left.sopInstanceUID]
                    .lexicographicallyPrecedes([right.patientID ?? "", right.seriesInstanceUID, right.sopInstanceUID])
            }
            for field in fields {
                let value = ordered.lazy.compactMap { values[$0][keyPath: field] }.first
                for index in study { result[index][keyPath: field] = value }
            }
            // Patient ID may be empty in the instances (Type 2) and a de-identified study has none, but the PATIENT
            // record needs one (Type 1). The Study Instance UID is stable, fits its 64 characters and is no other
            // study's, so two studies without a patient never share a record (IsiX issue #3870).
            for index in study where result[index].patientID == nil {
                result[index].patientID = String(studyInstanceUID.suffix(64))
            }
        }
        return result
    }

    /// Scoped to the study: one Patient ID may carry different names across studies, and each name then gets its own
    /// PATIENT record. A document of a study with images takes their values, so only the images have to agree.
    private static func validate(_ values: [Self]) throws {
        let studiesWithImages = Set(values.filter(\.isImage).map(\.studyInstanceUID))
        var stated: [String: String] = [:]
        for value in values where !value.studyInstanceUID.isEmpty
            && (value.isImage || !studiesWithImages.contains(value.studyInstanceUID)) {
            let fields: [(name: String, value: String?)] = [
                ("Patient ID", value.patientID),
                ("Patient Name", value.patientName.map(comparableName)),
                ("Study ID", value.studyID),
                ("Study Date", value.studyDate),
                ("Study Time", value.studyTime.map(comparableTime)),
                ("Study Description", value.studyDescription),
                ("Accession Number", value.accessionNumber)
            ]
            for field in fields {
                guard let text = field.value, !text.isEmpty else { continue }
                let key = "\(value.studyInstanceUID)\u{1F}\(field.name)"
                if let existing = stated[key], existing != text {
                    throw Conflict(reason: "\(value.studyInstanceUID) has conflicting \(field.name) values")
                }
                stated[key] = text
            }
        }
    }

    /// `name` without the delimiters and spaces that add nothing to it: `DOE^JOHN^^` is `DOE^JOHN`.
    private static func comparableName(_ name: String) -> String {
        func joined(_ parts: [String], by separator: String) -> String {
            var parts = parts
            while parts.last?.isEmpty == true { parts.removeLast() }
            return parts.joined(separator: separator)
        }
        let groups = name.components(separatedBy: "=").map { group in
            joined(group.components(separatedBy: "^").map { $0.trimmingCharacters(in: .whitespaces) }, by: "^")
        }
        return joined(groups, by: "=")
    }

    /// `time` to the second: an object made from the study may state its time without the fraction.
    private static func comparableTime(_ time: String) -> String {
        String(time.prefix { $0 != "." })
    }
}
