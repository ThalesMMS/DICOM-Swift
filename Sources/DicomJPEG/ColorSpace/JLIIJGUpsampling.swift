//
//  JLIIJGUpsampling.swift
//  DicomJPEG
//
//  Chroma upsampling in the integer arithmetic of the Independent JPEG Group's decoder
//  (`jdsample.c` with fancy upsampling on, as libjpeg-turbo decodes by default), so subsampled
//  colour decodes sample for sample as IJG-derived decoders do. Issue #3397.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Chroma upsampling in the integer arithmetic of the Independent JPEG Group's decoder (`jdsample.c` with fancy
/// upsampling on), so subsampled colour decodes sample for sample as IJG-derived decoders do.
enum IJGUpsampling {
    /// Expands a plane of integer samples by integral factors, or returns nil for the fractional factors the IJG
    /// decoder does not implement. 2×1 and 2×2 planes wider than two samples and every 1×2 plane take the triangle
    /// filters; the other shapes replicate samples. The result is cropped to the target size.
    static func upsampled(_ plane: [Float], width: Int, height: Int, horizontalFactor: Int, verticalFactor: Int,
                          targetWidth: Int, targetHeight: Int) -> [Float]? {
        guard horizontalFactor >= 1, verticalFactor >= 1, width * horizontalFactor >= targetWidth,
              height * verticalFactor >= targetHeight else { return nil }
        if horizontalFactor == 1, verticalFactor == 1, width == targetWidth, height == targetHeight { return plane }
        let fullWidth = width * horizontalFactor
        var result = [Float](repeating: 0, count: targetWidth * targetHeight)
        var row = [Int](repeating: 0, count: fullWidth)
        let fancyHorizontal = horizontalFactor == 2 && width > 2
        for targetY in 0..<targetHeight {
            let sourceY = targetY / verticalFactor
            let base = sourceY * width
            if horizontalFactor == 2, verticalFactor == 2, fancyHorizontal {
                // h2v2_fancy_upsample: column sums weigh the nearer row 3:1, then the nearer column 3:1.
                let other = (targetY.isMultiple(of: 2) ? max(sourceY - 1, 0) : min(sourceY + 1, height - 1)) * width
                func sum(_ x: Int) -> Int { Int(plane[base + x]) * 3 + Int(plane[other + x]) }
                for x in 0..<width {
                    let this = sum(x)
                    row[2 * x] = x == 0 ? (this * 4 + 8) >> 4 : (this * 3 + sum(x - 1) + 8) >> 4
                    row[2 * x + 1] = x == width - 1 ? (this * 4 + 7) >> 4 : (this * 3 + sum(x + 1) + 7) >> 4
                }
            } else if horizontalFactor == 2, verticalFactor == 1, fancyHorizontal {
                // h2v1_fancy_upsample.
                for x in 0..<width {
                    let this = Int(plane[base + x])
                    row[2 * x] = x == 0 ? this : (this * 3 + Int(plane[base + x - 1]) + 1) >> 2
                    row[2 * x + 1] = x == width - 1 ? this : (this * 3 + Int(plane[base + x + 1]) + 2) >> 2
                }
            } else if horizontalFactor == 1, verticalFactor == 2 {
                // h1v2_fancy_upsample.
                let upper = targetY.isMultiple(of: 2)
                let other = (upper ? max(sourceY - 1, 0) : min(sourceY + 1, height - 1)) * width
                for x in 0..<width {
                    row[x] = (Int(plane[base + x]) * 3 + Int(plane[other + x]) + (upper ? 1 : 2)) >> 2
                }
            } else {
                // h2v1_upsample, h2v2_upsample and int_upsample: replication.
                for x in 0..<fullWidth { row[x] = Int(plane[base + x / horizontalFactor]) }
            }
            let target = targetY * targetWidth
            for x in 0..<targetWidth { result[target + x] = Float(row[x]) }
        }
        return result
    }
}
