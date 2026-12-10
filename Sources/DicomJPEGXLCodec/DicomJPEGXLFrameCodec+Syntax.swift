//
//  DicomJPEGXLFrameCodec+Syntax.swift
//  DicomJPEGXLCodec
//
//  The DICOM JPEG XL transfer syntaxes a frame is decoded under.
//
//  Thales Matheus Mendonça Santos — December 2026
//

extension DicomJPEGXLFrameCodec {
    /// The DICOM JPEG XL transfer syntaxes, by UID.
    public enum Syntax: String, Sendable, CaseIterable {
        /// JPEG XL Lossless: a reversible Modular frame only.
        case lossless = "1.2.840.10008.1.2.4.110"
        /// JPEG XL JPEG Recompression: a JPEG stored losslessly, decoded back to that JPEG.
        case jpegRecompression = "1.2.840.10008.1.2.4.111"
        /// JPEG XL: reversible or irreversible frames.
        case jpegXL = "1.2.840.10008.1.2.4.112"
    }
}
