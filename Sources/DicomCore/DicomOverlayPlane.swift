//
//  DicomOverlayPlane.swift
//  DicomCore
//
//  Parses the repeating 60xx Overlay Plane groups, including legacy native overlays embedded in
//  unused Pixel Data bits. A plane without a usable Overlay Origin is taken at 1\1 and Overlay Data
//  shorter than the plane is completed with zeros, each listed in the plane's repairs (issue #3404),
//  as DcmSwift's DICOMOverlayPlane does (MIT License, Copyright (c) 2019-2026 OPALE,
//  https://www.opale.fr).
//
//  Thales Matheus Mendonça Santos — July 2026
//

import Foundation

public struct DicomOverlayPlane: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case graphics
        case regionOfInterest
        case other(String)
    }

    public enum Source: Equatable, Sendable {
        case overlayData
        case embeddedPixelData(bitPosition: Int)
    }

    /// What the reader assumed to show a plane its file declares incompletely (issue #3404).
    public enum Repair: Equatable, Sendable {
        /// Overlay Origin (60xx,0050) is missing or does not hold two numbers: taken as 1\1.
        case assumedOrigin
        /// Overlay Data (60xx,3000) holds fewer bits than the plane's rows × columns × frames: the missing bits
        /// are read as zero.
        case paddedOverlayData(expectedBits: Int, bits: Int)
    }

    public let group: Int
    public let rows: Int
    public let columns: Int
    /// Zero-based image row where the overlay begins. DICOM encodes this as a
    /// one-based value and permits zero or negative origins.
    public let originRow: Int
    /// Zero-based image column where the overlay begins.
    public let originColumn: Int
    public let kind: Kind
    public let source: Source
    /// One byte per overlay pixel in row-major order, normalized to 0 or 1.
    public let mask: Data
    /// What was assumed to read the plane; empty for a plane read as declared.
    public let repairs: [Repair]

    public init(
        group: Int,
        rows: Int,
        columns: Int,
        originRow: Int,
        originColumn: Int,
        kind: Kind,
        source: Source,
        mask: Data,
        repairs: [Repair] = []
    ) {
        self.group = group
        self.rows = rows
        self.columns = columns
        self.originRow = originRow
        self.originColumn = originColumn
        self.kind = kind
        self.source = source
        self.mask = mask
        self.repairs = repairs
    }
}

public extension DCMDecoder {
    /// Returns the Overlay Planes that apply to a zero-based image frame.
    ///
    /// Current DICOM Overlay Data is decoded without loading Pixel Data.
    /// Retired embedded overlays are supported for native, single-sample
    /// Pixel Data so older CAD and annotation objects remain visible.
    func overlayPlanes(forFrame frameIndex: Int = 0) -> [DicomOverlayPlane] {
        guard frameIndex >= 0 else { return [] }
        return overlayPlanes(forFrame: frameIndex, in: dataSet)
    }

    /// The same planes from ``dataSet`` as the caller already read it: the property parses the file's elements at every
    /// access, the functional groups of all the frames included.
    func overlayPlanes(forFrame frameIndex: Int, in dataSet: DicomDataSet) -> [DicomOverlayPlane] {
        guard frameIndex >= 0 else { return [] }
        let isLittleEndian = synchronized { littleEndian }
        let needsEmbeddedFrame = stride(from: 0x6000, through: 0x601E, by: 2).contains { group in
            dataSet.element(for: Self.overlayTag(group: group, element: 0x0010)) != nil &&
                dataSet.element(for: Self.overlayTag(group: group, element: 0x3000)) == nil
        }
        let embeddedFrame = needsEmbeddedFrame && !compressedImage ? getFrame(frameIndex) : nil

        return stride(from: 0x6000, through: 0x601E, by: 2).compactMap { group in
            Self.overlayPlane(
                group: group,
                frameIndex: frameIndex,
                dataSet: dataSet,
                embeddedFrame: embeddedFrame,
                littleEndian: isLittleEndian
            )
        }
    }
}

