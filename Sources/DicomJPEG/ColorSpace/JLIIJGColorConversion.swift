//
//  JLIIJGColorConversion.swift
//  DicomJPEG
//
//  YCbCr to RGB in the fixed-point arithmetic of the Independent JPEG Group's decoder
//  (`jdcolor.c`), so colour decodes sample for sample as IJG-derived decoders do. Issue #3397.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// YCbCr to RGB in the fixed-point arithmetic of the Independent JPEG Group's decoder (`jdcolor.c`), so colour
/// decodes sample for sample as IJG-derived decoders do.
enum IJGColorConversion {
    private static let scaleBits = 16
    private static let oneHalf = 1 << (scaleBits - 1)

    private static func fix(_ value: Double) -> Int { Int(value * Double(1 << scaleBits) + 0.5) }

    /// Converts planes of integer samples to interleaved RGB: bytes at 8 bits, little-endian words above.
    static func interleavedRGB(y: [Float], cb: [Float], cr: [Float], precision: Int) -> [UInt8] {
        let maximum = (1 << precision) - 1
        let center = 1 << (precision - 1)
        // build_ycc_rgb_table: one entry per chroma value.
        var crToR = [Int](repeating: 0, count: maximum + 1), cbToB = crToR, crToG = crToR, cbToG = crToR
        for index in 0...maximum {
            let x = index - center
            crToR[index] = (fix(1.40200) * x + oneHalf) >> scaleBits
            cbToB[index] = (fix(1.77200) * x + oneHalf) >> scaleBits
            crToG[index] = -fix(0.71414) * x
            cbToG[index] = -fix(0.34414) * x + oneHalf
        }
        @inline(__always) func limit(_ value: Int) -> Int { value < 0 ? 0 : (value > maximum ? maximum : value) }
        let wide = precision > 8
        var output = [UInt8](repeating: 0, count: y.count * (wide ? 6 : 3))
        for pixel in 0..<y.count {
            let luma = Int(y[pixel]), blue = Int(cb[pixel]), red = Int(cr[pixel])
            let r = limit(luma + crToR[red])
            let g = limit(luma + ((cbToG[blue] + crToG[red]) >> scaleBits))
            let b = limit(luma + cbToB[blue])
            if wide {
                let base = pixel * 6
                output[base] = UInt8(r & 0xFF); output[base + 1] = UInt8(r >> 8)
                output[base + 2] = UInt8(g & 0xFF); output[base + 3] = UInt8(g >> 8)
                output[base + 4] = UInt8(b & 0xFF); output[base + 5] = UInt8(b >> 8)
            } else {
                let base = pixel * 3
                output[base] = UInt8(r); output[base + 1] = UInt8(g); output[base + 2] = UInt8(b)
            }
        }
        return output
    }
}
