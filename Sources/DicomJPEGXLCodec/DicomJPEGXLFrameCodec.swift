//
//  DicomJPEGXLFrameCodec.swift
//  DicomJPEGXLCodec
//
//  Synchronous frame-level JPEG XL decode and lossless encode under the DICOM frame contract, for consumers that do
//  not link DicomCore.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Decodes and encodes single frames of the DICOM JPEG XL transfer syntaxes (PS3.5 §8.2.15) with the package's own
/// JPEG XL codec, synchronously and without `DicomCore`.
///
/// A frame is the content of its one Pixel Data fragment: a JPEG XL frame is never split across fragments, and a
/// trailing zero byte that pads the fragment to even length is accepted. The caller states the frame's shape from
/// the data set. The codestream's image header is checked against it before anything is decoded: Rows and Columns
/// on every route, and for pixel output also the bit depth and a colour image under one sample per pixel. What only
/// the decoded result settles (a colour space given by an ICC profile, the rebuilt JPEG's components and precision)
/// is checked afterwards.
///
/// The shape carries no Photometric Interpretation or Planar Configuration; the caller checks them: one sample is
/// MONOCHROME1 or MONOCHROME2, three samples are interleaved RGB (Planar Configuration 0), and a JPEG recompression
/// (`.111`) frame is MONOCHROME2, RGB or YBR_FULL_422.
///
/// Limits, all checked before any allocation: Rows and Columns 1...16384, at most 512 Mi samples per frame and at
/// most 512 MiB per compressed frame.
///
/// Both functions are reentrant, may run on several threads at once and never hop threads. Inside a cancelled Swift
/// task a decode can stop early with a ``Failure/Kind/cancelled`` failure; called from C there is no task.
public enum DicomJPEGXLFrameCodec {
    package static let maximumDimension = 16_384
    package static let maximumCompressedFrameBytes = 512 * 1_024 * 1_024
    /// Decoded samples per frame (1 GiB of 16-bit containers).
    package static let maximumDecodedSamples = 512 * 1_024 * 1_024
    /// The Modular encoder's effort for the reversible route (libjxl scale 1...9).
    package static let losslessEffort = 7

    /// Decodes one JPEG XL frame.
    ///
    /// `.110` accepts only a reversible Modular frame. `.112` also decodes VarDCT, progressive and lossy Modular
    /// frames; their samples are clamped to the declared range. A `.111` frame, and a `.112` frame that carries JPEG
    /// reconstruction data, decode to ``DecodedFrame/jpeg(_:)``: the rebuilt JPEG, whose frame header has been
    /// checked against `shape`.
    ///
    /// - Parameters:
    ///   - fragment: The bytes of the frame's Pixel Data fragment, with or without its padding byte.
    ///   - syntax: The data set's transfer syntax.
    ///   - shape: Rows, Columns, Bits Allocated, Bits Stored, Samples per Pixel and Pixel Representation.
    /// - Returns: ``DecodedFrame/pixels(_:)`` in the layout of native Pixel Data, or ``DecodedFrame/jpeg(_:)``.
    /// - Throws: ``Failure``: `.unsupported` for a shape, feature or size outside the contract, `.mismatch` when the
    ///   codestream disagrees with `shape` or `syntax`, `.malformed` for a stream that is not JPEG XL or is damaged,
    ///   `.cancelled` when the calling task was cancelled.
    public static func decodeFrame(_ fragment: Data, syntax: Syntax, shape: FrameShape) throws(Failure) -> DecodedFrame {
        let descriptor = FrameDescriptor(syntax: syntax, shape: shape)
        let frame = try publicCall(otherwise: .malformed) {
            try decode(fragment, descriptor: descriptor)
        }
        if case .jpeg(let jpeg) = frame {
            try checkReconstructedJPEG(jpeg, shape: shape)
        }
        return frame
    }

    /// Encodes one frame as JPEG XL Lossless (`.110`), which is also the reversible route of `.112`.
    ///
    /// The codestream is reversible Modular at exactly Bits Stored bits per sample, effort 7, without a container:
    /// one grey plane, or three RGB planes with the reversible YCoCg colour transform. Signed samples are stored
    /// level shifted by 2^(Bits Stored − 1), which ``decodeFrame(_:syntax:shape:)`` reverses from `shape.isSigned`.
    /// The caller pads the fragment to even length.
    ///
    /// - Parameters:
    ///   - pixels: Native Pixel Data of one frame: little-endian, interleaved, one sample per Bits Allocated
    ///     container, signed samples sign-extended to the container. Every sample must lie within Bits Stored.
    ///   - shape: The frame shape. Three-sample frames are encoded only at 8 bits.
    /// - Returns: The JPEG XL codestream.
    /// - Throws: ``Failure``: `.unsupported` for a shape outside the contract, `.mismatch` when `pixels` has the
    ///   wrong length or a sample lies outside Bits Stored.
    public static func encodeLosslessFrame(_ pixels: Data, shape: FrameShape) throws(Failure) -> Data {
        let descriptor = FrameDescriptor(syntax: .lossless, shape: shape)
        return try publicCall(otherwise: .unsupported) {
            try validateEncodable(descriptor)
            return try encodeModular(pixels, descriptor: descriptor, iccProfile: nil, effort: losslessEffort)
        }
    }

    /// Runs a package step for a public entry point: its `Failure` passes through, a cancelled task becomes a
    /// `.cancelled` failure, and a codec error the step does not classify becomes a failure of the given kind.
    private static func publicCall<Value>(otherwise kind: Failure.Kind, _ body: () throws -> Value) throws(Failure) -> Value {
        do {
            return try body()
        } catch let failure as Failure {
            throw failure
        } catch is CancellationError {
            throw Failure(.cancelled, "the calling task was cancelled", origin: .codestream)
        } catch {
            throw Failure(kind, codecError: error, origin: .codestream)
        }
    }
}