extension DCMDecoder {
    /// `dataSet`, read from this file, with each overlay that is in spare bits of Pixel Data as Overlay Data
    /// (60xx,3000) in little-endian order. The codecs keep only the stored bits of a sample, and a reader does not look
    /// for an overlay in the frames of a compressed file (issue #3849). A group with its own Overlay Data, or that
    /// names no bit of the samples, stays as it is, and so does one that names a bit a lossless JPEG codestream was coded
    /// without; an overlay that cannot be read out throws, as does any in the frames of a codec that gives samples and
    /// not words.
    func extractingEmbeddedOverlays(in dataSet: DicomDataSet) throws -> DicomDataSet {
        guard dataSet.contains(.pixelData) else { return dataSet }
        let isLittleEndian = synchronized { littleEndian }
        var encapsulatedFrames: DicomEncapsulatedPixelFrameReader?
        var result = dataSet
        for group in stride(from: 0x6000, through: 0x601E, by: 2) {
            let framesTag = Self.overlayTag(group: group, element: 0x0015)
            let imageFrameOriginTag = Self.overlayTag(group: group, element: 0x0051)
            let bitsAllocatedTag = Self.overlayTag(group: group, element: 0x0100)
            let bitPositionTag = Self.overlayTag(group: group, element: 0x0102)
            let dataTag = Self.overlayTag(group: group, element: 0x3000)
            guard let rows = dataSet.int(for: Self.overlayTag(group: group, element: 0x0010)), rows > 0,
                  let columns = dataSet.int(for: Self.overlayTag(group: group, element: 0x0011)), columns > 0,
                  !dataSet.contains(dataTag),
                  let bitPosition = dataSet.int(for: bitPositionTag), bitPosition < bitDepth,
                  bitPosition > 0 || (dataSet.int(for: bitsAllocatedTag) ?? 1) > 1 else { continue }
            let unreadable = DicomTranscoder.TranscodeError.unreadableOverlay(group: group)
            guard let descriptor = compressedImage ? decodedFrameDescriptor : pixelDataDescriptor else { throw unreadable }
            if compressedImage, encapsulatedFrames == nil { encapsulatedFrames = try makeEncapsulatedPixelFrameReader() }
            if let encapsulatedFrames, DicomJPEGSwiftBackend.losslessTransferSyntaxes.contains(transferSyntaxUID),
               !losslessJPEGFrames(in: encapsulatedFrames, haveSpareBit: bitPosition, descriptor: descriptor) { continue }
            guard rows <= descriptor.rows, columns <= descriptor.columns else { throw unreadable }

            // The image frames that have the overlay: all of them, or those the Multi-frame Overlay attributes give.
            let declaredFrames = dataSet.int(for: framesTag)
            let imageFrameOrigin = dataSet.int(for: imageFrameOriginTag) ?? 1
            var frames = 0..<descriptor.numberOfFrames
            if let declaredFrames {
                let start = imageFrameOrigin - 1
                let end = min(frames.upperBound, start + min(max(declaredFrames, 0), frames.upperBound + 1))
                guard max(start, 0) < end else { throw unreadable }
                frames = max(start, 0)..<end
            }

            let bitCount = rows * columns * frames.count
            var bytes = [UInt8](repeating: 0, count: (bitCount + 15) / 16 * 2)
            var bit = 0
            for frame in frames {
                try Task.checkCancellation()
                let words: DicomPixelFrame?
                if let encapsulatedFrames {
                    words = try? frameOfWords(at: frame, in: encapsulatedFrames, descriptor: descriptor)
                } else {
                    words = getFrame(frame)
                }
                guard let plane = Self.overlayPlane(group: group, frameIndex: frame, dataSet: dataSet,
                                                    embeddedFrame: words, littleEndian: isLittleEndian) else { throw unreadable }
                for value in plane.mask {
                    if value != 0 { bytes[bit / 8] |= 1 << UInt8(bit % 8) }
                    bit += 1
                }
            }
            result.set(DicomDataElement(tag: bitsAllocatedTag, vr: .US, value: .unsignedIntegers([1])))
            result.set(DicomDataElement(tag: bitPositionTag, vr: .US, value: .unsignedIntegers([0])))
            result.set(DicomDataElement(tag: dataTag, vr: .OW, value: .bytes(Data(bytes))))
            // Without them a plane of one frame lies on every image frame.
            if declaredFrames != nil || frames.count > 1, declaredFrames != frames.count {
                result.set(DicomDataElement(tag: framesTag, vr: .IS, value: .strings([String(frames.count)])))
            }
            if declaredFrames != nil || frames.count > 1, imageFrameOrigin != frames.lowerBound + 1 {
                result.set(DicomDataElement(tag: imageFrameOriginTag, vr: .US,
                                            value: .unsignedIntegers([UInt(frames.lowerBound + 1)])))
            }
        }
        return result
    }
}

