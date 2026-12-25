//
//  DicomInheritedIdentification.swift
//  DicomCore
//
//  Patient and study identification copied from another object, in a form a new object can hold.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Patient and study identification copied from another object, in a form a new object can hold.
///
/// A source may hold values that its Value Representation does not allow, such as an Accession Number with a prefix of
/// the hospital, and a new object that repeats one is refused by its own validation. A value that fits is returned as
/// it is. ``PatientSex/writableValue(from:)`` does the same for Patient's Sex.
public enum DicomInheritedIdentification {
    /// Accession Number, Study ID (SH, 16 characters): the whole value, or an empty string when it does not fit.
    ///
    /// An identifier is never shortened, because what is left of it can be that of another order or patient.
    public static func shortIdentifier(_ value: String?) -> String {
        identifier(value, limit: 16)
    }

    /// Patient ID (LO, 64 characters): the whole value, or an empty string when it does not fit.
    public static func longIdentifier(_ value: String?) -> String {
        identifier(value, limit: 64)
    }

    /// Patient's Name, Referring Physician's Name (PN): the name, or a shorter one when it does not fit, or an empty
    /// string when it has a character no name holds.
    ///
    /// A name has at most three component groups, and a group at most five components and 64 characters, its "="
    /// included. The components past the fifth are joined to it, and a group keeps the whole characters that fit.
    public static func personName(_ value: String?) -> String {
        let name = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.unicodeScalars.contains(where: { scalar in
            scalar == "\\" || scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
        }) else { return "" }
        let groups = name.components(separatedBy: "=").prefix(3)
        return groups.enumerated().map { index, group in
            var components = group.components(separatedBy: "^")
            if components.count > 5 {
                components[4...] = [components[4...].filter { !$0.isEmpty }.joined(separator: " ")]
            }
            let limit = index < groups.count - 1 ? 63 : 64
            var shortened = ""
            var count = 0
            for character in components.joined(separator: "^") {
                count += character.unicodeScalars.count
                guard count <= limit else { break }
                shortened.append(character)
            }
            return shortened
        }.joined(separator: "=")
    }

    /// Study Description, Institution Name (LO, 64 characters): the value, or its beginning up to the last whole
    /// character that fits.
    public static func description(_ value: String?) -> String {
        guard let value, value.unicodeScalars.count > 64 else { return value ?? "" }
        var shortened = ""
        var count = 0
        for character in value.trimmingCharacters(in: .whitespacesAndNewlines) {
            count += character.unicodeScalars.count
            guard count <= 64 else { break }
            shortened.append(character)
        }
        return shortened.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A DA value: the date, also from the older form with separators (`1998.01.02`), or an empty string.
    public static func date(_ value: String?) -> String {
        temporal(value, vr: .DA) { text in
            let parts = text.split(omittingEmptySubsequences: false) { ".-/".contains($0) }
            return parts.map(\.count) == [4, 2, 2] ? [parts.joined()] : []
        }
    }

    /// A TM value: the time, also from the older form with separators (`10:20:30.5`), or an empty string.
    public static func time(_ value: String?) -> String {
        temporal(value, vr: .TM) { text in
            let halves = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            let parts = (halves.first ?? "").split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count > 1, parts.allSatisfy({ $0.count == 2 }) else { return [] }
            // Without the fraction when it has more digits than the attribute takes.
            let whole = parts.joined()
            return halves.count > 1 ? ["\(whole).\(halves[1])", whole] : [whole]
        }
    }

    private static func identifier(_ value: String?, limit: Int) -> String {
        guard let value else { return "" }
        return [value, value.trimmingCharacters(in: .whitespacesAndNewlines)].first { text in
            text.unicodeScalars.count <= limit && !text.unicodeScalars.contains { scalar in
                scalar == "\\" || scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
            }
        } ?? ""
    }

    private static func temporal(_ value: String?, vr: DicomVR, older: (String) -> [String]) -> String {
        guard let value else { return "" }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return ([text] + older(text)).first { DicomTemporalValueValidator.valid($0, vr: vr, query: false) } ?? ""
    }
}
