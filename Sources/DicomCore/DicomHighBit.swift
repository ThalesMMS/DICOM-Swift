//
//  DicomHighBit.swift
//  DicomCore
//
//  High Bit (0028,0102) as the pixel paths read it, and the corrections a decoder applies to pixel
//  attributes a file declares inconsistently.
//
//  Thales Matheus Mendonça Santos — November 2026
//

import Foundation

/// High Bit (0028,0102) as the pixel paths read it.
public enum DicomHighBit {
    /// Whether the declared High Bit is the one inconsistency that is repaired: 0 with Bits Stored above 1, which
    /// cannot hold the stored bits. Siemens MAGNETOM Skyra MFSPLIT exports write it.
    public static func isCorrected(declared: Int?, bitsStored: Int) -> Bool {
        declared == 0 && bitsStored > 1
    }

    /// The position of the most significant stored bit: Bits Stored - 1 when High Bit is absent or is the
    /// repaired 0, as GDCM reads it since v3.2.2 (issue #3342). Any other value is returned as declared, so an
    /// inconsistent one keeps its refusal.
    public static func effective(declared: Int?, bitsStored: Int) -> Int {
        guard let declared, !isCorrected(declared: declared, bitsStored: bitsStored) else {
            return max(0, bitsStored - 1)
        }
        return declared
    }
}

/// A pixel attribute a decoder read differently from how the file declares it, as GDCM does.
public enum DicomPixelDataCorrection: Equatable, Sendable {
    /// High Bit 0 with Bits Stored above 1: the samples are read with High Bit at Bits Stored - 1.
    case highBit(declared: Int, used: Int)
    /// Native Pixel Data under Bits Allocated 12 whose length is that of 16-bit words: read as Bits Allocated 16.
    case bitsAllocatedTwelveHoldsWords
    /// Native Pixel Data under Bits Allocated 12 whose length is that of packed 12-bit samples: unpacked into
    /// 16-bit words.
    case bitsAllocatedTwelvePacked
}
