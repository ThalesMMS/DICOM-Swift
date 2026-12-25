//
//  J2KAcceleratedDWTTests.swift
//  DicomCoreTests
//
//  Compares accelerated workspace gathering with scalar wavelet splitting for odd and even signal
//  lengths.
//
//  Thales Matheus Mendonça Santos — September 2026
//

@testable import DicomJPEG2000
import XCTest

final class J2KAcceleratedDWTTests: XCTestCase {
    func test_workspaceGather_matchesScalarSplitForOddAndEvenSignals() {
        for count in [1, 2, 3, 31, 32, 33, 128, 129] {
            let input = (0..<count).map { Float(($0 * 17) % 101) - 50 }
            let expected = scalarTransform(input)
            var actual = [Float](repeating: 0, count: count)
            let workspace = AcceleratedDWT2D.DWTWorkspace(maxSignalLength: count)
            input.withUnsafeBufferPointer { source in
                actual.withUnsafeMutableBufferPointer { destination in
                    AcceleratedDWT2D.forward97_1D(
                        source.baseAddress!, destination.baseAddress!, count: count, workspace: workspace
                    )
                }
            }
            for index in input.indices {
                XCTAssertEqual(actual[index], expected[index], accuracy: 0.0001, "count=\(count), index=\(index)")
            }
        }
    }

    func test_parallelStripsAndRows_matchSerialTransformIncludingPartialChunks() async {
        for (width, height) in [(63, 33), (65, 35), (128, 128), (137, 131)] {
            let input = (0..<(width * height)).map { Float(($0 * 17) % 101) - 50 }
            var columns = input
            for column in 0..<width {
                let transformed = scalarTransform((0..<height).map { input[$0 * width + column] })
                for row in 0..<height { columns[row * width + column] = transformed[row] }
            }
            let actual = await AcceleratedDWT2D.forward2D(data: input, width: width, height: height)
            XCTAssertEqual(actual.ll.count + actual.hl.count + actual.lh.count + actual.hh.count, input.count)
            let lowHeight = (height + 1) / 2
            let lowWidth = (width + 1) / 2
            for row in 0..<height {
                let expected = scalarTransform(Array(columns[(row * width)..<((row + 1) * width)]))
                let bandRow = row < lowHeight ? row : row - lowHeight
                let low = row < lowHeight ? actual.ll : actual.lh
                let high = row < lowHeight ? actual.hl : actual.hh
                for column in 0..<width {
                    let value = column < lowWidth
                        ? low[bandRow * lowWidth + column]
                        : high[bandRow * (width / 2) + column - lowWidth]
                    XCTAssertEqual(value, expected[column], accuracy: 0.001, "\(width)x\(height), (\(column),\(row))")
                }
            }
        }
    }

    /// A tile keeps its image coordinates: at an odd one the first sample of the row or column is a high-pass one.
    func test_forward97_oddOrigin_opensWithTheHighPassBand() {
        for count in [4, 5, 31, 32, 33, 129] {
            for origin in [0, 1, 6, 7] {
                let input = (0..<count).map { Float(($0 * 17) % 101) - 50 }
                var actual = [Float](repeating: 0, count: count)
                AcceleratedDWT2D.forward97_1D(
                    input, &actual, count: count, uOrigin: origin, workspace: .init(maxSignalLength: count))
                let (low, high) = coordinateTransform(input, origin: origin)
                for (index, value) in (low + high).enumerated() {
                    XCTAssertEqual(actual[index], value, accuracy: 0.001, "count=\(count), origin=\(origin), index=\(index)")
                }
            }
        }
    }

    func test_forwardDecomposition97_tileOrigin_placesTheBandsOfEveryLevel() async throws {
        let width = 37, height = 42
        for (originX, originY) in [(0, 0), (101, 63), (100, 71), (33, 64)] {
            let input = (0..<(width * height)).map { Float(($0 * 17) % 101) - 50 }
            let actual = await AcceleratedDWT2D.forwardDecomposition(
                data: input, width: width, height: height, levels: 3, tileOriginX: originX, tileOriginY: originY)
            var rows = (0..<height).map { Array(input[($0 * width)..<(($0 + 1) * width)]) }
            var x = originX, y = originY
            for level in actual.levels {
                let columns = transposed(rows).map { coordinateTransform($0, origin: y) }
                let top = transposed(columns.map(\.low)).map { coordinateTransform($0, origin: x) }
                let bottom = transposed(columns.map(\.high)).map { coordinateTransform($0, origin: x) }
                for (band, expected) in [(level.hl, top.map(\.high)), (level.lh, bottom.map(\.low)), (level.hh, bottom.map(\.high))] {
                    assertEqual(band, expected, "origin (\(originX), \(originY))")
                }
                rows = top.map(\.low)
                (x, y) = ((x + 1) / 2, (y + 1) / 2)
            }
            assertEqual(actual.coarsestLL, rows, "origin (\(originX), \(originY))")
        }
    }

    private func assertEqual(_ band: [Float], _ expected: [[Float]], _ message: String) {
        let values = expected.flatMap { $0 }
        XCTAssertEqual(band.count, values.count, message)
        XCTAssertLessThan(zip(band, values).map { abs($0 - $1) }.max() ?? 0, 0.001, message)
    }

    private func transposed(_ rows: [[Float]]) -> [[Float]] {
        rows[0].indices.map { column in rows.map { $0[column] } }
    }

    /// The 9/7 lifting written on image coordinates (ISO/IEC 15444-1 F.4.8.2): odd ones are high-pass, and a neighbour
    /// past either end is the sample mirrored about that end.
    private func coordinateTransform(_ input: [Float], origin: Int) -> (low: [Float], high: [Float]) {
        var signal = input.map(Double.init)
        let last = signal.count - 1
        for (parity, factor) in [(1, -1.586134342), (0, -0.05298011854), (1, 0.8829110762), (0, 0.4435068522)] {
            for index in signal.indices where (origin + index) % 2 == parity {
                let left = index == 0 ? 1 : index - 1
                let right = index == last ? last - 1 : index + 1
                signal[index] += factor * (signal[left] + signal[right])
            }
        }
        let scale = 1.230174105
        return (signal.indices.filter { (origin + $0) % 2 == 0 }.map { Float(signal[$0] / scale) },
                signal.indices.filter { (origin + $0) % 2 == 1 }.map { Float(signal[$0] * scale) })
    }

    private func scalarTransform(_ input: [Float]) -> [Float] {
        var output = [Float](repeating: 0, count: input.count)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                AcceleratedDWT2D.forward97_1D(source.baseAddress!, destination.baseAddress!, count: input.count)
            }
        }
        return output
    }
}