private extension DCMDecoder {
    /// The layout of the native frames that the encapsulated ones of this file decode to.
    var decodedFrameDescriptor: DicomPixelDataDescriptor? {
        let bitsStored = intValue(for: .bitsStored) ?? bitDepth
        return DicomPixelDataDescriptor(
            rows: height, columns: width, numberOfFrames: storableFrameCount, bitsAllocated: bitDepth, bitsStored: bitsStored,
            highBit: intValue(for: .highBit) ?? max(0, bitsStored - 1), pixelRepresentation: pixelRepresentationTagValue,
            samplesPerPixel: samplesPerPixel, planarConfiguration: nil, photometricInterpretation: photometricInterpretation,
            pixelDataOffset: 0)
    }

    /// Whether a lossless JPEG frame was coded with more than Bits Stored, and with the bit at `position`: only then has it
    /// the words of the image and not its samples. A frame whose header cannot be read counts as having the bit.
    func losslessJPEGFrames(in reader: DicomEncapsulatedPixelFrameReader, haveSpareBit position: Int,
                            descriptor: DicomPixelDataDescriptor) -> Bool {
        (0..<descriptor.numberOfFrames).contains { index in
            guard let frame = try? reader.frameData(at: index),
                  let precision = try? DicomJPEGFrameInspector.inspect(frame, maximumEncodedBytes: Int.max).precision else { return true }
            return precision > descriptor.bitsStored && precision > position
        }
    }

    /// The little-endian words of a single-sample RLE or lossless JPEG frame, or of a fragment with native frame bytes,
    /// with the bits outside Bits Stored; nil for the frame of another codec.
    func frameOfWords(at index: Int, in reader: DicomEncapsulatedPixelFrameReader,
                      descriptor: DicomPixelDataDescriptor) throws -> DicomPixelFrame? {
        let data: Data
        if let syntax = DicomTransferSyntax(uid: transferSyntaxUID), DicomNativeFrameFragmentCodec.handles(syntax) {
            data = try DicomTranscoder.inflateNativeFrame(reader, frameIndex: index, expectedByteCount: descriptor.bytesPerFrame, syntax: syntax)
        } else if transferSyntaxUID == DicomTransferSyntax.rleLossless.rawValue, descriptor.samplesPerPixel == 1 {
            // The first segment has the most significant byte of each word.
            let segments = try DicomRLECodec.decodeSegments(
                reader.frameData(at: index), width: descriptor.columns, height: descriptor.rows,
                limits: .init(maximumDecodedBytes: descriptor.bytesPerFrame), allowNonzeroPadding: true, allowShortSegments: true)
            let pixels = descriptor.rows * descriptor.columns
            guard segments.count == descriptor.bytesPerSample, segments.allSatisfy({ $0.count == pixels }) else { return nil }
            var bytes = [UInt8](repeating: 0, count: descriptor.bytesPerFrame)
            for (position, segment) in segments.reversed().enumerated() {
                for pixel in 0..<pixels { bytes[pixel * segments.count + position] = segment[pixel] }
            }
            data = Data(bytes)
        } else if DicomJPEGSwiftBackend.losslessTransferSyntaxes.contains(transferSyntaxUID), descriptor.samplesPerPixel == 1 {
            let result = try JPEGLosslessDecoder().decode(data: reader.frameData(at: index))
            guard result.width == descriptor.columns, result.height == descriptor.rows, result.componentCount == 1 else { return nil }
            var bytes = [UInt8]()
            bytes.reserveCapacity(descriptor.bytesPerFrame)
            for word in result.pixels {
                for position in 0..<descriptor.bytesPerSample { bytes.append(UInt8(truncatingIfNeeded: word >> (8 * position))) }
            }
            guard bytes.count == descriptor.bytesPerFrame else { return nil }
            data = Data(bytes)
        } else {
            return nil
        }
        return DicomPixelFrame(index: index, byteRange: 0..<data.count, data: data, descriptor: descriptor)
    }

