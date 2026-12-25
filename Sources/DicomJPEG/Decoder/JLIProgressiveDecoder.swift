//
//  JLIProgressiveDecoder.swift
//  DicomJPEG
//
//  Portions based on the Independent JPEG Group progressive entropy routines. Swift adaptation and
//  subsequent IsiX modifications are recorded in Git. See ThirdPartyLicenses/libjpeg/README.ijg and
//  the retained source notices.
//
//  Raster Lab — May 2026
//

// IsiX modifications are recorded in Git.

// SPDX-License-Identifier: Apache-2.0 AND IJG
// Copyright 2024 Raster Lab. All rights reserved.
// Portions based on the Independent JPEG Group progressive entropy routines.
// Copyright (C) 1995-1997, Thomas G. Lane.
// Swift adaptation and subsequent Isis modifications are recorded in Git.
// See ThirdPartyLicenses/libjpeg/README.ijg and the retained source notices.

/// Decodes progressive (SOF2) JPEG into per-component coefficient buffers.
///
/// Progressive JPEG codes the DCT coefficients across multiple scans:
/// - **DC scans** are interleaved (all components, MCU order); the first pass
///   (Ah=0) DPCM-codes the DC value shifted left by Al, refinement passes
///   (Ah>0) send one more bit per block.
/// - **AC scans** are non-interleaved (one component, block raster order) and
///   cover a spectral band [Ss, Se]; the first pass run-length-codes the band
///   with end-of-band runs (EOBRUN), refinement passes (Ah>0) send correction
///   bits for existing coefficients plus newly-significant ones.
///
/// This is a faithful port of libjpeg's `jdphuff.c` routines. Coefficients are
/// stored in **zigzag** order (so the natural-order indirection libjpeg needs
/// is unnecessary — Ss/Se and `k` are zigzag indices directly). The caller
/// inverse-zigzags, dequantizes, and runs the IDCT on the result.
struct ProgressiveDecoder {
    let components: [JPEGComponentInfo]
    let mcuCountH: Int
    let mcuCountV: Int
    /// Per component: MCU-padded blocks per row/col. This is the coefficient
    /// storage stride and the grid interleaved (DC) scans address.
    let blocksPerRow: [Int]
    let blocksPerCol: [Int]
    /// Per component: the component's own data-unit grid, ceil(compW/8) ×
    /// ceil(compH/8). Non-interleaved (AC) scans address *this* grid, which is
    /// smaller than the MCU-padded grid when the image isn't a whole number of
    /// MCUs — the padded edge blocks exist only to complete interleaved MCUs and
    /// carry no AC data.
    let realBlocksW: [Int]
    let realBlocksH: [Int]

    /// Per-component flat coefficient buffers, zigzag order, block `b` at `b*64`.
    var coeffs: [[Int32]]

    init(
        components: [JPEGComponentInfo],
        mcuCountH: Int, mcuCountV: Int,
        blocksPerRow: [Int], blocksPerCol: [Int],
        realBlocksW: [Int], realBlocksH: [Int]
    ) {
        self.components = components
        self.mcuCountH = mcuCountH
        self.mcuCountV = mcuCountV
        self.blocksPerRow = blocksPerRow
        self.blocksPerCol = blocksPerCol
        self.realBlocksW = realBlocksW
        self.realBlocksH = realBlocksH
        self.coeffs = (0..<components.count).map { c in
            [Int32](repeating: 0, count: blocksPerRow[c] * blocksPerCol[c] * 64)
        }
    }

    mutating func decode(scans: [JPEGScanData]) throws {
        for scan in scans {
            try decodeScan(scan)
        }
    }

    private func componentIndex(forSelector id: UInt8) -> Int? {
        components.firstIndex { $0.id == id }
    }

    /// Signed value from `s` magnitude bits (JPEG EXTEND).
    private func receiveExtend(_ reader: inout BitReader, _ s: Int) throws -> Int32 {
        if s == 0 { return 0 }
        let bits = try reader.readBits(s)
        if bits < (1 << (s - 1)) {
            return Int32(bits) - Int32((1 << s) - 1)
        }
        return Int32(bits)
    }

