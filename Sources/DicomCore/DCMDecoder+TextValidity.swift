//
//  DCMDecoder+TextValidity.swift
//  DicomCore
//
//  Tells whether the text of a file is valid in a character set, before the file is written back in another one.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomData
import Foundation

public extension DCMDecoder {
    /// Whether the bytes of every text value are valid in `characterSet`, but for those of `excludedTags` at the root.
    /// A sequence item with a Specific Character Set of its own is read in that one.
    ///
    /// The characters ``dataSet`` gives do not tell: the bytes a set does not have are read as UTF-8 or Latin-1, and a
    /// file written back in another set would keep that guess in place of the text (IsiX issue #4452). A file with a
    /// part that cannot be read is not valid in any set.
    func textIsValid(in characterSet: DicomSpecificCharacterSet, except excludedTags: Set<Int> = []) throws -> Bool {
        let source: DicomDataSet
        do {
            source = try sourceValues()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return false
        }
        return Self.textIsValid(source, in: characterSet, except: excludedTags)
    }

    /// Those of `candidates` that the bytes of every text value are valid in, as ``textIsValid(in:except:)`` tells, with
    /// the file parsed once. Throws when a part of the file cannot be read: that tells nothing of any set.
    func characterSets(validForTextAmong candidates: [DicomSpecificCharacterSet]) throws -> [DicomSpecificCharacterSet] {
        let source = try sourceValues()
        if let tag = Self.unreadableSequence(in: source) { throw DicomPart10RewriteError.unreadableSequence(tag: tag) }
        return candidates.filter { Self.textIsValid(source, in: $0) }
    }

    private static func unreadableSequence(in dataSet: DicomDataSet) -> Int? {
        for element in dataSet.elements {
            switch element.value {
            case .sequence(let items):
                for item in items {
                    if let tag = unreadableSequence(in: item.dataSet) { return tag }
                }
            case .bytes where element.vr == .SQ: return element.tag
            default: continue
            }
        }
        return nil
    }

    private static func textIsValid(
        _ dataSet: DicomDataSet, in characterSet: DicomSpecificCharacterSet, except excludedTags: Set<Int> = []
    ) -> Bool {
        dataSet.elements.allSatisfy { element in
            if excludedTags.contains(element.tag) { return true }
            switch element.value {
            case .sequence(let items):
                return items.allSatisfy { item in
                    let declared = item.dataSet[.specificCharacterSet]?.stringValues
                    return textIsValid(item.dataSet, in: declared.map(DicomSpecificCharacterSet.init(definedTerms:)) ?? characterSet)
                }
            case .bytes where element.vr == .SQ:
                return false
            default:
                guard DicomVerbatimText.extendedTextVRs.contains(element.vr),
                      !DicomData.DicomPrivateDictionary.isCreatorTag(element.tag),
                      let bytes = element.verbatimText?.bytes else { return true }
                return (try? characterSet.decodeValidated(bytes, vr: element.vr)) != nil
            }
        }
    }
}
