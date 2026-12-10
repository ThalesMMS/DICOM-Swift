//
//  DicomJPEGXLFrameCodec+Failure.swift
//  DicomJPEGXLCodec
//
//  Why a JPEG XL frame could not be decoded or encoded.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXL
import Foundation

extension DicomJPEGXLFrameCodec {
    /// Why a frame could not be decoded or encoded. Nothing is returned with a failure; there is no partial frame.
    ///
    /// The decoder cannot always tell a damaged stream from a valid feature it does not implement, so treat
    /// `.unsupported` and `.malformed` alike as a refusal of the frame. `.cancelled` is not a refusal. Two failures
    /// are equal when their kind and reason are equal.
    public struct Failure: Error, Sendable, Hashable, CustomStringConvertible {
        /// The class of a failure.
        public enum Kind: Sendable, Hashable {
            /// The shape, a codestream feature or a size is outside what the codec supports under the DICOM frame
            /// contract.
            case unsupported
            /// The codestream disagrees with the declared shape or syntax: dimensions, channels, depth, a lossy frame
            /// under `.110`; or, on encode, pixels of the wrong length or outside Bits Stored.
            case mismatch
            /// The fragment is not JPEG XL of the declared syntax, or it is truncated or damaged.
            case malformed
            /// The calling Swift task was cancelled, and the decode stopped early. This says nothing about the
            /// frame: decode it again outside the cancelled task. A call from C, which runs in no task, never
            /// gets it.
            case cancelled
        }

        /// The step that refused. DicomCore reports each under its own error case.
        package enum Origin: Sendable {
            /// The DICOM frame contract: the shape, a limit, or the decoded frame against the shape.
            case frameContract
            /// The codestream parser, decoder or encoder.
            case codestream
            /// Rebuilding the JPEG of a recompressed frame.
            case jpegReconstruction
        }

        /// The class of the failure.
        public let kind: Kind
        /// A readable reason, for logs and messages.
        public let reason: String
        package let origin: Origin
        /// The reason DicomCore reports: the codec's full error description, kept as DicomCore has always shown it.
        package let backendReason: String

        package init(_ kind: Kind, _ reason: String, origin: Origin = .frameContract, backendReason: String? = nil) {
            self.kind = kind
            self.reason = reason
            self.origin = origin
            self.backendReason = backendReason ?? reason
        }

        /// A codec error as a failure. The codec's description of an unimplemented path appends a sentence about
        /// the codec's own development status; the public reason keeps the codec's name and the path alone.
        package init(_ kind: Kind, codecError error: any Error, origin: Origin) {
            let full = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            let reason: String
            if case .notImplemented(let path)? = error as? DecoderError {
                reason = "JXLDecoder: \(path)"
            } else if case .notImplemented(let path)? = error as? EncoderError {
                reason = "JXLEncoder: \(path)"
            } else {
                reason = full
            }
            self.init(kind, reason, origin: origin, backendReason: full)
        }

        /// The kind and the reason.
        public var description: String {
            "\(kind): \(reason)"
        }

        /// Whether two failures have the same kind and reason.
        public static func == (lhs: Failure, rhs: Failure) -> Bool {
            lhs.kind == rhs.kind && lhs.reason == rhs.reason
        }

        /// Hashes the kind and the reason.
        public func hash(into hasher: inout Hasher) {
            hasher.combine(kind)
            hasher.combine(reason)
        }
    }
}
