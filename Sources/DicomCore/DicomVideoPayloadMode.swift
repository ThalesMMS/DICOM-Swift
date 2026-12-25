//
//  DicomVideoPayloadMode.swift
//  DicomCore
//
//  Controls which encoded payload representations are retained while parsing DICOM video.
//
//  Thales Matheus Mendonça Santos — August 2026
//

/// Controls which encoded payload representations are retained while parsing DICOM video.
public enum DicomVideoPayloadMode: Equatable, Sendable {
    /// Retains both the complete elementary stream and individually indexed frame payloads.
    case indexedFrames

    /// Retains only the complete elementary stream. One stored in a single fragment shares the bytes of the decoder,
    /// mapped from its file when that is large: as with any mapped `Data`, make a copy to change it.
    case streamOnly
}
