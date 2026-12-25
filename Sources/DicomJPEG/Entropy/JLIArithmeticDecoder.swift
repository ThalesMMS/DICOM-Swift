//
//  JLIArithmeticDecoder.swift
//  DicomJPEG
//
//  The binary arithmetic decoder of ITU-T T.81 Annex D and the DCT scan decoding of Annexes F and G
//  that uses it (SOF9 sequential, SOF10 progressive). Issue #3394.
//
//  Ported from DcmSwift 2.x (Sources/DcmSwift/Imaging/Codecs/JPEG/JPEGArithmetic.swift), adapted to
//  this decoder's zigzag-order coefficient buffers and marker structures:
//
//  MIT License
//
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Binary arithmetic decoder from ITU-T T.81 Annex D. A statistics byte stores the MPS in bit 7 and the Table D.2
/// state in bits 0...6.
struct ArithmeticDecoder {
    private let bytes: [UInt8]
    private var position = 0
    private var unreadMarker: UInt8?
    private var c: UInt32 = 0
    private var a: UInt32 = 0x10000
    private var ct = 0
    private var initialized = false

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func decode(_ statistics: inout [UInt8], _ index: Int) -> Int {
        if !initialized {
            byteIn(); c &<<= 8
            byteIn(); c &<<= 8
            initialized = true
        }
        let state = statistics[index]
        let entry = Self.table[Int(state & 0x7F)]
        let qe = entry >> 16
        let nextMPS = UInt8((entry >> 8) & 0xFF)
        let nextLPS = UInt8(entry & 0xFF)
        a &-= qe
        let lps: Bool
        if c >> 16 < a {
            if a & 0x8000 != 0 { return Int(state >> 7) }
            lps = a < qe
        } else {
            lps = a >= qe
            c &-= a << 16
            a = qe
        }
        let result: Int
        if lps {
            result = Int((state >> 7) ^ 1)
            statistics[index] = (state & 0x80) ^ nextLPS
        } else {
            result = Int(state >> 7)
            statistics[index] = (state & 0x80) ^ nextMPS
        }
        repeat {
            if ct == 0 {
                byteIn()
                ct = 8
            }
            a &<<= 1
            c &<<= 1
            ct -= 1
        } while a & 0x8000 == 0
        return result
    }

    mutating func restart(expecting index: Int) throws {
        if unreadMarker == nil { readMarker() }
        guard unreadMarker == UInt8(0xD0 + (index & 7)) else {
            throw JLIError.decodingFailed("Arithmetic-coded scan: restart marker RST\(index & 7) is missing")
        }
        unreadMarker = nil
        c = 0
        a = 0x10000
        ct = 0
        initialized = false
    }

    private mutating func nextDataByte() -> UInt8 {
        if unreadMarker != nil { return 0 }
        guard position < bytes.count else { return 0 }
        var data = bytes[position]
        position += 1
        if data != 0xFF { return data }
        repeat {
            guard position < bytes.count else { return 0 }
            data = bytes[position]
            position += 1
        } while data == 0xFF
        if data == 0 { return 0xFF }
        unreadMarker = data
        return 0
    }

    private mutating func byteIn() {
        c |= UInt32(nextDataByte()) << 8
    }

    private mutating func readMarker() {
        while position < bytes.count, bytes[position] != 0xFF { position += 1 }
        guard position < bytes.count else { return }
        repeat { position += 1 } while position < bytes.count && bytes[position] == 0xFF
        guard position < bytes.count else { return }
        let marker = bytes[position]
        position += 1
        if marker != 0 { unreadMarker = marker }
    }

