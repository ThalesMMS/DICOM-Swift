//
//  JPEGLosslessDecoder.swift
//  DicomCore
//
//  JPEG Lossless decompression for DICOM images. This module implements decoding for JPEG Lossless
//  transfer syntaxes (1.2.840.10008.1.2.4.57 and 1.2.840.10008.1.2.4.70) using predictive coding
//  with Huffman entropy coding. Supports Process 14 predictors, conformant DRI/RSTn intervals, and
//  colour frames coded as one interleaved scan or as one scan per component.
//
//  The decoder parses JPEG headers (SOI, SOF3, DHT, DRI, SOS), constructs Huffman decoding tables,
//  and reconstructs pixels using spatial prediction.
//
//  Usage:
//
//  let decoder = JPEGLosslessDecoder() let result = try decoder.decode(data: jpegData) //
//  result.pixels contains reconstructed 16-bit pixel buffer.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import DicomJPEG
import Foundation

// MARK: - JPEG Lossless Decoder

/// Decoder for JPEG Lossless compressed DICOM pixel data.
/// Implements JPEG Lossless (Process 14) with first-order prediction
/// as specified in ITU-T T.81 and DICOM PS3.5 Section 8.2.4.
///
/// This decoder handles:
/// - JPEG header parsing (SOI, SOF3, DHT, DRI, SOS)
/// - Huffman table construction and symbol decoding
/// - Predictive coding with Selection Values 1 through 7
/// - Row-aligned restart intervals with RST0 through RST7 validation
/// - Bit-level stream parsing with byte stuffing removal
///
/// Supports DICOM Transfer Syntaxes:
/// - 1.2.840.10008.1.2.4.57: JPEG Lossless, Non-Hierarchical (Process 14)
/// - 1.2.840.10008.1.2.4.70: JPEG Lossless, First-Order Prediction (Process 14, SV1)
/// - 1.2.840.10008.1.2.4.58: JPEG Lossless, Non-Hierarchical (Process 15, arithmetic coding; retired)
internal final class JPEGLosslessDecoder {

    // MARK: - Properties

    /// Parsed SOF3 (Start of Frame) information
    var sof3Info: SOF3Info?

    /// Parsed SOS (Start of Scan) information
    var sosInfo: SOSInfo?

    /// Huffman tables indexed by (tableClass << 4) | tableId
    var huffmanTables: [Int: HuffmanTable] = [:]

    /// Byte offset where compressed entropy-coded data begins (after SOS header)
    var compressedDataStart: Int = 0

    /// Restart interval in MCUs from the DRI marker (0 = no restarts)
    var restartInterval: Int = 0

    /// Logger for diagnostics and performance tracking
    let logger: LoggerProtocol?

    // MARK: - Initialization

    /// Creates a new JPEG Lossless decoder
    /// - Parameter logger: Optional logger for diagnostics
    internal init(logger: LoggerProtocol? = nil) {
        self.logger = logger
    }

    // MARK: - Public Decoding Interface

    /// Decodes a JPEG Lossless frame into reconstructed image pixels: Process 14 Huffman scans (SOF3) here, Process 15
    /// arithmetic scans (SOF11) through `JLILosslessArithmeticDecoder`.
    /// - Parameters:
    ///   - data: The JPEG byte stream containing markers and entropy-coded scan data as stored in a DICOM PixelData element.
    /// - Returns: A `JPEGLosslessDecodeResult` containing the reconstructed pixel buffer, `width`, `height`, and `bitDepth`.
    /// - Throws: `DICOMError.invalidDICOMFormat` when required JPEG markers (SOF3 or SOS) are missing or the JPEG structure is invalid, or other errors thrown during marker parsing, frame validation, or entropy/predictive decoding.
    internal func decode(data: Data) throws -> JPEGLosslessDecodeResult {
        // Issue #3394: an arithmetic-coded frame (SOF11, Process 15) has its own entropy decoder in DicomJPEG.
        if JLILosslessArithmeticDecoder.isLosslessArithmetic(data) {
            let frame: JLILosslessArithmeticDecoder.Frame
            do { frame = try JLILosslessArithmeticDecoder().decode([UInt8](data)) } catch {
                throw DICOMError.invalidDICOMFormat(reason: "JPEG Lossless arithmetic (SOF11) stream: \(error)")
            }
            return JPEGLosslessDecodeResult(pixels: frame.samples, width: frame.width, height: frame.height,
                                            bitDepth: frame.precision, componentCount: frame.componentCount)
        }
        let startTime = CFAbsoluteTimeGetCurrent()

        // Reset state
        sof3Info = nil
        sosInfo = nil
        huffmanTables.removeAll()
        compressedDataStart = 0
        restartInterval = 0

        // Parse JPEG markers
        try parseMarkers(data: data)

        // Validate required markers were found
        guard let sof3 = sof3Info else {
            throw DICOMError.invalidDICOMFormat(reason: "Missing SOF3 (Start of Frame) marker in JPEG Lossless stream")
        }
        guard let sos = sosInfo else {
            throw DICOMError.invalidDICOMFormat(reason: "Missing SOS (Start of Scan) marker in JPEG Lossless stream")
        }

        // Validate frame parameters
        try validateFrameParameters(sof3: sof3, sos: sos)

        // Decode pixels
        let pixels: [UInt16]
        // Issue #3395: a colour frame may code each component in a scan of its own.
        let componentScans = sof3.numberOfComponents > 1 && sos.numberOfComponents == 1
        do {
            pixels = try componentScans
                ? decodeComponentScans(data: data, sof3: sof3, firstScan: sos)
                : decodePixels(data: data, sof3: sof3, sos: sos, compressedDataStart: compressedDataStart)
        } catch {
            // Issue #3053: a 16-bit stream that fails where a table codes SSSS 16 may come from the Cornell encoder,
            // which writes 16 bits after that code. GDCM retries such a stream with that reading; so does this
            // decoder. A conformant stream decodes on the first pass, so its samples never take this path.
            let codesCategory16 = huffmanTables.values.contains { $0.tableClass == 0 && $0.symbolValues.contains(16) }
            guard sof3.precision == 16, codesCategory16 else { throw error }
            if componentScans {
                // The scans redefine the tables and the restart interval as they go: read again from the first one.
                huffmanTables.removeAll()
                restartInterval = 0
                try parseMarkers(data: data)
                pixels = try decodeComponentScans(data: data, sof3: sof3, firstScan: sos, cornellCategory16: true)
            } else {
                pixels = try decodePixels(data: data, sof3: sof3, sos: sos, compressedDataStart: compressedDataStart,
                                          cornellCategory16: true)
            }
            logger?.warning("JPEG Lossless stream decoded with the Cornell reading of SSSS 16 (16 extra bits)")
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        logger?.info("JPEG Lossless decode completed in \(String(format: "%.3f", elapsed))s")

        return JPEGLosslessDecodeResult(
            pixels: pixels,
            width: sof3.width,
            height: sof3.height,
            bitDepth: sof3.precision,
            componentCount: sof3.numberOfComponents
        )
    }

}