    private mutating func decodeScan(_ scan: JPEGScanData) throws {
        let h = scan.header
        let dc = h.spectralStart == 0 && h.spectralEnd == 0
        let ac = h.spectralStart > 0 && h.spectralStart <= h.spectralEnd && h.spectralEnd <= 63 && h.components.count == 1
        // T.81 G.1.1.1 and Table B.3, as libjpeg checks them. A band past 63 would index outside its block.
        guard dc || ac, h.successiveApproxHigh <= 13, h.successiveApproxLow <= 13,
              h.successiveApproxHigh == 0 || h.successiveApproxHigh == h.successiveApproxLow + 1 else {
            throw JLIError.decodingFailed("Progressive scan parameters are invalid")
        }
        var reader = BitReader(data: scan.entropyData)
        if dc {
            if h.successiveApproxHigh == 0 {
                try decodeDCFirst(&reader, scan: scan, al: h.successiveApproxLow)
            } else {
                try decodeDCRefine(&reader, scan: scan, al: h.successiveApproxLow)
            }
        } else {
            guard let sel = h.components.first,
                  let c = componentIndex(forSelector: sel.componentSelector) else {
                throw JLIError.decodingFailed("Progressive AC scan missing component")
            }
            guard let acTable = scan.acTables[sel.acTableId] else {
                throw JLIError.decodingFailed("Progressive AC scan missing Huffman table")
            }
            if h.successiveApproxHigh == 0 {
                try decodeACFirst(&reader, comp: c, table: acTable, restartInterval: scan.restartInterval,
                                  ss: h.spectralStart, se: h.spectralEnd, al: h.successiveApproxLow)
            } else {
                try decodeACRefine(&reader, comp: c, table: acTable, restartInterval: scan.restartInterval,
                                   ss: h.spectralStart, se: h.spectralEnd, al: h.successiveApproxLow)
            }
        }
    }

    // MARK: - DC scans

    /// Visits the blocks of a DC scan in coding order (T.81 A.2.2, A.2.3): MCU order over the components the scan
    /// names when it is interleaved, the component's own block grid in raster order when it codes a single one.
    /// `body` receives the component's position in the scan, its frame index and the block index in its grid;
    /// `onRestart` runs after each restart marker.
    private func forEachDCBlock(
        _ reader: inout BitReader, scan: JPEGScanData, onRestart: () -> Void,
        _ body: (inout BitReader, _ position: Int, _ component: Int, _ block: Int) throws -> Void
    ) throws {
        let scanComponents = try scan.header.components.map { selector -> Int in
            guard let index = componentIndex(forSelector: selector.componentSelector) else {
                throw JLIError.decodingFailed("Progressive DC scan missing component")
            }
            return index
        }
        // Each scan has its own interval: libjpeg changes the DRI between the interleaved DC scans and the AC scans of
        // one component, whose MCUs differ (issue #3740).
        let restartInterval = scan.restartInterval
        var unit = 0
        var rstIndex = 0
        func restartIfNeeded(_ reader: inout BitReader) throws {
            if restartInterval > 0 && unit > 0 && unit % restartInterval == 0 {
                try reader.skipRestartMarker(expectedIndex: rstIndex)
                rstIndex = (rstIndex + 1) & 7
                onRestart()
            }
            unit += 1
        }
        if scanComponents.count == 1 {
            let c = scanComponents[0]
            for blockY in 0..<realBlocksH[c] {
                for blockX in 0..<realBlocksW[c] {
                    try restartIfNeeded(&reader)
                    try body(&reader, 0, c, blockY * blocksPerRow[c] + blockX)
                }
            }
            return
        }
        for mcuY in 0..<mcuCountV {
            for mcuX in 0..<mcuCountH {
                try restartIfNeeded(&reader)
                for (position, c) in scanComponents.enumerated() {
                    let comp = components[c]
                    for by in 0..<comp.verticalSampling {
                        for bx in 0..<comp.horizontalSampling {
                            let blockX = mcuX * comp.horizontalSampling + bx
                            let blockY = mcuY * comp.verticalSampling + by
                            try body(&reader, position, c, blockY * blocksPerRow[c] + blockX)
                        }
                    }
                }
            }
        }
    }

    private mutating func decodeDCFirst(
        _ reader: inout BitReader, scan: JPEGScanData, al: Int
    ) throws {
        let dcTables = try scan.header.components.map { selector -> HuffmanTable in
            guard let table = scan.dcTables[selector.dcTableId] else {
                throw JLIError.decodingFailed("Progressive DC scan missing Huffman table")
            }
            return table
        }
        // The planes leave `self` for the pass, so the block visitor reads the geometry while they are written.
        var planes = coeffs
        coeffs = []
        defer { coeffs = planes }
        var pred = [Int32](repeating: 0, count: dcTables.count)
        try forEachDCBlock(&reader, scan: scan, onRestart: { for i in pred.indices { pred[i] = 0 } }) { reader, position, c, block in
            // Wraps like the sequential predictor (issue #3738).
            pred[position] &+= try HuffmanDecoder.decodeDC(from: &reader, table: dcTables[position])
            planes[c][block * 64] = pred[position] << al
        }
    }

    private mutating func decodeDCRefine(
        _ reader: inout BitReader, scan: JPEGScanData, al: Int
    ) throws {
        let p1: Int32 = 1 << al
        var planes = coeffs
        coeffs = []
        defer { coeffs = planes }
        try forEachDCBlock(&reader, scan: scan, onRestart: {}) { reader, _, c, block in
            if try reader.readBit() == 1 {
                planes[c][block * 64] |= p1
            }
        }
    }

    // MARK: - AC scans (non-interleaved, single component, block raster order)

