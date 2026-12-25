//
//  DicomSingleFramePart10Writer.swift
//  DicomCore
//
//  Internal single-frame codec input. Source UIDs are retained, so this is not a derived clinical
//  object.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Internal single-frame codec input. Source UIDs are retained, so this is not a derived clinical object.
enum DicomSingleFramePart10Writer {
    /// The `bitCount` bits of a frame that starts `shift` bits into `bytes`, moved to start at bit 0, with the bits
    /// of the last byte beyond the frame cleared: packed frames (1-bit samples, and 12-bit samples since issue
    /// #3362) follow one another without byte alignment, least significant bit first.
    static func alignedPackedBits(_ bytes: Data, shift: Int, bitCount: Int) throws -> Data {
        let count = bitCount / 8 + (bitCount % 8 == 0 ? 0 : 1)
        guard shift >= 0, shift < 8, bytes.count >= count else { throw DicomSourceFrameIndex.Failure.invalidLayout }
        var aligned = Data(count: count)
        for byte in 0..<count {
            let first = bytes[bytes.startIndex + byte] >> shift
            let next: UInt8 = shift > 0 && byte + 1 < bytes.count
                ? bytes[bytes.startIndex + byte + 1] << (8 - shift) : 0
            aligned[byte] = first | next
        }
        if bitCount % 8 != 0 {
            aligned[count - 1] &= UInt8((1 << (bitCount % 8)) - 1)
        }
        return aligned
    }

    /// Writes a Part 10 object holding `rawFrame` (one frame, or the `selectedFrames` of one Part 2 collection) under
    /// `transferSyntax`, with frame count, offset tables and per-frame groups rewritten to match. `forDecodingOnly`
    /// leaves out what no frame is decoded or described with (`DicomDataSet.reducedForDecoding`).
    static func data(
        dataSet sourceDataSet: DicomDataSet, transferSyntax: DicomTransferSyntax,
        frameCount: Int, frame: Int, rawFrame: Data,
        nativeLayout: DicomPixelDataDescriptor?, packedBitOffset: Int, pixelDataTag: Int?,
        wordSwapLeadingBytes: Int = 0, frames selectedFrames: Range<Int>? = nil, forDecodingOnly: Bool = false
    ) throws -> Data {
        guard frame >= 0, frame < frameCount else { throw DicomSourceFrameIndex.Failure.invalidLayout }
        // One frame, or (issue #3256) the frames of one JPEG 2000 Part 2 component collection whose codestream
        // `rawFrame` is.
        let frames = selectedFrames ?? frame..<(frame + 1)
        guard frames.contains(frame), frames.upperBound <= frameCount, nativeLayout == nil || frames.count == 1 else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        guard let nativeLayout else {
            return try DicomSingleFrameCodecHeader(
                dataSet: sourceDataSet, transferSyntax: transferSyntax, frameCount: frameCount,
                framesPerObject: frames.count, forDecodingOnly: forDecodingOnly
            ).part10Data(frames: frames, rawFrame: rawFrame)
        }
        var dataSet = withoutPixels(forDecodingOnly ? sourceDataSet.reducedForDecoding() : sourceDataSet, frameCount: 1)
        if let perFrame = dataSet[.perFrameFunctionalGroupsSequence], case .sequence(let items) = perFrame.value {
            guard items.count == frameCount else { throw DicomSourceFrameIndex.Failure.invalidLayout }
            let item = forDecodingOnly ? DicomSequenceItem(dataSet: items[frame].dataSet.reducedForDecoding()) : items[frame]
            dataSet.set(.init(tag: perFrame.tag, vr: .SQ, value: .sequence([item])))
        }
        var bytes = rawFrame
        if nativeLayout.eightBitSamplesAreWordSwapped {
            // `rawFrame` holds the whole 16-bit words covering the frame (PS3.5 §7.6.1.1.1). Swapping each
            // word back yields the samples in raster order; the frame itself starts `wordSwapLeadingBytes`
            // into them. A word missing its second byte (truncated source) contributes a zero sample.
            guard wordSwapLeadingBytes >= 0, wordSwapLeadingBytes <= 1 else { throw DicomSourceFrameIndex.Failure.invalidLayout }
            var restored = Data(count: bytes.count + bytes.count % 2)
            for pair in stride(from: 0, to: restored.count, by: 2) {
                restored[pair] = pair + 1 < bytes.count ? bytes[bytes.startIndex + pair + 1] : 0
                restored[pair + 1] = bytes[bytes.startIndex + pair]
            }
            let start = restored.startIndex + wordSwapLeadingBytes
            let end = start + nativeLayout.bytesPerFrame
            guard end <= restored.endIndex else { throw DicomSourceFrameIndex.Failure.invalidLayout }
            bytes = restored.subdata(in: start..<end)
        }
        if nativeLayout.bitsAllocated == 1 {
            bytes = try alignedPackedBits(bytes, shift: packedBitOffset, bitCount: nativeLayout.bitsPerFrame)
        }
        let tag = pixelDataTag ?? DicomTag.pixelData.rawValue
        let vr: DicomVR = tag == 0x7FE00008 ? .OF : (tag == 0x7FE00009 ? .OD : (nativeLayout.bitsAllocated <= 8 ? .OB : .OW))
        dataSet.set(.init(tag: tag, vr: vr, value: .bytes(bytes)))
        return try encodable(dataSet) {
            try DicomDataSetWriter.part10Data(from: $0, options: .init(transferSyntax: transferSyntax))
        }
    }

