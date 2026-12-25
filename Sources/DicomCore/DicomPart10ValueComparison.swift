//
//  DicomPart10ValueComparison.swift
//  DicomCore
//
//  Finds the elements a Part 10 rewrite lost or changed, from the bytes both files have for them.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Compares what two Part 10 files hold, value by value. Both are read by `DicomDataSetParser` from their encoded
/// bytes, not through `DCMDecoder.dataSet`: a value that data set gets wrong would otherwise be wrong on both sides
/// and pass (issue #4364).
///
/// Binary values must have the same bytes and text the same characters, each in the character set its own file
/// declares. What an equivalent encoding may change is accepted: the pad of an odd value, the VR a file gives,
/// defined or undefined sequence lengths, group lengths, and the replaced UIDs and texts.
struct DicomPart10ValueComparison {
    let uidValueReplacements: [String: String]
    /// The record offsets of a DICOMDIR, which follow the records to where the rewrite put them.
    let ignoresDirectoryOffsets: Bool
    /// The set the source was read in, in place of the one it declares (issue #4122).
    var assumedSourceCharacterSet: DicomSpecificCharacterSet?
    var textValueReplacements: [String: String] = [:]

    private static let directoryOffsetTags: Set<Int> = [0x0004_1200, 0x0004_1202, 0x0004_1400, 0x0004_1420]

    /// The first top-level element of `source`, or added to it, that `output` does not have with the same value.
    func firstChangedTag(from source: DicomDataSet, to output: DicomDataSet, ignoring ignoredTags: Set<Int>) -> Int? {
        changedTags(source, output, ignoring: ignoredTags,
                    sourceCharacterSet: assumedSourceCharacterSet ?? Self.characterSet(of: source, inheriting: .defaultCharacterSet),
                    outputCharacterSet: Self.characterSet(of: output, inheriting: .defaultCharacterSet)).first
    }

    private func changedTags(_ source: DicomDataSet, _ output: DicomDataSet, ignoring ignoredTags: Set<Int>,
                             sourceCharacterSet: DicomSpecificCharacterSet,
                             outputCharacterSet: DicomSpecificCharacterSet) -> [Int] {
        let tags = Set(source.elements.map(\.tag)).union(output.elements.map(\.tag)).subtracting(ignoredTags)
        return tags.sorted().filter { tag in
            // The writer owns the File Meta Information and drops the group lengths.
            if tag >> 16 == 0x0002 || tag & 0xFFFF == 0 { return false }
            if ignoresDirectoryOffsets, Self.directoryOffsetTags.contains(tag) { return false }
            guard let before = source[tag], let after = output[tag] else { return true }
            return !isSame(before, after, sourceCharacterSet: sourceCharacterSet, outputCharacterSet: outputCharacterSet)
        }
    }

    private func isSame(_ source: DicomDataElement, _ output: DicomDataElement,
                        sourceCharacterSet: DicomSpecificCharacterSet,
                        outputCharacterSet: DicomSpecificCharacterSet) -> Bool {
        if Self.isEmpty(source.value), Self.isEmpty(output.value) { return true }
        // Only one side may know the element as a sequence: a private one of an Implicit VR file is known by its
        // undefined length, which the writer does not keep, and a public one may be in a UN element.
        switch (source.value, output.value) {
        case (.sequence(let before), .sequence(let after)):
            return isSame(before, after, sourceCharacterSet, outputCharacterSet)
        case (.sequence(let before), .bytes(let value)):
            guard let after = try? DicomDataSetParser.sourceItems(inOpaqueValue: value, characterSet: outputCharacterSet) else { return false }
            return isSame(before, after, sourceCharacterSet, outputCharacterSet)
        case (.bytes(let value), .sequence(let after)):
            guard let before = try? DicomDataSetParser.sourceItems(inOpaqueValue: value, characterSet: sourceCharacterSet) else { return false }
            return isSame(before, after, sourceCharacterSet, outputCharacterSet)
        case (.sequence, _), (_, .sequence):
            return false
        case (.strings(let before), .strings(let after)):
            if let sourceBytes = source.verbatimText?.bytes, let outputBytes = output.verbatimText?.bytes,
               Self.withoutPadding(sourceBytes) == Self.withoutPadding(outputBytes) { return true }
            let expected = before.map(Self.withoutTrailingSpace), written = after.map(Self.withoutTrailingSpace)
            return expected == written || output.vr == .UI && expected.map { uidValueReplacements[$0] ?? $0 } == written
                || output.vr == .UT && expected.map { textValueReplacements[$0] ?? $0 } == written
        default:
            // Text on one side and opaque bytes on the other, or binary on both.
            guard let before = source.bytesValue ?? source.verbatimText?.bytes,
                  let after = output.bytesValue ?? output.verbatimText?.bytes else { return false }
            return Self.isSameBinary(before, after, vr: output.vr)
        }
    }

    private func isSame(_ source: [DicomSequenceItem], _ output: [DicomSequenceItem],
                        _ sourceCharacterSet: DicomSpecificCharacterSet,
                        _ outputCharacterSet: DicomSpecificCharacterSet) -> Bool {
        source.count == output.count && zip(source, output).allSatisfy {
            changedTags($0.dataSet, $1.dataSet, ignoring: [],
                        sourceCharacterSet: Self.characterSet(of: $0.dataSet, inheriting: sourceCharacterSet),
                        outputCharacterSet: Self.characterSet(of: $1.dataSet, inheriting: outputCharacterSet)).isEmpty
        }
    }

    private static func isSameBinary(_ source: Data, _ output: Data, vr: DicomVR) -> Bool {
        if source == output { return true }
        if !source.count.isMultiple(of: 2), output.count == source.count + 1 {
            return output.last == 0 && output.dropLast() == source
        }
        guard vr == .FL || vr == .OF, source.count == output.count, source.count.isMultiple(of: 4) else { return false }
        // A 32-bit float goes through a Double, which quiets a signaling NaN: it is not a number before and after.
        return zip(source.dicomValues(as: UInt32.self, littleEndian: true, Float.init(bitPattern:)),
                   output.dicomValues(as: UInt32.self, littleEndian: true, Float.init(bitPattern:)))
            .allSatisfy { $0.bitPattern == $1.bitPattern || $0.isNaN && $1.isNaN }
    }

    private static func characterSet(of dataSet: DicomDataSet,
                                     inheriting inherited: DicomSpecificCharacterSet) -> DicomSpecificCharacterSet {
        guard let declaration = dataSet[.specificCharacterSet] else { return inherited }
        return DicomSpecificCharacterSet(definedTerms: declaration.stringValues)
    }

    private static func isEmpty(_ value: DicomDataValue) -> Bool {
        switch value {
        case .empty: return true
        case .strings(let values): return values.allSatisfy { withoutTrailingSpace($0).isEmpty } && values.count < 2
        case .signedIntegers(let values): return values.isEmpty
        case .unsignedIntegers(let values): return values.isEmpty
        case .floats(let values): return values.isEmpty
        case .bytes(let bytes): return bytes.isEmpty
        case .sequence(let items): return items.isEmpty
        }
    }

    private static func withoutPadding(_ bytes: Data) -> Data {
        guard let end = bytes.lastIndex(where: { $0 != 0x20 && $0 != 0x00 }) else { return Data() }
        return bytes[...end]
    }

    private static func withoutTrailingSpace(_ text: String) -> String {
        guard let end = text.unicodeScalars.lastIndex(where: { $0 != "\0" && !$0.properties.isWhitespace }) else { return "" }
        return String(text.unicodeScalars[...end])
    }
}
