//
//  DCMDecoder+PixelFrames.swift
//  DicomCore
//
//  Adds pixel frames support to DCMDecoder.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

extension DCMDecoder {
    public var pixelDataDescriptor: DicomPixelDataDescriptor? {
        synchronized {
            makePixelDataDescriptorUnsafe()
        }
    }

    public func getFrame(_ index: Int) -> DicomPixelFrame? {
        synchronized {
            guard let descriptor = makePixelDataDescriptorUnsafe(),
                  let byteRange = descriptor.byteRange(forFrame: index),
                  let data = descriptor.nativeFrameData(in: dicomData, frame: index) else {
                return nil
            }

            return DicomPixelFrame(
                index: index,
                byteRange: byteRange,
                data: data,
                descriptor: descriptor
            )
        }
    }

    public func getFrames(_ range: Range<Int>) -> [DicomPixelFrame]? {
        synchronized {
            guard let descriptor = makePixelDataDescriptorUnsafe(),
                  range.lowerBound >= 0,
                  range.lowerBound < range.upperBound,
                  range.upperBound <= descriptor.numberOfFrames else {
                return nil
            }
            return makeFramesUnsafe(descriptor: descriptor, range: range)
        }
    }

    public func getAllFrames() -> [DicomPixelFrame]? {
        synchronized {
            guard let descriptor = makePixelDataDescriptorUnsafe() else {
                return nil
            }
            return makeFramesUnsafe(descriptor: descriptor, range: 0..<descriptor.numberOfFrames)
        }
    }

    func makePixelDataDescriptorUnsafe() -> DicomPixelDataDescriptor? {
        makePixelDataDescriptorUnsafe(numberOfFrames: max(1, nImages))
    }

    /// The layout of the first `frames` native frames; nil when the file ends before they do.
    func makePixelDataDescriptorUnsafe(numberOfFrames frames: Int) -> DicomPixelDataDescriptor? {
        guard dicomFound,
              !compressedImage,
              offset >= 0 else {
            return nil
        }

        let rows = height
        let columns = width
        let bitsAllocated = bitDepth
        let bitsStored = intValue(for: DicomTag.bitsStored.rawValue) ?? bitsAllocated
        let highBit = DicomHighBit.effective(declared: intValue(for: DicomTag.highBit.rawValue), bitsStored: bitsStored)
        let planarConfiguration = intValue(for: DicomTag.planarConfiguration.rawValue)
        let photometric = photometricInterpretation.isEmpty ? "MONOCHROME2" : photometricInterpretation

        guard let descriptor = DicomPixelDataDescriptor(
            rows: rows,
            columns: columns,
            numberOfFrames: frames,
            bitsAllocated: bitsAllocated,
            bitsStored: bitsStored,
            highBit: highBit,
            pixelRepresentation: pixelRepresentation,
            samplesPerPixel: samplesPerPixel,
            planarConfiguration: planarConfiguration,
            photometricInterpretation: photometric,
            pixelDataOffset: offset,
            eightBitSamplesAreWordSwapped: bigEndianTransferSyntax && !littleEndian && bitDepth == 8 && pixelDataVR == .OW
        ) else {
            return nil
        }

        let endOffset = descriptor.pixelDataOffset.addingReportingOverflow(descriptor.totalPixelBytes)
        guard !endOffset.overflow,
              endOffset.partialValue <= dicomData.count else {
            return nil
        }

        return descriptor
    }

    private func makeFramesUnsafe(
        descriptor: DicomPixelDataDescriptor,
        range: Range<Int>
    ) -> [DicomPixelFrame]? {
        var frames: [DicomPixelFrame] = []
        frames.reserveCapacity(range.count)
        for index in range {
            guard let byteRange = descriptor.byteRange(forFrame: index),
                  let data = descriptor.nativeFrameData(in: dicomData, frame: index) else {
                return nil
            }
            frames.append(DicomPixelFrame(
                index: index,
                byteRange: byteRange,
                data: data,
                descriptor: descriptor
            ))
        }
        return frames
    }
}
