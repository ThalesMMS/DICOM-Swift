//
//  DicomJPEGXLFrameCodec+Encoding.swift
//  DicomJPEGXLCodec
//
//  Encodes native Pixel Data as a reversible Modular JPEG XL codestream at the exact Bits Stored.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXL
import Foundation

extension DicomJPEGXLFrameCodec {
    /// Encodes one frame of native Pixel Data as a naked reversible Modular codestream at Bits Stored bits, with the
    /// YCoCg reversible colour transform for three samples and `iccProfile` embedded as a passthrough. The caller has
    /// validated the descriptor (``validateEncodable(_:)``) and the profile. Throws ``Failure``, or
    /// `CancellationError` from a cancelled task.
    package static func encodeModular(
        _ pixels: Data, descriptor: FrameDescriptor, iccProfile: Data?, effort: Int
    ) throws -> Data {
        let planes = try planes(from: pixels, descriptor: descriptor)
        do {
            return try SpecModularEncoder.encodePlanes(
                width: descriptor.columns,
                height: descriptor.rows,
                planes: planes,
                bitsPerSample: UInt32(descriptor.bitsStored),
                iccProfile: iccProfile,
                applyRCT: true,
                effort: effort
            ).codestream
        } catch let error as SpecModularEncoderError {
            throw Failure(.unsupported, "\(error)", origin: .codestream)
        }
    }

    /// Unpacks native Pixel Data into integer planes coded as unsigned `bitsStored`-bit samples. Signed samples are
    /// level shifted by 2^(Bits Stored − 1), which the decoder reverses from Pixel Representation alone; a sample
    /// outside Bits Stored is refused, never clipped.
    package static func planes(from pixels: Data, descriptor: FrameDescriptor) throws(Failure) -> [[Int32]] {
        let expectedBytes = try checkedByteCount(descriptor)
        guard pixels.count == expectedBytes else {
            throw Failure(.mismatch, "the input frame contains \(pixels.count) bytes, expected \(expectedBytes)")
        }
        let count = descriptor.rows * descriptor.columns
        let components = descriptor.samplesPerPixel
        let bits = descriptor.bitsStored
        let signed = descriptor.pixelRepresentation == 1
        let shift: Int32 = signed ? Int32(1) << Int32(bits - 1) : 0
        let low: Int32 = signed ? -shift : 0
        let high: Int32 = signed ? shift - 1 : (Int32(1) << Int32(bits)) - 1
        var planes = [[Int32]](repeating: [Int32](repeating: 0, count: count), count: components)
        var outOfRange: Failure?
        pixels.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                for c in 0..<components {
                    let index = i * components + c
                    let value: Int32
                    if descriptor.bitsAllocated == 8 {
                        let v = p[index]
                        value = signed ? Int32(Int8(bitPattern: v)) : Int32(v)
                    } else {
                        let v = UInt16(p[index * 2]) | (UInt16(p[index * 2 + 1]) << 8)
                        value = signed ? Int32(Int16(bitPattern: v)) : Int32(v)
                    }
                    if value < low || value > high {
                        outOfRange = Failure(
                            .mismatch,
                            "sample \(value) at index \(i) exceeds the \(bits)-bit Bits Stored range \(low)...\(high)")
                        return
                    }
                    planes[c][i] = value &+ shift
                }
            }
        }
        if let outOfRange {
            throw outOfRange
        }
        return planes
    }
}
