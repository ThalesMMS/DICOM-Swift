//
//  DicomJPEGXLFrameCodec+JPEGReconstruction.swift
//  DicomJPEGXLCodec
//
//  Rebuilds the JPEG a recompressed JPEG XL frame stores, and reads the frame header of that JPEG.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXL
import Foundation

extension DicomJPEGXLFrameCodec {
    /// The byte-identical JPEG a recompressed frame stores, from its `jbrd` box and coefficients. Every failure,
    /// including a container without reconstruction data, is a `.malformed` ``Failure`` with the codec's reason;
    /// a cancelled task throws `CancellationError`.
    package static func reconstructJPEG(_ fragment: Data) throws -> Data {
        do {
            let decoder = JXLDecoder()
            let input = try decodingInput(fragment) { data in try decoder.inspect(data) }.input
            return try decoder.decodeLosslessJPEG(input)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw Failure(.malformed, codecError: error, origin: .jpegReconstruction)
        }
    }

    /// The index of the first SOFn marker (its 0xFF byte) of a JPEG interchange stream, skipping marker segments;
    /// nil when a scan or the end comes first.
    package static func jpegFrameHeaderIndex(in jpeg: Data) -> Int? {
        var i = jpeg.startIndex + 2
        while i + 3 < jpeg.endIndex {
            guard jpeg[i] == 0xFF else { i += 1; continue }
            let marker = jpeg[i + 1]
            if marker == 0xFF { i += 1; continue }
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC { return i }
            if marker == 0xDA || marker == 0xD9 { return nil }
            if (0xD0...0xD8).contains(marker) || marker == 0x01 { i += 2; continue }
            let length = Int(jpeg[i + 2]) << 8 | Int(jpeg[i + 3])
            i += 2 + length
        }
        return nil
    }

    /// Refuses a rebuilt JPEG whose frame header disagrees with the shape the caller will decode it into.
    static func checkReconstructedJPEG(_ jpeg: Data, shape: FrameShape) throws(Failure) {
        guard jpeg.count >= 4, jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.startIndex + 1] == 0xD8,
              let sof = jpegFrameHeaderIndex(in: jpeg), sof + 9 < jpeg.endIndex else {
            throw Failure(.malformed, "the reconstructed JPEG has no frame header", origin: .jpegReconstruction)
        }
        let precision = Int(jpeg[sof + 4])
        let lines = Int(jpeg[sof + 5]) << 8 | Int(jpeg[sof + 6])
        let samplesPerLine = Int(jpeg[sof + 7]) << 8 | Int(jpeg[sof + 8])
        let components = Int(jpeg[sof + 9])
        guard precision == shape.bitsStored, lines == shape.rows, samplesPerLine == shape.columns,
              components == shape.samplesPerPixel else {
            throw Failure(
                .mismatch,
                "the reconstructed JPEG is \(samplesPerLine)x\(lines) with \(components) component(s) of \(precision) bits; "
                    + "the frame is \(shape.columns)x\(shape.rows) with \(shape.samplesPerPixel) of \(shape.bitsStored) bits",
                origin: .jpegReconstruction)
        }
    }
}