    // T.81 Table D.2, packed as Qe | next-MPS | (switch-MPS, next-LPS).
    private static let table: [UInt32] = [
        0x5a1d0181, 0x2586020e, 0x11140310, 0x080b0412, 0x03d80514, 0x01da0617, 0x00e50719, 0x006f081c,
        0x0036091e, 0x001a0a21, 0x000d0b23, 0x00060c09, 0x00030d0a, 0x00010d0c, 0x5a7f0f8f, 0x3f251024,
        0x2cf21126, 0x207c1227, 0x17b91328, 0x1182142a, 0x0cef152b, 0x09a1162d, 0x072f172e, 0x055c1830,
        0x04061931, 0x03031a33, 0x02401b34, 0x01b11c36, 0x01441d38, 0x00f51e39, 0x00b71f3b, 0x008a203c,
        0x0068213e, 0x004e223f, 0x003b2320, 0x002c0921, 0x5ae125a5, 0x484c2640, 0x3a0d2741, 0x2ef12843,
        0x261f2944, 0x1f332a45, 0x19a82b46, 0x15182c48, 0x11772d49, 0x0e742e4a, 0x0bfb2f4b, 0x09f8304d,
        0x0861314e, 0x0706324f, 0x05cd3330, 0x04de3432, 0x040f3532, 0x03633633, 0x02d43734, 0x025c3835,
        0x01f83936, 0x01a43a37, 0x01603b38, 0x01253c39, 0x00f63d3a, 0x00cb3e3b, 0x00ab3f3d, 0x008f203d,
        0x5b1241c1, 0x4d044250, 0x412c4351, 0x37d84452, 0x2fe84553, 0x293c4654, 0x23794756, 0x1edf4857,
        0x1aa94957, 0x174e4a48, 0x14244b48, 0x119c4c4a, 0x0f6b4d4a, 0x0d514e4b, 0x0bb64f4d, 0x0a40304d,
        0x583251d0, 0x4d1c5258, 0x438e5359, 0x3bdd545a, 0x34ee555b, 0x2eae565c, 0x299a575d, 0x25164756,
        0x557059d8, 0x4ca95a5f, 0x44d95b60, 0x3e225c61, 0x38245d63, 0x32b45e63, 0x2e17565d, 0x56a860df,
        0x4f466165, 0x47e56266, 0x41cf6367, 0x3c3d6468, 0x375e5d63, 0x52316669, 0x4c0f676a, 0x4639686b,
        0x415e6367, 0x56276ae9, 0x50e76b6c, 0x4b85676d, 0x55976d6e, 0x504f6b6f, 0x5a106fee, 0x55226d70,
        0x59eb6ff0, 0x5a1d7171
    ]
}

/// Decodes the arithmetic-coded DCT scans of a frame (SOF9 sequential, SOF10 progressive; T.81 Annexes D, F and G)
/// into per-component coefficient buffers in zigzag order, block `b` at `b * 64`.
struct ArithmeticScanDecoder {
    let components: [JPEGComponentInfo]
    let mcuCountH: Int
    let mcuCountV: Int
    /// Per component: the MCU-padded blocks per row, the coefficient storage stride.
    let blocksPerRow: [Int]
    /// Per component: its own data-unit grid, which a single-component scan addresses.
    let realBlocksW: [Int]
    let realBlocksH: [Int]
    var coeffs: [[Int32]]

    /// Statistics bins: four DC areas of 64, four AC areas of 256, then one fixed bin (state 113, probability 0.5).
    private static let acBase = 256
    private static let fixedBin = 256 + 4 * 256

    mutating func decode(scans: [JPEGScanData], progressive: Bool) throws {
        var covered = Set<Int>()
        for scan in scans {
            let indices = try decodeScan(scan, progressive: progressive)
            if !progressive {
                for index in indices {
                    guard covered.insert(index).inserted else {
                        throw JLIError.decodingFailed("Arithmetic-coded sequential scans repeat a component")
                    }
                }
            }
        }
        if !progressive, covered.count != components.count {
            throw JLIError.decodingFailed("Arithmetic-coded sequential scans do not cover every frame component")
        }
    }