    private mutating func decodeACFirst(
        _ reader: inout BitReader, comp c: Int, table: HuffmanTable, restartInterval: Int,
        ss: Int, se: Int, al: Int
    ) throws {
        // Steal the component buffer for the pass (leaving a placeholder) so
        // per-coefficient access is a direct subscript on a uniquely-referenced
        // local — no outer-array traffic or COW uniqueness checks per touch.
        var comp = coeffs[c]
        coeffs[c] = []
        defer { coeffs[c] = comp }
        var eobrun = 0
        var unit = 0
        var rstIndex = 0
        let stride = blocksPerRow[c]
        for blockY in 0..<realBlocksH[c] {
            for blockX in 0..<realBlocksW[c] {
                if restartInterval > 0 && unit > 0 && unit % restartInterval == 0 {
                    try reader.skipRestartMarker(expectedIndex: rstIndex)
                    rstIndex = (rstIndex + 1) & 7
                    eobrun = 0
                }
                unit += 1
                let bidx = blockY * stride + blockX
                if eobrun > 0 { eobrun -= 1; continue }

                var k = ss
                while k <= se {
                    let rs = Int(try HuffmanDecoder.decodeSymbol(from: &reader, table: table))
                    let r = rs >> 4
                    let s = rs & 15
                    if s == 0 {
                        if r != 15 {
                            eobrun = (1 << r) - 1
                            if r > 0 { eobrun += Int(try reader.readBits(r)) }
                            break
                        }
                        k += 16  // ZRL: 16 zeros
                    } else {
                        k += r
                        if k > se { break }
                        comp[bidx * 64 + k] = try receiveExtend(&reader, s) << al
                        k += 1
                    }
                }
            }
        }
    }

    /// AC refinement — the subtle one (port of libjpeg `decode_mcu_AC_refine`).
    /// `p1 = 1<<Al`, `m1 = (−1)<<Al`. A correction bit of 1 nudges a nonzero
    /// coefficient's magnitude up by one step at bit position Al.
    private mutating func decodeACRefine(
        _ reader: inout BitReader, comp c: Int, table: HuffmanTable, restartInterval: Int,
        ss: Int, se: Int, al: Int
    ) throws {
        // Steal the component buffer for the pass (leaving a placeholder) so
        // per-coefficient access is a direct subscript on a uniquely-referenced
        // local — no outer-array traffic or COW uniqueness checks per touch.
        var comp = coeffs[c]
        coeffs[c] = []
        defer { coeffs[c] = comp }
        let p1: Int32 = 1 << al
        let m1: Int32 = (-1) << al
        var eobrun = 0
        var unit = 0
        var rstIndex = 0
        let stride = blocksPerRow[c]

        for blockY in 0..<realBlocksH[c] {
            for blockX in 0..<realBlocksW[c] {
                if restartInterval > 0 && unit > 0 && unit % restartInterval == 0 {
                    try reader.skipRestartMarker(expectedIndex: rstIndex)
                    rstIndex = (rstIndex + 1) & 7
                    eobrun = 0
                }
                unit += 1
                let blockBase = (blockY * stride + blockX) * 64

                var k = ss
                if eobrun == 0 {
                    while k <= se {
                        let rs = Int(try HuffmanDecoder.decodeSymbol(from: &reader, table: table))
                        var r = rs >> 4
                        let s = rs & 15
                        var newVal: Int32 = 0
                        if s != 0 {
                            // s is always 1 in a refinement scan; the bit is the sign.
                            newVal = try reader.readBit() == 1 ? p1 : m1
                        } else {
                            if r != 15 {
                                eobrun = 1 << r
                                if r > 0 { eobrun += Int(try reader.readBits(r)) }
                                break
                            }
                            // r == 15: ZRL — advance over 16 zero-history coefficients.
                        }
                        // Advance over r still-zero coefficients, applying correction
                        // bits to nonzeros encountered along the way.
                        while k <= se {
                            let idx = blockBase + k
                            if comp[idx] != 0 {
                                if try reader.readBit() == 1 && (comp[idx] & p1) == 0 {
                                    comp[idx] += comp[idx] >= 0 ? p1 : m1
                                }
                            } else {
                                if r == 0 { break }
                                r -= 1
                            }
                            k += 1
                        }
                        if s != 0 && k <= se {
                            comp[blockBase + k] = newVal  // place newly-nonzero coef
                        }
                        k += 1
                    }
                }
                if eobrun > 0 {
                    // Apply correction bits to all remaining nonzeros in the band.
                    while k <= se {
                        let idx = blockBase + k
                        if comp[idx] != 0 {
                            if try reader.readBit() == 1 && (comp[idx] & p1) == 0 {
                                comp[idx] += comp[idx] >= 0 ? p1 : m1
                            }
                        }
                        k += 1
                    }
                    eobrun -= 1
                }
            }
        }
    }
}