    static func overlayPlane(
        group: Int,
        frameIndex: Int,
        dataSet: DicomDataSet,
        embeddedFrame: DicomPixelFrame?,
        littleEndian: Bool
    ) -> DicomOverlayPlane? {
        let rowsTag = overlayTag(group: group, element: 0x0010)
        let columnsTag = overlayTag(group: group, element: 0x0011)
        let framesTag = overlayTag(group: group, element: 0x0015)
        let typeTag = overlayTag(group: group, element: 0x0040)
        let originTag = overlayTag(group: group, element: 0x0050)
        let imageFrameOriginTag = overlayTag(group: group, element: 0x0051)
        let bitsAllocatedTag = overlayTag(group: group, element: 0x0100)
        let bitPositionTag = overlayTag(group: group, element: 0x0102)
        let dataTag = overlayTag(group: group, element: 0x3000)

        guard let rows = dataSet.int(for: rowsTag), rows > 0,
              let columns = dataSet.int(for: columnsTag), columns > 0,
              let bitsAllocated = dataSet.int(for: bitsAllocatedTag), bitsAllocated > 0,
              let bitPosition = dataSet.int(for: bitPositionTag), bitPosition >= 0 else {
            return nil
        }
        var repairs: [DicomOverlayPlane.Repair] = []
        var origin = dataSet.ints(for: originTag)
        if origin.count < 2 {
            origin = [1, 1]
            repairs.append(.assumedOrigin)
        }
        let kind = overlayKind(dataSet.string(for: typeTag))
        let numberOfFrames = dataSet.int(for: framesTag)
        let imageFrameOrigin = dataSet.int(for: imageFrameOriginTag)

        if let element = dataSet.element(for: dataTag),
           let bytes = element.bytesValue {
            // Short Overlay Data is completed with zeros, for a plane no larger than the image it lies on.
            let framePixels = rows.multipliedReportingOverflow(by: columns)
            let (expectedBits, overflow) = framePixels.partialValue
                .multipliedReportingOverflow(by: max(numberOfFrames ?? 1, 1))
            guard !framePixels.overflow, !overflow else { return nil }
            if bytes.count * 8 < expectedBits {
                guard !bytes.isEmpty,
                      rows <= dataSet.int(for: .rows) ?? 0,
                      columns <= dataSet.int(for: .columns) ?? 0 else { return nil }
                repairs.append(.paddedOverlayData(expectedBits: expectedBits, bits: bytes.count * 8))
            }
            guard bitsAllocated == 1, bitPosition == 0,
                  let mask = standaloneMask(
                      bytes: bytes,
                      vr: element.vr,
                      rows: rows,
                      columns: columns,
                      frameIndex: frameIndex,
                      numberOfFrames: numberOfFrames,
                      imageFrameOrigin: imageFrameOrigin,
                      littleEndian: littleEndian
                  ) else {
                return nil
            }
            return DicomOverlayPlane(
                group: group,
                rows: rows,
                columns: columns,
                originRow: origin[0] - 1,
                originColumn: origin[1] - 1,
                kind: kind,
                source: .overlayData,
                mask: mask,
                repairs: repairs
            )
        }

        guard overlayFrameIndex(
            frameIndex: frameIndex,
            numberOfFrames: numberOfFrames,
            imageFrameOrigin: imageFrameOrigin
        ) != nil,
              let embeddedFrame,
              embeddedFrame.descriptor.samplesPerPixel == 1,
              bitsAllocated == embeddedFrame.descriptor.bitsAllocated,
              bitPosition < bitsAllocated,
              let mask = embeddedMask(
                  frame: embeddedFrame,
                  rows: rows,
                  columns: columns,
                  originRow: origin[0] - 1,
                  originColumn: origin[1] - 1,
                  bitPosition: bitPosition,
                  littleEndian: littleEndian
              ) else {
            return nil
        }
        return DicomOverlayPlane(
            group: group,
            rows: rows,
            columns: columns,
            originRow: origin[0] - 1,
            originColumn: origin[1] - 1,
            kind: kind,
            source: .embeddedPixelData(bitPosition: bitPosition),
            mask: mask,
            repairs: repairs
        )
    }

