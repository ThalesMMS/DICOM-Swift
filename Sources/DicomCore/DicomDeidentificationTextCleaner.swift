//
//  DicomDeidentificationTextCleaner.swift
//  DicomCore
//
//  Replaces the identifiers a data set carries about its own patient inside free text (PS3.15 E.3.6,
//  Clean Descriptors; issue #3408). It finds only values the data set states, as whole words.
//

import Foundation

struct DicomDeidentificationTextCleaner: Sendable {
    static let replacement = "REMOVED"
    /// Shorter values (initials, particles such as "DE") would match ordinary words of a description.
    static let minimumLength = 3

    private let expression: NSRegularExpression?

    init(identifiers: [String]) {
        let unique = Set(identifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= Self.minimumLength })
        guard !unique.isEmpty else { expression = nil; return }
        // Longest first, so "ANA MARIA" is preferred over "ANA" at the same position.
        let alternatives = unique.sorted { ($0.count, $0) > ($1.count, $1) }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        expression = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:\(alternatives))(?![\\p{L}\\p{N}])",
                                              options: [.caseInsensitive])
    }

    /// The identifiers of `dataSet`: patient names and their components, patient IDs, accession number and
    /// the birth date in its usual written forms.
    init(dataSet: DicomDataSet) {
        var identifiers: [String] = []
        for tag in [DicomTag.patientName.rawValue, 0x0010_1001, 0x0010_1005, 0x0010_1060] {
            for name in dataSet.element(for: tag)?.stringValues ?? [] {
                for group in name.components(separatedBy: "=") {
                    let components = group.components(separatedBy: "^").filter { !$0.isEmpty }
                    identifiers.append(components.joined(separator: " "))
                    for component in components {
                        identifiers.append(component)
                        identifiers += component.components(separatedBy: .whitespaces)
                    }
                }
            }
        }
        for tag in [DicomTag.patientID.rawValue, 0x0010_1000, 0x0008_0050] {
            identifiers += dataSet.element(for: tag)?.stringValues ?? []
        }
        if let birth = dataSet.string(for: 0x0010_0030)?.trimmingCharacters(in: .whitespaces), birth.count == 8,
           birth.allSatisfy(\.isNumber) {
            let (y, m, d) = (String(birth.prefix(4)), String(birth.dropFirst(4).prefix(2)), String(birth.suffix(2)))
            identifiers += [birth, "\(y)-\(m)-\(d)", "\(y)/\(m)/\(d)", "\(y).\(m).\(d)", "\(d)/\(m)/\(y)", "\(m)/\(d)/\(y)",
                            "\(d)-\(m)-\(y)", "\(m)-\(d)-\(y)", "\(d).\(m).\(y)"]
        }
        self.init(identifiers: identifiers)
    }

    func cleaned(_ text: String, vr: DicomVR) -> String {
        guard let expression else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let result = expression.stringByReplacingMatches(in: text, range: range, withTemplate: Self.replacement)
        guard result != text else { return text }
        switch vr {
        case .SH, .CS, .AE: return String(result.prefix(16))
        case .LO: return String(result.prefix(64))
        default: return result
        }
    }
}
