//
//  DicomJPEGXLFrameCodec+DecodedFrame.swift
//  DicomJPEGXLCodec
//
//  What a decoded JPEG XL frame is: native samples, or the JPEG a recompressed frame rebuilds.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

extension DicomJPEGXLFrameCodec {
    /// What a decoded frame is.
    public enum DecodedFrame: Sendable, Hashable {
        /// Native Pixel Data of the frame: little-endian, interleaved (Planar Configuration 0), one sample per Bits
        /// Allocated container, exactly Rows × Columns × Samples per Pixel samples. Samples are clamped to the coded
        /// range; signed samples have the 2^(Bits Stored − 1) level shift removed and are sign-extended to the
        /// container as two's complement.
        case pixels(Data)
        /// The JPEG interchange stream a `.111` frame, or a `.112` frame with JPEG reconstruction data, rebuilds:
        /// a Huffman SOF0, SOF1 or SOF2 frame of 8-bit precision with Rows, Columns and Samples per Pixel as
        /// declared. Decode it with the caller's own JPEG decoder as a frame of the same Photometric Interpretation.
        case jpeg(Data)
    }
}
