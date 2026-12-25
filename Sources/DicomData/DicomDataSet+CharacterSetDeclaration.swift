//
//  DicomDataSet+CharacterSetDeclaration.swift
//  DicomData
//
//  Declares Specific Character Set (0008,0005) for a data set built in memory whose text
//  does not fit the default repertoire (issue #3385).
//

import Foundation

public extension DicomDataSetWriter {
    /// Part 10 bytes of an object built in memory, whose text is Unicode and not yet bound to a character set:
    /// `declaringCharacterSetForText()` declares the one it needs (IsiX issue #3786), and in UTF-8 the names go to
    /// the component groups that can hold them.
    static func part10Data(
        fromNewObject dataSet: DicomDataSet,
        options: DicomPart10WriterOptions = DicomPart10WriterOptions()
    ) throws -> Data {
        let declared = dataSet.declaringCharacterSetForText()
        let isUnicode = declared.string(for: .specificCharacterSet) == "ISO_IR 192"
        return try part10Data(from: isUnicode ? declared.placingIdeographicNames() : declared, options: options)
    }
}

extension DicomDataSet {
    /// The data set with every Person Name whose first component group holds ideographs or hangul moved to the
    /// ideographic group, the first left empty: `张^三` becomes `=张^三` (IsiX issue #4189). A source in GB 18030,
    /// Japanese or Korean may state such a name in the first group, and in UTF-8 it is not valid there (PS3.5 6.2.1.2).
    func placingIdeographicNames() -> DicomDataSet {
        var placed = self
        for element in elements {
            let value: DicomDataValue
            switch element.value {
            case .strings(let names) where element.vr == .PN:
                value = .strings(names.map(Self.placingIdeographs))
            case .sequence(let items):
                value = .sequence(items.map { DicomSequenceItem(dataSet: $0.dataSet.placingIdeographicNames()) })
            default:
                continue
            }
            if value != element.value { placed.set(DicomDataElement(tag: element.tag, vr: element.vr, value: value)) }
        }
        return placed
    }

    private static func placingIdeographs(_ name: String) -> String {
        let groups = name.components(separatedBy: "=")
        guard !DicomTextValueValidator.isAlphabeticGroup(groups[0]) else { return name }
        let others = groups.dropFirst().filter { !$0.isEmpty && $0 != groups[0] }
        return (["", groups[0]] + others).prefix(3).joined(separator: "=")
    }
}

public extension DicomDataSet {
    /// The data set with Specific Character Set (0008,0005) declared when its text needs one and none is
    /// declared: `ISO_IR 100` when every character is Latin-1, `ISO_IR 192` otherwise. A data set whose
    /// text is all in the default repertoire, or that already declares a character set, is returned as is.
    func declaringCharacterSetForText() -> DicomDataSet {
        guard element(for: .specificCharacterSet)?.stringValues.contains(where: { !$0.isEmpty }) != true else {
            return self
        }
        var needsDeclaration = false
        var fitsLatin1 = true
        Self.scanText(of: self) { scalar in
            guard scalar.value > 0x7F else { return }
            needsDeclaration = true
            if scalar.value > 0xFF || (0x80...0x9F).contains(scalar.value) { fitsLatin1 = false }
        }
        guard needsDeclaration else { return self }
        return setting(DicomDataElement(
            tag: DicomTag.specificCharacterSet.rawValue,
            vr: .CS,
            value: .strings([fitsLatin1 ? "ISO_IR 100" : "ISO_IR 192"])
        ))
    }

    private static func scanText(of dataSet: DicomDataSet, _ visit: (Unicode.Scalar) -> Void) {
        for element in dataSet.elements {
            switch element.value {
            case .strings(let values):
                for value in values { value.unicodeScalars.forEach(visit) }
            case .sequence(let items):
                for item in items { scanText(of: item.dataSet, visit) }
            default:
                break
            }
        }
    }
}
