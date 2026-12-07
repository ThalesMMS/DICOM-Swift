//
//  DicomNativeFrameFragmentCodec.swift
//  DicomCore
//
//  The two transfer syntaxes whose fragments carry the native frame bytes, one fragment per frame:
//  Deflated Image Frame Compression (`1.2.840.10008.1.2.8.1`) deflates them and Encapsulated
//  Uncompressed Explicit VR Little Endian (`1.2.840.10008.1.2.1.98`) carries them as they are.
//

import DicomData
import Foundation

/// The two transfer syntaxes whose fragments carry the native frame bytes, one fragment per frame: Deflated Image
/// Frame Compression deflates them and Encapsulated Uncompressed Explicit VR Little Endian carries them as they are.
enum DicomNativeFrameFragmentCodec {
    static func handles(_ syntax: DicomTransferSyntax?) -> Bool {
        syntax == .deflatedImageFrameCompression || syntax == .encapsulatedUncompressedExplicitVRLittleEndian
    }

    static func encodeFrame(_ nativeFrame: Data, syntax: DicomTransferSyntax) throws -> Data {
        syntax == .encapsulatedUncompressedExplicitVRLittleEndian
            ? DicomEncapsulatedUncompressedFrameCodec.encodeFrame(nativeFrame)
            : try DicomDeflatedFrameCodec.encodeFrame(nativeFrame)
    }

    static func decodeFrame(_ fragment: Data, expectedByteCount: Int, syntax: DicomTransferSyntax) throws -> Data {
        syntax == .encapsulatedUncompressedExplicitVRLittleEndian
            ? try DicomEncapsulatedUncompressedFrameCodec.decodeFrame(fragment, expectedByteCount: expectedByteCount)
            : try DicomDeflatedFrameCodec.decodeFrame(fragment, expectedByteCount: expectedByteCount)
    }
}
