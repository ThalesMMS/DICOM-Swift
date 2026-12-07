//
//  DicomDataSet+ByteOrder.swift
//  DicomData
//
//  Swaps the byte order of binary values a data set carries as raw bytes, for conversions between
//  Explicit VR Big Endian and the little-endian forms (transcoding, DICOM JSON, Native DICOM Model).
//
//  Thales Matheus Mendonça Santos — November 2026
//

import Foundation

extension DicomDataSet {
    /// Binary values other than Pixel Data that the data set carries as raw bytes keep the source byte order, so
    /// between Big and Little Endian each value is swapped by its VR's unit, inside sequences too (PS3.5 7.3,
    /// issue #3012). Values decoded to numbers are written in the destination order already.
    package func swappingWordValueByteOrder() -> DicomDataSet {
        DicomDataSet(elements: elements.map { element in
            switch element.value {
            case .bytes(let bytes) where element.tag != DicomTag.pixelData.rawValue:
                guard let width = Self.wordWidth[element.vr] else { return element }
                return DicomDataElement(tag: element.tag, vr: element.vr,
                                        value: .bytes(Self.swappingByteOrder(of: bytes, width: width)), name: element.name)
            case .sequence(let items):
                return DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(items.map {
                    DicomSequenceItem(dataSet: $0.dataSet.swappingWordValueByteOrder())
                }), name: element.name)
            default:
                return element
            }
        })
    }

    /// A data set read from Explicit VR Big Endian with its raw binary values in little-endian order, as the
    /// transcoder writes them: InlineBinary of DICOM JSON and of the Native DICOM Model is little endian
    /// (issue #3349). Native Pixel Data is swapped by its Bits Allocated; any other syntax returns `self`.
    package func littleEndianBinaryValues(from transferSyntax: DicomTransferSyntax?) -> DicomDataSet {
        guard transferSyntax == .explicitVRBigEndian else { return self }
        var result = swappingWordValueByteOrder()
        if let width = int(for: .bitsAllocated).map({ $0 / 8 }), width > 1,
           let element = result[DicomTag.pixelData], case .bytes(let bytes) = element.value {
            result.set(DicomDataElement(tag: element.tag, vr: element.vr,
                                        value: .bytes(Self.swappingByteOrder(of: bytes, width: width)), name: element.name))
        }
        return result
    }

    /// The way back (issue #3362): a data set decoded from DICOM JSON or the Native DICOM Model has InlineBinary
    /// in little-endian order. When the document declares Explicit VR Big Endian, its raw binary values are put in
    /// that order, as a data set read from such a file carries them; any other syntax returns `self`.
    package func sourceOrderBinaryValues(for transferSyntax: DicomTransferSyntax?) -> DicomDataSet {
        littleEndianBinaryValues(from: transferSyntax)
    }

    private static let wordWidth: [DicomVR: Int] = [.OW: 2, .OL: 4, .OF: 4, .OD: 8, .OV: 8]

    /// Each `width`-byte value of `bytes` with its bytes reversed; a trailing
    /// partial value is left as it is.
    package static func swappingByteOrder(of bytes: Data, width: Int) -> Data {
        guard width > 1 else { return bytes }
        var swapped = Data(bytes)
        swapped.withUnsafeMutableBytes { raw in
            var index = 0
            while index + width <= raw.count {
                var low = index, high = index + width - 1
                while low < high { raw.swapAt(low, high); low += 1; high -= 1 }
                index += width
            }
        }
        return swapped
    }
}
