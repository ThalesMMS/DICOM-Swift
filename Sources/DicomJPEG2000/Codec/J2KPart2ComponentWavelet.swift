//
//  J2KPart2ComponentWavelet.swift
//  DicomJPEG2000
//
//  The wavelet-based multiple component transformation of ISO/IEC 15444-2 | ITU-T T.801 Annex J
//  (J.3.2): a one-dimensional inverse discrete wavelet transformation across the components of a
//  collection, with the Part 1 Annex F filters — the reversible 5-3 and the irreversible 9-7 — on
//  the interval [origin, origin + count) of the component axis. Issue #3396.
//
//  Ported from DcmSwift 2.x (Sources/DcmSwift/Imaging/Codecs/JPEG2000/JPEG2000ComponentTransform.swift,
//  the `.wavelet` operation and `WaveletBuffers`), MIT License:
//
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy of this software
//  and associated documentation files (the "Software"), to deal in the Software without
//  restriction, including without limitation the rights to use, copy, modify, merge, publish,
//  distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
//  Software is furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all copies or
//  substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
//  BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
//  NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
//  DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//
//  The port works on whole component planes instead of one location at a time: a lifting step is
//  one pass over three planes, and the symmetric extension (F.3.7) is the mirrored index of the
//  neighbouring plane.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The inverse one-dimensional wavelet transformation across the components of a collection (T.801 J.3.2).
///
/// The input planes are the subbands in the order the collection lists them: the lowest band (N_L L), then the
/// high bands from the deepest level (N_L H) down to level 1. The component axis is the interval
/// [origin, origin + count); at every level the even positions hold the low band and the odd ones the high band.
enum J2KPart2ComponentWavelet {
    /// Decomposition levels a collection may signal.
    static let maximumLevels = 32

    /// Reversible 5-3 synthesis (Part 1 F.3.8.1) of integer planes.
    static func synthesise(_ bands: [[Int64]], levels: Int, origin: Int) -> [[Int64]] {
        interleaved(bands, levels: levels, origin: origin) { signal, first in
            guard signal.count > 1 else {
                // A single sample at an odd position was doubled by the analysis (F.3.6).
                if signal.count == 1, first & 1 != 0 { scale(&signal, 0) { $0 >> 1 } }
                return
            }
            for position in signal.indices where (first + position) & 1 == 0 {
                lift(&signal, position) { value, left, right in value &- ((left &+ right &+ 2) >> 2) }
            }
            for position in signal.indices where (first + position) & 1 != 0 {
                lift(&signal, position) { value, left, right in value &+ ((left &+ right) >> 1) }
            }
        }
    }

    /// Irreversible 9-7 synthesis (Part 1 F.3.8.2, Table F.4) of real planes.
    static func synthesise(_ bands: [[Double]], levels: Int, origin: Int) -> [[Double]] {
        interleaved(bands, levels: levels, origin: origin) { signal, first in
            guard signal.count > 1 else {
                if signal.count == 1, first & 1 != 0 { scale(&signal, 0) { $0 / 2 } }
                return
            }
            for position in signal.indices {
                let factor = (first + position) & 1 == 0 ? scaling : 1 / scaling
                scale(&signal, position) { $0 * factor }
            }
            for (even, factor) in [(true, delta), (false, gamma), (true, beta), (false, alpha)] {
                for position in signal.indices where ((first + position) & 1 == 0) == even {
                    lift(&signal, position) { value, left, right in value - factor * (left + right) }
                }
            }
        }
    }

    // Lifting parameters of the 9-7 filter (Part 1 Table F.4).
    private static let alpha = -1.586134342059924
    private static let beta = -0.052980118572961
    private static let gamma = 0.882911075530934
    private static let delta = 0.443506852043971
    private static let scaling = 1.230174104914001

    /// Rebuilds the component axis level by level: the low band of a level and its high band are interleaved (low
    /// at the even positions) and `filter` runs the synthesis over the planes, whose first position it is given.
    private static func interleaved<Sample>(
        _ bands: [[Sample]], levels: Int, origin: Int, filter: (inout [[Sample]], Int) -> Void
    ) -> [[Sample]] {
        let end = origin + bands.count
        /// Positions of the low band after `level` decompositions (Part 1 Equation B-15 on one axis).
        func lowRange(_ level: Int) -> Range<Int> {
            ceilingDivide(origin, 1 << level)..<ceilingDivide(end, 1 << level)
        }
        /// Positions of the high band of `level`.
        func highRange(_ level: Int) -> Range<Int> {
            let half = 1 << (level - 1)
            return ceilingDivide(origin - half, 1 << level)..<ceilingDivide(end - half, 1 << level)
        }
        var consumed = lowRange(levels).count
        var low = Array(bands[0..<consumed])
        for level in stride(from: levels, to: 0, by: -1) {
            let target = lowRange(level - 1)
            var signal = [[Sample]](repeating: [], count: target.count)
            for (offset, position) in lowRange(level).enumerated() { signal[2 * position - target.lowerBound] = low[offset] }
            for position in highRange(level) {
                signal[2 * position + 1 - target.lowerBound] = bands[consumed]
                consumed += 1
            }
            filter(&signal, target.lowerBound)
            low = signal
        }
        return low
    }

    /// One lifting step on the plane at `position` from its two neighbouring planes, sample by sample; the
    /// neighbours outside the signal are the mirrored ones of the periodic symmetric extension (Part 1 F.3.7).
    @inline(__always)
    private static func lift<Sample>(_ signal: inout [[Sample]], _ position: Int, _ step: (Sample, Sample, Sample) -> Sample) {
        let last = signal.count - 1
        let left = signal[position == 0 ? 1 : position - 1], right = signal[position == last ? last - 1 : position + 1]
        signal[position].withUnsafeMutableBufferPointer { plane in
            for sample in plane.indices { plane[sample] = step(plane[sample], left[sample], right[sample]) }
        }
    }

    @inline(__always)
    private static func scale<Sample>(_ signal: inout [[Sample]], _ position: Int, _ step: (Sample) -> Sample) {
        signal[position].withUnsafeMutableBufferPointer { plane in
            for sample in plane.indices { plane[sample] = step(plane[sample]) }
        }
    }

    private static func ceilingDivide(_ value: Int, _ divisor: Int) -> Int {
        value >= 0 ? (value + divisor - 1) / divisor : -((-value) / divisor)
    }
}
