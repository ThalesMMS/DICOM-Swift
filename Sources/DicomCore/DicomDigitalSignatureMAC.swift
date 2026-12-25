//
//  DicomDigitalSignatureMAC.swift
//  DicomCore
//
//  The byte stream a Digital Signature's MAC is calculated over (PS3.3 C.12.1.1.3.1.2), issue #3412.
//
//  Ported from DcmSwift's DICOMSignatureStream (MIT License, Copyright (c) 2019-2026 OPALE).
//

import Foundation

/// The byte stream of a MAC calculation in Explicit VR Little Endian: the signed Data Elements in tag order, then
/// the attributes of the Digital Signatures Sequence Item that are signed with them.
enum DicomDigitalSignatureMAC {
    static let macParametersSequence = 0x4FFE0001
    static let digitalSignaturesSequence = 0xFFFAFFFA
    /// Certificate of Signer, Signature, Certified Timestamp Type and Certified Timestamp are not signed.
    private static let unsignedSignatureAttributes: Set<Int> = [0x04000115, 0x04000120, 0x04000305, 0x04000310]
    private static let itemTag = Data([0xFE, 0xFF, 0x00, 0xE0])
    private static let sequenceDelimiterTag = Data([0xFE, 0xFF, 0xDD, 0xE0])

    struct Unencodable: Error { let reason: DicomDigitalSignatureUnverifiableReason }

    /// Root Pixel Data, which the data set does not hold: its value bytes as encoded, with its VR.
    struct PixelData {
        let vr: DicomVR
        let isEncapsulated: Bool
        /// The native value, or the encapsulated item stream through the Sequence Delimitation Item.
        let value: Data
    }

    /// Whether a Data Element may be signed (C.12.1.1.3.1.1).
    static func isSignable(_ element: DicomDataElement) -> Bool {
        let group = element.tag >> 16
        if element.tag & 0xFFFF == 0 || element.tag == 0x00080001 || group < 0x0008 || group == 0xFFFA { return false }
        if [macParametersSequence, 0xFFFCFFFC, 0xFFFEE00D].contains(element.tag) || element.vr == .UN { return false }
        if case .sequence(let items) = element.value {
            return items.allSatisfy { $0.dataSet.elements.allSatisfy { !containsUN($0) } }
        }
        return true
    }

    private static func containsUN(_ element: DicomDataElement) -> Bool {
        if element.vr == .UN { return true }
        guard case .sequence(let items) = element.value else { return false }
        return items.contains { $0.dataSet.elements.contains(where: containsUN) }
    }

    /// - Parameters:
    ///   - tags: The Data Elements Signed.
    ///   - dataSet: The data set, or the Sequence Item, that holds the signature.
    ///   - pixelData: Its Pixel Data, when the data set left it out.
    ///   - signatureItem: The Digital Signatures Sequence Item.
    ///   - characterSet: The Specific Character Set inherited from the enclosing data set.
    static func bytes(signed tags: [Int], in dataSet: DicomDataSet, pixelData: PixelData?, signatureItem: DicomDataSet,
                      characterSet: DicomDataElement?) throws -> Data {
        let characterSet = dataSet.element(for: .specificCharacterSet) ?? characterSet
        var stream = Data()
        for tag in tags.sorted() {
            if tag == DicomTag.pixelData.rawValue, let pixelData {
                try append(pixelData, to: &stream)
            } else if let element = dataSet.element(for: tag) {
                try append(element, characterSet: characterSet, to: &stream)
            } else {
                throw Unencodable(reason: .signedElementMissing(tag: tag))
            }
        }
        for element in signatureItem.elements.sorted(by: { $0.tag < $1.tag }) where !unsignedSignatureAttributes.contains(element.tag) {
            try append(element, characterSet: characterSet, to: &stream)
        }
        return stream
    }

    private static func tagBytes(_ tag: Int) -> Data {
        Data([UInt8(tag >> 16 & 0xFF), UInt8(tag >> 24 & 0xFF), UInt8(tag & 0xFF), UInt8(tag >> 8 & 0xFF)])
    }

    private static func append(_ element: DicomDataElement, characterSet: DicomDataElement?, to stream: inout Data) throws {
        if case .sequence(let items) = element.value {
            // A sequence gives its tag, VR and reserved field, each Item its tag and signable elements, then a
            // Sequence Delimitation Item tag: no length takes part.
            stream.append(tagBytes(element.tag))
            stream.append(contentsOf: Array("SQ".utf8) + [0, 0])
            for item in items {
                stream.append(itemTag)
                let inherited = item.dataSet.element(for: .specificCharacterSet) ?? characterSet
                for child in item.dataSet.elements.sorted(by: { $0.tag < $1.tag }) where isSignable(child) {
                    try append(child, characterSet: inherited, to: &stream)
                }
            }
            stream.append(sequenceDelimiterTag)
            return
        }
        // The writer encodes text in the data set's character set, so the element is written after it.
        do {
            let own = element.tag == DicomTag.specificCharacterSet.rawValue
            let prefix = own ? Data() : try characterSet.map { try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: [$0])) } ?? Data()
            let elements = own ? [element] : [characterSet, element].compactMap { $0 }
            stream.append(try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: elements)).dropFirst(prefix.count))
        } catch {
            throw Unencodable(reason: .signedElementNotEncodable(tag: element.tag, detail: "\(error)"))
        }
    }

    private static func append(_ pixelData: PixelData, to stream: inout Data) throws {
        stream.append(tagBytes(DicomTag.pixelData.rawValue))
        stream.append(contentsOf: Array((pixelData.vr == .OW ? "OW" : "OB").utf8) + [0, 0])
        guard pixelData.isEncapsulated else {
            var length = UInt32(pixelData.value.count).littleEndian
            stream.append(Data(bytes: &length, count: 4))
            stream.append(pixelData.value)
            return
        }
        // Encapsulated: like a sequence, the fragments as Items without their lengths.
        let bytes = pixelData.value
        var offset = bytes.startIndex
        while offset + 8 <= bytes.endIndex {
            let tag = bytes[offset..<offset + 4]
            let length = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]) << 16 | Int(bytes[offset + 7]) << 24
            if tag.elementsEqual(sequenceDelimiterTag) {
                stream.append(sequenceDelimiterTag)
                return
            }
            guard tag.elementsEqual(itemTag), offset + 8 + length <= bytes.endIndex else { break }
            stream.append(itemTag)
            stream.append(bytes[(offset + 8)..<(offset + 8 + length)])
            offset += 8 + length
        }
        throw Unencodable(reason: .encapsulatedPixelDataNotFragments)
    }
}
