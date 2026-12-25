//
//  DicomSegmentationEncapsulatedFrames.swift
//  DicomSEG
//
//  Lossless SEG frames decoded to stored little-endian bytes, without display transforms.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import DicomData
import Foundation

/// Lossless SEG frames decoded to stored little-endian bytes, without display transforms.
///
/// RLE Lossless and Deflated Image Frame Compression are decoded here. A caller that links other lossless codecs
/// hands them in as `AdditionalCodec`.
package struct DicomSegmentationEncapsulatedFrames {
    /// Lossless codecs of the caller: their transfer syntaxes and the decoder of one frame's fragments to the stored
    /// little-endian bytes of that frame. `decode` throws a `DicomSegmentationDiagnostic` to name a refusal.
    package struct AdditionalCodec {
        package let transferSyntaxes: Set<DicomTransferSyntax>
        package let decode: (_ fragment: Data, _ transferSyntax: DicomTransferSyntax) throws -> Data

        package init(transferSyntaxes: Set<DicomTransferSyntax>,
                     decode: @escaping (_ fragment: Data, _ transferSyntax: DicomTransferSyntax) throws -> Data) {
            self.transferSyntaxes = transferSyntaxes
            self.decode = decode
        }
    }

    private let reader: DicomEncapsulatedPixelFrameReader
    private let additionalCodec: AdditionalCodec?
    private let transferSyntax: DicomTransferSyntax
    private let rows: Int
    private let columns: Int
    private let bitsAllocated: Int

    /// `reader` gives the frame reader over the object's encapsulated Pixel Data, or nil when the object has none.
    package init(transferSyntaxUID uid: String, rows: Int, columns: Int, bitsAllocated: Int,
                 additionalCodec: AdditionalCodec? = nil,
                 reader: () throws -> DicomEncapsulatedPixelFrameReader?) throws {
        guard let syntax = DicomTransferSyntax(uid: uid),
              [.rleLossless, .deflatedImageFrameCompression].contains(syntax)
                || additionalCodec?.transferSyntaxes.contains(syntax) == true else {
            throw DicomSegmentationDiagnostic(code: .unsupportedTransferSyntax, transferSyntaxUID: uid)
        }
        guard let reader = try reader() else {
            throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed, transferSyntaxUID: uid)
        }
        self.reader = reader
        self.additionalCodec = additionalCodec
        transferSyntax = syntax
        self.rows = rows
        self.columns = columns
        self.bitsAllocated = bitsAllocated
    }

    /// The frames mapped from the offset tables and fragments of the Pixel Data.
    package var frameCount: Int { reader.frameCount }

    package func frame(at index: Int) throws -> Data {
        do {
            return try decode(reader.frameData(at: index))
        } catch let diagnostic as DicomSegmentationDiagnostic {
            throw DicomSegmentationDiagnostic(code: diagnostic.code, frameIndex: index,
                                               transferSyntaxUID: transferSyntax.rawValue)
        } catch {
            throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed, frameIndex: index,
                                               transferSyntaxUID: transferSyntax.rawValue)
        }
    }

    private func decode(_ fragment: Data) throws -> Data {
        guard let byteCount = DicomDeflatedFrameCodec.frameByteCount(rows: rows, columns: columns, samplesPerPixel: 1,
                                                                    bitsAllocated: bitsAllocated) else {
            throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
        }
        if transferSyntax == .deflatedImageFrameCompression {
            return try DicomDeflatedFrameCodec.decodeFrame(fragment, expectedByteCount: byteCount)
        }
        if transferSyntax == .rleLossless {
            if bitsAllocated == 1 { return try binaryRLE(fragment) }
            guard bitsAllocated == 8 || bitsAllocated == 16 else {
                throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
            }
            let segments = try DicomRLECodec.decodeSegments(fragment, width: columns, height: rows,
                                                           limits: .init(maximumDecodedBytes: byteCount), allowNonzeroPadding: true)
            guard segments.count == bitsAllocated / 8 else {
                throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
            }
            if bitsAllocated == 8 { return Data(segments[0]) }
            var bytes = Data(count: byteCount)
            for pixel in 0..<(rows * columns) {
                bytes[2 * pixel] = segments[1][pixel]
                bytes[2 * pixel + 1] = segments[0][pixel]
            }
            return bytes
        }
        guard let additionalCodec, bitsAllocated == 8 || bitsAllocated == 16 else {
            throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
        }
        let bytes = try additionalCodec.decode(fragment, transferSyntax)
        guard bytes.count == byteCount else {
            throw DicomSegmentationDiagnostic(code: .compressedFrameDecodeFailed)
        }
        return bytes
    }

    private func binaryRLE(_ fragment: Data) throws -> Data {
        let pixels = rows * columns
        let packedCount = (pixels + 7) / 8
        var candidates = Set<Data>()
        // Annex G does not define one-bit segments. Only accept unambiguous observed layouts.
        for count in Set([packedCount, packedCount + packedCount % 2, pixels]) {
            guard let segments = try? DicomRLECodec.decodeSegments(fragment, width: count, height: 1,
                                                                   limits: .init(maximumDecodedBytes: count), allowNonzeroPadding: true),
                  segments.count == 1 else { continue }
            let values = segments[0]
            if count == pixels, values.allSatisfy({ $0 <= 1 }) {
                var packed = Data(count: packedCount)
                for pixel in 0..<pixels { packed[pixel / 8] |= values[pixel] << (pixel % 8) }
                candidates.insert(packed)
            }
            if count == packedCount || (count == packedCount + 1 && packedCount % 2 == 1 && values.last == 0) {
                var packed = Data(values.prefix(packedCount))
                if pixels % 8 != 0 { packed[packedCount - 1] &= UInt8((1 << (pixels % 8)) - 1) }
                candidates.insert(packed)
            }
        }
        guard candidates.count == 1, let bytes = candidates.first else {
            throw DicomSegmentationDiagnostic(code: .invalidBinaryRLE)
        }
        return bytes
    }
}