    static func standaloneMask(
        bytes: Data,
        vr: DicomVR,
        rows: Int,
        columns: Int,
        frameIndex: Int,
        numberOfFrames: Int?,
        imageFrameOrigin: Int?,
        littleEndian: Bool
    ) -> Data? {
        let pixelsPerFrameResult = rows.multipliedReportingOverflow(by: columns)
        guard !pixelsPerFrameResult.overflow else { return nil }
        let pixelsPerFrame = pixelsPerFrameResult.partialValue

        guard let overlayFrameIndex = overlayFrameIndex(
            frameIndex: frameIndex,
            numberOfFrames: numberOfFrames,
            imageFrameOrigin: imageFrameOrigin
        ) else { return nil }

        let startBitResult = pixelsPerFrame.multipliedReportingOverflow(by: overlayFrameIndex)
        guard !startBitResult.overflow else { return nil }
        let startBit = startBitResult.partialValue
        let endBitResult = startBit.addingReportingOverflow(pixelsPerFrame)
        guard !endBitResult.overflow else { return nil }

        var mask = Data(count: pixelsPerFrame)
        mask.withUnsafeMutableBytes { destination in
            guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress else { return }
            for index in 0..<pixelsPerFrame {
                let bitIndex = startBit + index
                let logicalByteIndex = bitIndex / 8
                let byteIndex: Int
                if vr == .OW, !littleEndian {
                    let swapped = logicalByteIndex.isMultiple(of: 2)
                        ? logicalByteIndex + 1
                        : logicalByteIndex - 1
                    byteIndex = swapped < bytes.count ? swapped : logicalByteIndex
                } else {
                    byteIndex = logicalByteIndex
                }
                guard byteIndex < bytes.count else { continue }
                destinationBase[index] = (bytes[byteIndex] >> UInt8(bitIndex % 8)) & 1
            }
        }
        return mask
    }

    static func overlayFrameIndex(
        frameIndex: Int,
        numberOfFrames: Int?,
        imageFrameOrigin: Int?
    ) -> Int? {
        guard let numberOfFrames else {
            // A single-frame overlay without the Multi-frame Overlay attributes
            // applies to every frame in the image.
            return 0
        }
        guard numberOfFrames > 0 else { return nil }
        let overlayFrameIndex = frameIndex - ((imageFrameOrigin ?? 1) - 1)
        guard overlayFrameIndex >= 0, overlayFrameIndex < numberOfFrames else { return nil }
        return overlayFrameIndex
    }

    static func embeddedMask(
        frame: DicomPixelFrame,
        rows: Int,
        columns: Int,
        originRow: Int,
        originColumn: Int,
        bitPosition: Int,
        littleEndian: Bool
    ) -> Data? {
        let descriptor = frame.descriptor
        guard [1, 2, 4].contains(descriptor.bytesPerSample) else { return nil }
        let pixelCountResult = rows.multipliedReportingOverflow(by: columns)
        guard !pixelCountResult.overflow else { return nil }

        var mask = Data(count: pixelCountResult.partialValue)
        frame.data.withUnsafeBytes { source in
            mask.withUnsafeMutableBytes { destination in
                guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                      let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress else { return }
                for overlayRow in 0..<rows {
                    let imageRow = originRow + overlayRow
                    guard imageRow >= 0, imageRow < descriptor.rows else { continue }
                    for overlayColumn in 0..<columns {
                        let imageColumn = originColumn + overlayColumn
                        guard imageColumn >= 0, imageColumn < descriptor.columns else { continue }
                        let pixelIndex = imageRow * descriptor.columns + imageColumn
                        let byteOffset = pixelIndex * descriptor.bytesPerSample
                        var sample: UInt32 = 0
                        for byteIndex in 0..<descriptor.bytesPerSample {
                            let shift = littleEndian
                                ? byteIndex * 8
                                : (descriptor.bytesPerSample - byteIndex - 1) * 8
                            sample |= UInt32(sourceBase[byteOffset + byteIndex]) << UInt32(shift)
                        }
                        let destinationIndex = overlayRow * columns + overlayColumn
                        destinationBase[destinationIndex] = UInt8((sample >> UInt32(bitPosition)) & 1)
                    }
                }
            }
        }
        return mask
    }

    static func overlayTag(group: Int, element: Int) -> Int {
        (group << 16) | element
    }

    static func overlayKind(_ value: String?) -> DicomOverlayPlane.Kind {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "G":
            return .graphics
        case "R":
            return .regionOfInterest
        case let value?:
            return .other(value)
        case nil:
            return .other("")
        }
    }
}
