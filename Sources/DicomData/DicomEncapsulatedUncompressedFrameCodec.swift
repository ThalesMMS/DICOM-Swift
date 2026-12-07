//
//  DicomEncapsulatedUncompressedFrameCodec.swift
//  DicomData
//
//  Encapsulated Uncompressed Explicit VR Little Endian (`1.2.840.10008.1.2.1.98`): every frame is its
//  native Pixel Data bytes in exactly one encapsulated fragment, padded with a single NULL byte when
//  the frame length is odd.
//

import Foundation

/// Failures of the Encapsulated Uncompressed frame codec (PS3.5 Annex A.4.11).
public enum DicomEncapsulatedUncompressedFrameError: Error, Equatable, Sendable, LocalizedError {
    /// The fragment length differs from the native frame length, rounded up to even, that the Image Pixel
    /// attributes declare.
    case fragmentLengthMismatch(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .fragmentLengthMismatch(let expected, let actual):
            return "the fragment holds \(actual) bytes but the uncompressed frame takes \(expected) bytes"
        }
    }
}

/// Encapsulated Uncompressed Explicit VR Little Endian (`1.2.840.10008.1.2.1.98`): every frame is its native
/// Pixel Data bytes in exactly one encapsulated fragment, padded with a single NULL byte when the frame length
/// is odd.
public enum DicomEncapsulatedUncompressedFrameCodec {
    /// The fragment of one native frame: the frame bytes, padded to an even length.
    public static func encodeFrame(_ nativeFrame: Data) -> Data {
        nativeFrame.count.isMultiple(of: 2) ? nativeFrame : nativeFrame + Data([0])
    }

    /// The `expectedByteCount` native bytes of one fragment, without the pad.
    public static func decodeFrame(_ fragment: Data, expectedByteCount: Int) throws -> Data {
        let padded = expectedByteCount + (expectedByteCount.isMultiple(of: 2) ? 0 : 1)
        guard fragment.count == padded else {
            throw DicomEncapsulatedUncompressedFrameError.fragmentLengthMismatch(expected: padded, actual: fragment.count)
        }
        return Data(fragment.prefix(expectedByteCount))
    }
}
