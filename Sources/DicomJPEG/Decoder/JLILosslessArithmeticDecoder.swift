//
//  JLILosslessArithmeticDecoder.swift
//  DicomJPEG
//
//  Lossless JPEG with arithmetic coding (SOF11, ITU-T T.81 Annex H with the statistical model of H.1.2.3):
//  marker reading and predictive scan decoding over the binary arithmetic decoder of Annex D. Issue #3394.
//
//  The scan decoding is ported from DcmSwift 2.x (Sources/DcmSwift/Imaging/Codecs/JPEG/JPEGArithmetic.swift,
//  `decodeArithmeticScan`), adapted to this package's arithmetic decoder and to row-aligned restart intervals:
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

/// Decodes lossless JPEG frames with arithmetic coding (SOF11): 2- to 16-bit samples, one to four components
/// without subsampling, in one interleaved scan or one scan per component, predictors 1 to 7, point transform,
/// DAC conditioning and row-aligned restart intervals.
public struct JLILosslessArithmeticDecoder: Sendable {
    /// A decoded frame: `samples` holds `componentCount` values per pixel in frame component order, row by row.
    public struct Frame: Sendable {
        public let width: Int
        public let height: Int
        public let precision: Int
        public let componentCount: Int
        public let samples: [UInt16]
    }

    public init() {}

    /// Whether the first frame header of the stream is SOF11.
    public static func isLosslessArithmetic<Bytes: RandomAccessCollection>(_ bytes: Bytes) -> Bool
        where Bytes.Element == UInt8, Bytes.Index == Int {
        let first = bytes.startIndex, end = bytes.endIndex
        guard end - first >= 4, bytes[first] == 0xFF, bytes[first + 1] == 0xD8 else { return false }
        var index = first + 2
        while index + 4 <= end, bytes[index] == 0xFF {
            let marker = bytes[index + 1]
            if marker == 0xFF { index += 1; continue }
            if marker == 0xCB { return true }
            if marker == 0xDA || ((0xC0...0xCF).contains(marker) && ![0xC4, 0xC8, 0xCC].contains(marker)) { return false }
            index += 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
        }
        return false
    }