    /// `source` without its pixels and their offset tables, declaring `frameCount` frames.
    static func withoutPixels(_ source: DicomDataSet, frameCount: Int) -> DicomDataSet {
        var dataSet = source
        dataSet.remove(.pixelData)
        dataSet.remove(0x7FE00008)
        dataSet.remove(0x7FE00009)
        dataSet.set(.init(tag: DicomTag.numberOfFrames.rawValue, vr: .IS, value: .strings(["\(frameCount)"])))
        dataSet.remove(.extendedOffsetTable)
        dataSet.remove(.extendedOffsetTableLengths)
        dataSet.remove(0x7FE00003) // Encapsulated Pixel Data Value Total Length no longer describes this frame.
        return dataSet
    }

    /// Stands in for a missing or malformed SOP Instance UID: this file is a codec input that never leaves memory.
    static let placeholderUID = "2.25.0"

    /// Top-level elements the pixels or their measures are read with. One that the header cannot carry refuses the
    /// frame: without it the frame would be shown and measured with a default value (issue #4417).
    private static let pixelMeaningTags: Set<Int> = [
        DicomTag.perFrameFunctionalGroupsSequence.rawValue, DicomTag.sharedFunctionalGroupsSequence.rawValue,
        0x0028_1052, 0x0028_1053, 0x0028_1054, 0x0028_3000, // Rescale Intercept, Slope and Type, Modality LUT
        0x0028_0030, 0x0018_1164, 0x0018_2010, 0x0018_1114, 0x0028_0034, // Spacings, magnification, aspect ratio
        0x0028_0120, 0x0028_0121, 0x0028_3010, // Pixel Padding Value and Range Limit, VOI LUT
        0x0028_1101, 0x0028_1102, 0x0028_1103, 0x0028_1201, 0x0028_1202, 0x0028_1203, // Palette Color tables
        0x0028_1221, 0x0028_1222, 0x0028_1223
    ]

    /// Runs `write` on the dataset as read. A value the writer refuses that has nothing to do with the pixels (an
    /// empty UID, text outside the default repertoire in a CS) must not stop the
    /// frame from decoding (issue #2850): the write is retried without the top-level elements that do not encode
    /// under the dataset's Specific Character Set (issue #3043: text valid alone can fail in that context; an
    /// unsupported declaration is dropped first, issue #3097), and with
    /// a placeholder SOP Instance UID. One of `pixelMeaningTags` that does not encode refuses the frame.
    static func encodable<Result>(
        _ dataSet: DicomDataSet, _ write: (DicomDataSet) throws -> Result
    ) throws -> Result {
        do {
            return try write(dataSet)
        } catch let failure as DicomDataSetWriterError {
            var reduced = DicomDataSet()
            // Issue #3097: under a declaration no defined term names (`ISO_2022_IR_6`), no SH/LO/PN/LT/ST/UC/UT
            // encodes. The codec input drops it, so the ASCII text (the Rescale Type among it) keeps its value under
            // the default repertoire, as GDCM reads it; text outside ASCII is still left out.
            let declared = dataSet.element(for: .specificCharacterSet)
            let supported = declared.map {
                (try? DicomSpecificCharacterSet(definedTerms: $0.stringValues).validateDeclaration()) != nil
            } ?? false
            let characterSet = supported ? declared : nil
            let inContext = { (element: DicomDataElement) in
                DicomDataSet(elements: [characterSet, element].compactMap { $0 })
            }
            for element in dataSet.elements {
                if element.tag == DicomTag.specificCharacterSet.rawValue, !supported { continue }
                if element.tag == DicomTag.sopInstanceUID.rawValue {
                    let valid = (try? DicomDataSetWriter.dataSetData(from: inContext(element))) != nil
                        && element.stringValue?.isEmpty == false
                    reduced.set(valid ? element : .init(tag: element.tag, vr: .UI, value: .strings([placeholderUID])))
                    continue
                }
                guard (try? DicomDataSetWriter.dataSetData(from: inContext(element))) != nil else {
                    if pixelMeaningTags.contains(element.tag) { throw failure }
                    continue
                }
                reduced.set(element)
            }
            if reduced[.sopInstanceUID] == nil {
                reduced.set(.init(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([placeholderUID])))
            }
            return try write(reduced)
        }
    }
}
