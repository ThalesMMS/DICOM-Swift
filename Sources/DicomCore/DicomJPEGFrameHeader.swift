//
//  DicomJPEGFrameHeader.swift
//  DicomCore
//
//  The frame header of a JPEG file and the DICOM attributes it calls for when the file is kept as it is.
//
//  Ported from DcmSwift's DICOMJPEGHeader (MIT License, Copyright (c) 2019-2026 OPALE).
//

import Foundation

/// The frame header of a JPEG file (ISO/IEC 10918-1 B.2.2) and the DICOM attributes it calls for when the file is
/// kept as it is (PS3.5 8.2.1).
public struct DicomJPEGFrameHeader: Equatable, Sendable {
    /// Horizontal and vertical sampling factors of one component.
    public struct Sampling: Equatable, Sendable {
        public let horizontal: Int
        public let vertical: Int
    }

    /// The Start Of Frame marker: 0xC0 baseline, 0xC1 extended sequential.
    public let process: UInt8
    public let precision: Int
    public let rows: Int
    public let columns: Int
    public let components: Int
    public let sampling: [Sampling]
    /// The color transform of an Adobe APP14 segment before the first scan: 0 RGB, 1 YCbCr; nil without one.
    public let adobeTransform: Int?

    /// Reads the header of a JPEG file.
    ///
    /// - Throws: `DicomDicomizedImage.Failure.unsupportedJPEG` when the file is not a JPEG of a process DICOM holds
    ///   as it is: baseline (Process 1) or extended sequential of 8 or 12 bits (Processes 2 and 4), Huffman coded,
    ///   one or three components.
    public init(_ data: Data) throws {
        func refuse(_ reason: String) -> DicomDicomizedImage.Failure { .unsupportedJPEG(reason) }
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { throw refuse("no Start Of Image marker") }
        var position = 2
        var adobe: Int?
        var frame: (process: UInt8, precision: Int, rows: Int, columns: Int, sampling: [Sampling])?
        // Segments up to the first scan: an APP14 segment counts on either side of the frame header.
        while position + 4 <= bytes.count {
            guard bytes[position] == 0xFF else { throw refuse("no marker at offset \(position)") }
            let marker = bytes[position + 1]
            if marker == 0xFF { position += 1; continue }  // fill byte
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            let segment = position + 4
            guard length >= 2, segment + length - 2 <= bytes.count else {
                throw refuse("segment 0x\(String(marker, radix: 16, uppercase: true)) cut short")
            }
            switch marker {
            case 0xEE where length >= 14 && Array(bytes[segment..<segment + 5]) == Array("Adobe".utf8):
                adobe = Int(bytes[segment + 11])
            case 0xC0, 0xC1:
                guard frame == nil else { throw refuse("more than one frame header") }
                guard length >= 8 else { throw refuse("frame header cut short") }
                let components = Int(bytes[segment + 5])
                guard length >= 8 + 3 * components else { throw refuse("frame header cut short") }
                frame = (marker, Int(bytes[segment]), Int(bytes[segment + 1]) << 8 | Int(bytes[segment + 2]),
                         Int(bytes[segment + 3]) << 8 | Int(bytes[segment + 4]),
                         (0..<components).map {
                             let factors = bytes[segment + 6 + 3 * $0 + 1]
                             return Sampling(horizontal: Int(factors >> 4), vertical: Int(factors & 0x0F))
                         })
            case 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF:
                let names: [UInt8: String] = [0xC2: "progressive", 0xC3: "lossless", 0xC9: "arithmetic coded",
                                              0xCA: "progressive arithmetic coded", 0xCB: "lossless arithmetic coded"]
                throw refuse("\(names[marker] ?? "hierarchical") process")
            default:
                break
            }
            position = segment + length - 2
        }
        guard let frame else { throw refuse("no frame header before the scan") }
        guard [1, 3].contains(frame.sampling.count) else { throw refuse("\(frame.sampling.count) components") }
        guard frame.precision == 8 || (frame.precision == 12 && frame.process == 0xC1) else {
            throw refuse("\(frame.precision)-bit samples")
        }
        guard frame.rows > 0 else { throw refuse("the number of lines comes after the scan (DNL)") }
        guard frame.columns > 0 else { throw refuse("no columns") }
        process = frame.process
        precision = frame.precision
        rows = frame.rows
        columns = frame.columns
        components = frame.sampling.count
        sampling = frame.sampling
        adobeTransform = adobe
    }

    /// JPEG Baseline (Process 1) for an 8-bit baseline file, JPEG Extended (Process 2 & 4) otherwise.
    public var transferSyntax: DicomTransferSyntax { process == 0xC0 ? .jpegBaseline : .jpegExtended }

    /// The Photometric Interpretation of the file as it is (PS3.5 8.2.1): MONOCHROME2 for one component; three are
    /// RGB when an Adobe segment says so, otherwise YCbCr: YBR_FULL_422 with chrominance subsampled, YBR_FULL
    /// without.
    public var photometricInterpretation: String {
        guard components == 3 else { return "MONOCHROME2" }
        if adobeTransform == 0 { return "RGB" }
        let luma = sampling[0]
        let subsampled = sampling.dropFirst().contains { $0.horizontal < luma.horizontal || $0.vertical < luma.vertical }
        return subsampled ? "YBR_FULL_422" : "YBR_FULL"
    }
}