    public func decode(_ bytes: [UInt8]) throws -> Frame {
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { throw JLIError.invalidJPEGData }
        var index = 2
        var width = 0, height = 0, precision = 0
        var componentIdentifiers: [UInt8] = []
        // B.2.4.3: without a DAC segment the DC conditioning is L = 0, U = 1.
        var conditioning = [(lower: Int, upper: Int)](repeating: (0, 1), count: 4)
        var restartInterval = 0
        var planes: [[UInt16]] = []
        var shifts: [Int] = []
        var decoded = Set<Int>()

        segments: while true {
            guard index < bytes.count, bytes[index] == 0xFF else { throw JLIError.invalidJPEGData }
            while index < bytes.count, bytes[index] == 0xFF { index += 1 }
            guard index < bytes.count else { throw JLIError.invalidJPEGData }
            let marker = bytes[index]
            index += 1
            if marker == 0xD9 { break segments }
            guard index + 2 <= bytes.count else { throw JLIError.invalidJPEGData }
            let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
            let start = index + 2, end = index + length
            guard length >= 2, end <= bytes.count else { throw JLIError.invalidJPEGData }
            index = end

            switch marker {
            case 0xCB:
                guard componentIdentifiers.isEmpty, length >= 8 else { throw JLIError.invalidJPEGData }
                precision = Int(bytes[start])
                height = Int(bytes[start + 1]) << 8 | Int(bytes[start + 2])
                width = Int(bytes[start + 3]) << 8 | Int(bytes[start + 4])
                let count = Int(bytes[start + 5])
                guard (1...4).contains(count), length == 8 + count * 3, (2...16).contains(precision), width > 0 else {
                    throw JLIError.invalidJPEGData
                }
                guard height > 0 else { throw JLIError.unsupportedJPEGFeature("frame height deferred to a DNL marker") }
                // The planes are allocated from the declared size, so it has the limit of the other processes.
                guard width * height <= JLIDecoder.maxDecodablePixels else {
                    throw JLIError.decodingFailed("image too large: \(width)×\(height) exceeds \(JLIDecoder.maxDecodablePixels)-pixel limit")
                }
                for component in 0..<count {
                    let identifier = bytes[start + 6 + component * 3]
                    guard !componentIdentifiers.contains(identifier) else { throw JLIError.invalidJPEGData }
                    guard bytes[start + 7 + component * 3] == 0x11 else {
                        throw JLIError.unsupportedJPEGFeature("subsampled lossless JPEG components")
                    }
                    componentIdentifiers.append(identifier)
                }
                planes = [[UInt16]](repeating: [UInt16](repeating: 0, count: width * height), count: count)
                shifts = [Int](repeating: 0, count: count)
            case 0xC0...0xC3, 0xC5...0xC7, 0xC9, 0xCA, 0xCD...0xCF, 0xDE, 0xDF:
                throw JLIError.unsupportedJPEGFeature("frame marker 0xFF\(String(marker, radix: 16, uppercase: true)) is not lossless arithmetic (SOF11)")
            case 0xCC:
                guard (length - 2).isMultiple(of: 2) else { throw JLIError.invalidJPEGData }
                for offset in stride(from: start, to: end, by: 2) {
                    let selector = bytes[offset], value = bytes[offset + 1]
                    guard selector >> 4 <= 1, selector & 15 <= 3 else { throw JLIError.invalidJPEGData }
                    // Lossless scans have no AC conditioning; a class 1 entry is read and not used.
                    guard selector >> 4 == 0 else { continue }
                    guard value & 15 <= value >> 4 else { throw JLIError.invalidJPEGData }
                    conditioning[Int(selector & 15)] = (Int(value & 15), Int(value >> 4))
                }
            case 0xDD:
                guard length == 4 else { throw JLIError.invalidJPEGData }
                restartInterval = Int(bytes[start]) << 8 | Int(bytes[start + 1])
            case 0xDA:
                guard !componentIdentifiers.isEmpty, length >= 6 else { throw JLIError.invalidJPEGData }
                let count = Int(bytes[start])
                guard (1...4).contains(count), length == 6 + count * 2 else { throw JLIError.invalidJPEGData }
                var scan: [(component: Int, table: Int)] = []
                for item in 0..<count {
                    let table = Int(bytes[start + 2 + item * 2] >> 4)
                    guard let component = componentIdentifiers.firstIndex(of: bytes[start + 1 + item * 2]),
                          decoded.insert(component).inserted, table <= 3 else { throw JLIError.invalidJPEGData }
                    scan.append((component, table))
                }
                let predictor = Int(bytes[end - 3]), pointTransform = Int(bytes[end - 1] & 15)
                guard (1...7).contains(predictor), bytes[end - 2] == 0, bytes[end - 1] >> 4 == 0, pointTransform < precision else {
                    throw JLIError.invalidJPEGData
                }
                // H.1.1: a restart interval is a whole number of lines; the prediction restarts at a line start.
                guard restartInterval.isMultiple(of: width) else {
                    throw JLIError.unsupportedJPEGFeature("lossless restart interval that is not a whole number of lines")
                }
                // The entropy-coded segment runs to the next marker that is neither a stuffed byte nor RSTn.
                var scanEnd = end
                while scanEnd < bytes.count {
                    if bytes[scanEnd] == 0xFF, scanEnd + 1 < bytes.count {
                        let next = bytes[scanEnd + 1]
                        if next != 0, next != 0xFF, !(0xD0...0xD7).contains(next) { break }
                    }
                    scanEnd += 1
                }
                try Self.decodeScan(Array(bytes[end..<scanEnd]), components: scan, conditioning: conditioning, predictor: predictor,
                                    initial: 1 << (precision - pointTransform - 1), restartRows: restartInterval / width,
                                    width: width, height: height, planes: &planes)
                for item in scan { shifts[item.component] = pointTransform }
                index = scanEnd
            default:
                break
            }
        }
        guard !componentIdentifiers.isEmpty, decoded.count == componentIdentifiers.count else {
            throw JLIError.decodingFailed("Lossless arithmetic scans do not cover every frame component")
        }

        let count = planes.count
        var samples = [UInt16](repeating: 0, count: width * height * count)
        for component in 0..<count {
            let shift = UInt16(shifts[component])
            planes[component].withUnsafeBufferPointer { plane in
                for pixel in 0..<plane.count { samples[pixel * count + component] = plane[pixel] << shift }
            }
        }
        return Frame(width: width, height: height, precision: precision, componentCount: count, samples: samples)
    }