    private mutating func decodeScan(_ scan: JPEGScanData, progressive: Bool) throws -> [Int] {
        let header = scan.header
        let ss = header.spectralStart, se = header.spectralEnd
        let ah = header.successiveApproxHigh, al = header.successiveApproxLow
        guard !header.components.isEmpty else { throw JLIError.decodingFailed("Arithmetic-coded scan has no components") }
        if progressive {
            let dc = ss == 0 && se == 0
            let ac = ss > 0 && ss <= se && se <= 63 && header.components.count == 1
            guard dc || ac, ah == 0 || ah == al + 1, ah <= 13, al <= 13 else {
                throw JLIError.decodingFailed("Arithmetic-coded progressive scan parameters are invalid")
            }
        } else {
            guard ss == 0, se == 63, ah == 0, al == 0 else {
                throw JLIError.decodingFailed("Arithmetic-coded sequential scan parameters are invalid")
            }
        }
        var scanComponents: [(index: Int, dcTable: Int, acTable: Int)] = []
        for selector in header.components {
            guard let index = components.firstIndex(where: { $0.id == selector.componentSelector }),
                  !scanComponents.contains(where: { $0.index == index }),
                  (0...3).contains(selector.dcTableId), (0...3).contains(selector.acTableId) else {
                throw JLIError.decodingFailed("Arithmetic-coded scan names an unknown or repeated component or table")
            }
            scanComponents.append((index, selector.dcTableId, selector.acTableId))
        }

        var coder = ArithmeticDecoder(scan.entropyData)
        var statistics = [UInt8](repeating: 0, count: Self.fixedBin + 1)
        statistics[Self.fixedBin] = 113
        var predictions = [Int](repeating: 0, count: scanComponents.count)
        var dcContexts = [Int](repeating: 0, count: scanComponents.count)
        let restartInterval = scan.restartInterval
        var untilRestart = restartInterval
        var restartIndex = 0
        let dcConditioning = scan.arithmeticDCConditioning, acConditioning = scan.arithmeticACConditioning

        func resetForRestart() {
            for (scanIndex, component) in scanComponents.enumerated() {
                if !progressive || (ss == 0 && ah == 0) {
                    for bin in 0..<64 { statistics[component.dcTable * 64 + bin] = 0 }
                    predictions[scanIndex] = 0
                    dcContexts[scanIndex] = 0
                }
                if !progressive || ss > 0 {
                    for bin in 0..<256 { statistics[Self.acBase + component.acTable * 256 + bin] = 0 }
                }
            }
        }

        func restartIfNeeded() throws {
            guard restartInterval > 0 else { return }
            if untilRestart == 0 {
                try coder.restart(expecting: restartIndex)
                restartIndex += 1
                untilRestart = restartInterval
                resetForRestart()
            }
            untilRestart -= 1
        }

        func decodeDC(_ scanIndex: Int) throws -> Int {
            let table = scanComponents[scanIndex].dcTable
            let base = table * 64
            var state = dcContexts[scanIndex]
            if coder.decode(&statistics, base + state) == 0 {
                dcContexts[scanIndex] = 0
            } else {
                let sign = coder.decode(&statistics, base + state + 1)
                state += 2 + sign
                var magnitude = coder.decode(&statistics, base + state)
                if magnitude != 0 {
                    state = 20
                    while coder.decode(&statistics, base + state) != 0 {
                        magnitude <<= 1
                        guard magnitude != 0x8000 else {
                            throw JLIError.decodingFailed("Arithmetic-coded DC magnitude overflows")
                        }
                        state += 1
                    }
                }
                let lower = Int(dcConditioning[table] & 0x0F), upper = Int(dcConditioning[table] >> 4)
                if magnitude < ((1 << lower) >> 1) {
                    dcContexts[scanIndex] = 0
                } else if magnitude > ((1 << upper) >> 1) {
                    dcContexts[scanIndex] = 12 + sign * 4
                } else {
                    dcContexts[scanIndex] = 4 + sign * 4
                }
                var value = magnitude
                state += 14
                var bit = magnitude >> 1
                while bit != 0 {
                    if coder.decode(&statistics, base + state) != 0 { value |= bit }
                    bit >>= 1
                }
                value += 1
                if sign != 0 { value = -value }
                predictions[scanIndex] = (predictions[scanIndex] + value) & 0xFFFF
            }
            return predictions[scanIndex]
        }

        func decodeAC(_ scanIndex: Int, into block: UnsafeMutablePointer<Int32>, start: Int, end: Int, low: Int) throws {
            let table = scanComponents[scanIndex].acTable
            let base = Self.acBase + table * 256
            let conditioning = Int(acConditioning[table])
            var k = start
            while k <= end {
                var state = 3 * (k - 1)
                if coder.decode(&statistics, base + state) != 0 { break }
                while coder.decode(&statistics, base + state + 1) == 0 {
                    state += 3
                    k += 1
                    guard k <= end else {
                        throw JLIError.decodingFailed("Arithmetic-coded AC run overflows the band")
                    }
                }
                let sign = coder.decode(&statistics, Self.fixedBin)
                state += 2
                var magnitude = coder.decode(&statistics, base + state)
                if magnitude != 0, coder.decode(&statistics, base + state) != 0 {
                    magnitude <<= 1
                    state = k <= conditioning ? 189 : 217
                    while coder.decode(&statistics, base + state) != 0 {
                        magnitude <<= 1
                        guard magnitude != 0x8000 else {
                            throw JLIError.decodingFailed("Arithmetic-coded AC magnitude overflows")
                        }
                        state += 1
                    }
                }
                var value = magnitude
                state += 14
                var bit = magnitude >> 1
                while bit != 0 {
                    if coder.decode(&statistics, base + state) != 0 { value |= bit }
                    bit >>= 1
                }
                value += 1
                if sign != 0 { value = -value }
                block[k] = Int32(truncatingIfNeeded: value << low)
                k += 1
            }
        }

        func decodeBlock(_ scanIndex: Int, _ block: UnsafeMutablePointer<Int32>) throws {
            if !progressive {
                block[0] = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: try decodeDC(scanIndex))))
                try decodeAC(scanIndex, into: block, start: 1, end: 63, low: 0)
                return
            }
            if ss == 0 {
                if ah == 0 {
                    block[0] = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: try decodeDC(scanIndex)))) << Int32(al)
                } else if coder.decode(&statistics, Self.fixedBin) != 0 {
                    block[0] |= Int32(1 << al)
                }
                return
            }
            if ah == 0 {
                try decodeAC(scanIndex, into: block, start: ss, end: se, low: al)
                return
            }
            // AC refinement (G.1.3.3 with the arithmetic procedures of G.1.3.3.1).
            let plus = Int32(1 << al), minus = -plus
            let base = Self.acBase + scanComponents[scanIndex].acTable * 256
            var lastNonzero = se
            while lastNonzero > 0, block[lastNonzero] == 0 { lastNonzero -= 1 }
            var k = ss
            while k <= se {
                var state = 3 * (k - 1)
                if k > lastNonzero, coder.decode(&statistics, base + state) != 0 { break }
                while true {
                    if block[k] != 0 {
                        if coder.decode(&statistics, base + state + 2) != 0 {
                            // Wraps: a damaged stream may repeat refinement scans until the sum passes 2^31.
                            block[k] &+= block[k] < 0 ? minus : plus
                        }
                        break
                    }
                    if coder.decode(&statistics, base + state + 1) != 0 {
                        block[k] = coder.decode(&statistics, Self.fixedBin) != 0 ? minus : plus
                        break
                    }
                    state += 3
                    k += 1
                    guard k <= se else {
                        throw JLIError.decodingFailed("Arithmetic-coded AC refinement run overflows the band")
                    }
                }
                k += 1
            }
        }

        resetForRestart()
        if scanComponents.count == 1 {
            // One component: its own block grid in raster order, one block per MCU.
            let component = scanComponents[0].index
            var buffer = coeffs[component]
            coeffs[component] = []
            defer { coeffs[component] = buffer }
            let stride = blocksPerRow[component]
            try buffer.withUnsafeMutableBufferPointer { pointer in
                for row in 0..<realBlocksH[component] {
                    for column in 0..<realBlocksW[component] {
                        try restartIfNeeded()
                        try decodeBlock(0, pointer.baseAddress! + (row * stride + column) * 64)
                    }
                }
            }
        } else {
            for mcuRow in 0..<mcuCountV {
                for mcuColumn in 0..<mcuCountH {
                    try restartIfNeeded()
                    for (scanIndex, item) in scanComponents.enumerated() {
                        let sampling = components[item.index]
                        let stride = blocksPerRow[item.index]
                        try coeffs[item.index].withUnsafeMutableBufferPointer { pointer in
                            for blockRow in 0..<sampling.verticalSampling {
                                for blockColumn in 0..<sampling.horizontalSampling {
                                    let row = mcuRow * sampling.verticalSampling + blockRow
                                    let column = mcuColumn * sampling.horizontalSampling + blockColumn
                                    try decodeBlock(scanIndex, pointer.baseAddress! + (row * stride + column) * 64)
                                }
                            }
                        }
                    }
                }
            }
        }
        return scanComponents.map(\.index)
    }
}