    /// One scan. Statistics per DC table selector (B.2.3): 25 contexts of four bins (S0, SS, SP, SN), then the
    /// X and M bins of the low and the high magnitude sets, fifteen each (H.1.2.3 with F.1.4.4.1).
    private static func decodeScan(_ entropy: [UInt8], components: [(component: Int, table: Int)],
                                   conditioning: [(lower: Int, upper: Int)], predictor: Int, initial: Int, restartRows: Int,
                                   width: Int, height: Int, planes: inout [[UInt16]]) throws {
        let areaSize = 160
        var coder = ArithmeticDecoder(entropy)
        var statistics = [UInt8](repeating: 0, count: 4 * areaSize)
        var left = [Int](repeating: 0, count: components.count)
        var above = [[Int]](repeating: [Int](repeating: 0, count: width), count: components.count)
        var firstRow = 0
        var restartIndex = 0

        func category(_ difference: Int, _ bounds: (lower: Int, upper: Int)) -> Int {
            let magnitude = abs(difference)
            if magnitude <= ((1 << bounds.lower) >> 1) { return 0 }
            if magnitude <= (1 << bounds.upper) { return difference < 0 ? -1 : 1 }
            return difference < 0 ? -2 : 2
        }

        for y in 0..<height {
            if restartRows > 0, y > 0, y.isMultiple(of: restartRows) {
                try coder.restart(expecting: restartIndex)
                restartIndex += 1
                for bin in statistics.indices { statistics[bin] = 0 }
                for item in above.indices {
                    for x in 0..<width { above[item][x] = 0 }
                }
                firstRow = y
            }
            for item in left.indices { left[item] = 0 }
            let row = y * width
            for x in 0..<width {
                for (item, selector) in components.enumerated() {
                    let bounds = conditioning[selector.table]
                    let area = selector.table * areaSize
                    let db = above[item][x]
                    let context = area + ((category(left[item], bounds) + 2) * 5 + category(db, bounds) + 2) * 4
                    var difference = 0
                    if coder.decode(&statistics, context) != 0 {
                        let negative = coder.decode(&statistics, context + 1) != 0
                        var magnitude = 0
                        if coder.decode(&statistics, context + (negative ? 3 : 2)) != 0 {
                            let base = area + (abs(db) > (1 << bounds.upper) ? 130 : 100)
                            var bin = 0, bit = 2
                            while coder.decode(&statistics, base + bin) != 0 {
                                bit <<= 1
                                bin += 1
                                guard bin < 15 else { throw JLIError.decodingFailed("Lossless arithmetic magnitude overflows") }
                            }
                            bit >>= 1
                            magnitude = bit
                            bit >>= 1
                            while bit != 0 {
                                if coder.decode(&statistics, base + 15 + bin) != 0 { magnitude |= bit }
                                bit >>= 1
                            }
                        }
                        difference = negative ? -magnitude - 1 : magnitude + 1
                    }
                    // H.1.2.1: the first line predicts from the left (the scan start from 2^(P-Pt-1)), the first
                    // column from above, every other sample with the selected predictor.
                    let prediction: Int = planes[selector.component].withUnsafeBufferPointer { plane in
                        if y == firstRow { return x == 0 ? initial : Int(plane[row + x - 1]) }
                        if x == 0 { return Int(plane[row - width]) }
                        let a = Int(plane[row + x - 1]), b = Int(plane[row + x - width]), c = Int(plane[row + x - width - 1])
                        switch predictor {
                        case 1: return a
                        case 2: return b
                        case 3: return c
                        case 4: return a + b - c
                        case 5: return a + ((b - c) >> 1)
                        case 6: return b + ((a - c) >> 1)
                        default: return (a + b) >> 1
                        }
                    }
                    planes[selector.component][row + x] = UInt16(truncatingIfNeeded: prediction + difference)
                    left[item] = difference
                    above[item][x] = difference
                }
            }
        }
    }
}
