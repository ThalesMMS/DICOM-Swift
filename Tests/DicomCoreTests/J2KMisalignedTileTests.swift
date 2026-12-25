//
//  J2KMisalignedTileTests.swift
//  DicomCoreTests
//
//  JPEG 2000 tiles and images that start at an odd coordinate of some resolution level, where the
//  highpass band comes first (ISO/IEC 15444-1 | ITU-T T.800 F.3): the irreversible 9/7 inverse against a
//  forward transform written from the standard, and stored OpenJPEG and OpenJPH codestreams against their
//  source and against `opj_decompress` (#3848).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import CryptoKit
import Foundation
import XCTest
@testable import DicomJPEG2000

/// Tiles and images that start at an odd coordinate of some resolution level (#3848).
final class J2KMisalignedTileTests: XCTestCase {
    private typealias Fixtures = J2KMisalignedTileFixtures

    // MARK: - Inverse 9/7 against the forward transform of T.800 F.4.8

    func test_inverse97_atEvenAndOddOrigins_rebuildsSignalsOfEveryLength() throws {
        for origin in [0, 1, 6, 75] {
            for length in 1...9 {
                let signal = (0..<length).map { Double(($0 * 37 + origin * 11 + 5) % 100) }
                let bands = Self.forward97(signal, origin: origin)
                let rebuilt = try J2KDWT1D.inverseTransform97(lowpass: bands.low, highpass: bands.high, origin: origin)
                Self.assertEqual([rebuilt], [signal], "length \(length) at \(origin)")
            }
        }
    }

    func test_inverse97TwoDimensions_atEvenAndOddOrigins_rebuildsImagesOfEverySize() throws {
        for (originX, originY) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
            for height in 1...5 {
                for width in 1...5 {
                    let image = (0..<height).map { y in (0..<width).map { x in Double((x * 37 + y * 53 + 7) % 100) } }
                    let rows = image.map { Self.forward97($0, origin: originX) }
                    let (ll, lh) = Self.forward97Columns(rows.map(\.low), origin: originY)
                    let (hl, hh) = Self.forward97Columns(rows.map(\.high), origin: originY)
                    let rebuilt = try J2KDWT2D.inverseTransform97(ll: ll, lh: lh, hl: hl, hh: hh, originX: originX, originY: originY)
                    Self.assertEqual(rebuilt, image, "\(width)x\(height) at (\(originX), \(originY))")
                }
            }
        }
    }

    /// The band that is longer tells where the signal starts, so the other parity is refused instead of read past
    /// the end of the shorter band.
    func test_inverse97_withTheLongerBandOfTheOtherParity_isRefused() throws {
        let two = [1.0, 2], three = [1.0, 2, 3]
        XCTAssertThrowsError(try J2KDWT1D.inverseTransform97(lowpass: two, highpass: three))
        XCTAssertThrowsError(try J2KDWT1D.inverseTransform97(lowpass: three, highpass: two, origin: 1))
        XCTAssertEqual(try J2KDWT1D.inverseTransform97(lowpass: two, highpass: three, origin: 1).count, 5)
    }

    /// These inverses start at an even coordinate: only the lowpass band may be a sample longer.
    func test_inversesWithoutAnOrigin_refuseAHighpassBandLongerThanTheLowpassBand() throws {
        let filters: [J2KDWT1D.Filter] = [.reversible53, .irreversible97, .custom(.leGall53), .custom(.cdf97)]
        let boundaries: [J2KDWT1D.BoundaryExtension] = [.symmetric, .periodic, .zeroPadding]
        for filter in filters {
            for boundary in boundaries {
                XCTAssertThrowsError(try J2KDWT1D.inverseTransform(lowpass: [1, 2], highpass: [1, 2, 3], filter: filter,
                                                                   boundaryExtension: boundary), "\(filter), \(boundary)")
                XCTAssertEqual(try J2KDWT1D.inverseTransform(lowpass: [1, 2, 3], highpass: [1, 2], filter: filter,
                                                             boundaryExtension: boundary).count, 5, "\(filter), \(boundary)")
            }
        }
        for kernel in [J2KWaveletKernelLibrary.haar, J2KWaveletKernelLibrary.leGall53, J2KWaveletKernelLibrary.cdf97] {
            let transform = J2KArbitraryWaveletTransform(kernel: kernel)
            XCTAssertThrowsError(try transform.inverseTransform1D(lowpass: [1, 2], highpass: [1, 2, 3]), kernel.name)
            XCTAssertEqual(try transform.inverseTransform1D(lowpass: [1, 2, 3], highpass: [1, 2]).count, 5, kernel.name)
        }
    }

    // MARK: - Stored codestreams

    /// OpenJPEG reads each of these within one code of this decoder and within two codes of the source.
    func test_irreversibleMisalignedTilesAndOffsets_decodeWithinTwoCodesOfTheSource() async throws {
        let cases: [(name: String, codestream: Data, width: Int, height: Int, bits: Int)] = [
            ("300x300 tiles", Fixtures.tiles300x300, 310, 310, 8),
            ("33x47 tiles", Fixtures.tiles33x47, 110, 100, 8),
            ("image offset (1, 0)", Fixtures.offsetX, 64, 48, 8),
            ("image offset (0, 1)", Fixtures.offsetY, 63, 48, 8),
            ("image offset (3, 5) in 32x32 tiles", Fixtures.offsetXYTiled, 61, 53, 8),
            ("12 bits, image offset (1, 1) in 17x19 tiles", Fixtures.offsetTiled12Bit, 41, 37, 12),
            ("16 bits, image offset (1, 1) in 17x19 tiles", Fixtures.offsetTiled16Bit, 41, 37, 16),
            ("HTJ2K, image offset (3, 1) in 33x47 tiles", Fixtures.htOffsetTiled, 53, 41, 8),
            ("HTJ2K, tiles and bands of one sample", Fixtures.htOneSampleTiles, 9, 9, 8)
        ]
        for item in cases {
            let image = try await Self.decoder.decode(item.codestream)
            XCTAssertEqual([image.width, image.height, image.components[0].bitDepth], [item.width, item.height, item.bits], item.name)
            Self.assertClose(Self.samples(image.components[0]), Self.source(width: item.width, height: item.height, bits: item.bits),
                             within: 2, item.name)
        }
    }

    func test_irreversibleMisalignedTiles_atReducedResolution_matchOpenJPEG() async throws {
        let cases: [(name: String, codestream: Data, reference: Data, width: Int, height: Int)] = [
            ("33x47 tiles", Fixtures.tiles33x47, Fixtures.tiles33x47Reduced2, 28, 25),
            ("image offset (3, 5) in 32x32 tiles", Fixtures.offsetXYTiled, Fixtures.offsetXYTiledReduced2, 15, 13)
        ]
        for item in cases {
            // Three decomposition levels: resolution level 1 is two below the full image.
            let image = try await Self.decoder.decodePartial(item.codestream, options: J2KPartialDecodingOptions(maxResolutionLevel: 1))
            XCTAssertEqual([image.width, image.height], [item.width, item.height], item.name)
            Self.assertClose(Self.samples(image.components[0]), item.reference.map(Int.init), within: 2, item.name)
        }
    }

    func test_irreversibleMisalignedTiles_regionEqualsTheCropOfTheFullImage() async throws {
        for (codestream, width, height) in [(Fixtures.tiles33x47, 110, 100), (Fixtures.offsetXYTiled, 61, 53)] {
            let full = try await Self.samples(Self.decoder.decode(codestream).components[0])
            for region in [J2KRegion(x: 0, y: 0, width: width, height: height), J2KRegion(x: 29, y: 26, width: 17, height: 23),
                           J2KRegion(x: width - 1, y: height - 1, width: 1, height: 1)] {
                let image = try await Self.decoder.decodePartial(codestream, options: J2KPartialDecodingOptions(region: region))
                let crop = (region.y..<(region.y + region.height)).flatMap { y in
                    full[(y * width + region.x)..<(y * width + region.x + region.width)]
                }
                XCTAssertEqual(Self.samples(image.components[0]), crop, "\(region) of \(width)x\(height)")
            }
        }
    }

    /// The digests are those of the pixels decoded before #3848.
    func test_irreversibleAlignedTilesAndSingleTile_keepTheirPixels() async throws {
        for (codestream, digest) in [
            (Fixtures.alignedTiles, "0e7e32b33c2b126d5f6f7cc62fce84da720a5686bd806179fa9f58d739bca62f"),
            (Fixtures.singleTile, "a26b5981475384db4981d42d6c46de8d746542f2615b658b8b2266a5f6ca97d9")
        ] {
            let pixels = try await Self.decoder.decode(codestream).components[0].data
            XCTAssertEqual(SHA256.hash(data: pixels).map { String(format: "%02x", $0) }.joined(), digest)
        }
    }

    // MARK: - Geometry shared with the reversible 5/3

    /// Five decomposition levels over tile sizes that are not multiples of 32: the last tile, 3 to 12 samples wide or
    /// high, has no sample in some bands of the deepest levels (#3852).
    func test_lastTileWithoutSamplesAtTheDeepestLevels_matchesOpenJPEG() async throws {
        for tile in Fixtures.deepTiles {
            let name = "\(tile.width)x\(tile.height) in \(tile.tileWidth)x\(tile.tileHeight)"
            for codestream in [tile.reversible, tile.irreversible] {
                // The number of decomposition levels follows Scod, SGcod and the marker length in COD.
                let cod = try XCTUnwrap(codestream.range(of: Data([0xFF, 0x52])))
                XCTAssertEqual(codestream[cod.upperBound + 7], 5, name)
            }
            let reversible = try await Self.decoder.decode(tile.reversible)
            XCTAssertEqual([reversible.width, reversible.height], [tile.width, tile.height], name)
            XCTAssertEqual(SHA256.hash(data: reversible.components[0].data).map { String(format: "%02x", $0) }.joined(),
                           tile.reversibleDigest, name)

            let irreversible = Self.samples(try await Self.decoder.decode(tile.irreversible).components[0])
            XCTAssertEqual(irreversible.count, tile.width * tile.height, name)
            let left = (tile.width - 1) / tile.tileWidth * tile.tileWidth
            let top = (tile.height - 1) / tile.tileHeight * tile.tileHeight
            let last = (top..<tile.height).flatMap { y in irreversible[(y * tile.width + left)..<((y + 1) * tile.width)] }
            Self.assertClose(last, tile.irreversibleLastTile.map(Int.init), within: 1, name)
        }
    }

    /// A tile of one column or one row at coordinate 5 has no sample at the second level; the inverse 5/3 keeps the
    /// other dimension of its empty bands (#3852).
    func test_inverse53WithoutSamplesInOneDirection_keepsTheOther() async throws {
        let transform = J2KDWT2DOptimizer()
        let column = try await transform.inverseTransformMultiLevel53(
            ll: [], llW: 0, llH: 1,
            subbands: [(lh: [], lhW: 0, lhH: 1, hl: [], hlW: 0, hlH: 1, hh: [], hhW: 0, hhH: 1),
                       (lh: [], lhW: 0, lhH: 2, hl: [10, 20], hlW: 1, hlH: 2, hh: [0, 0], hhW: 1, hhH: 2)],
            tileOriginX: 5, tileOriginY: 0)
        XCTAssertEqual([column.width, column.height], [1, 4])
        XCTAssertEqual(column.data, [5, 7, 10, 10])
        let row = try await transform.inverseTransformMultiLevel53(
            ll: [], llW: 1, llH: 0,
            subbands: [(lh: [], lhW: 1, lhH: 0, hl: [], hlW: 1, hlH: 0, hh: [], hhW: 1, hhH: 0),
                       (lh: [10, 20], lhW: 2, lhH: 1, hl: [], hlW: 2, hlH: 0, hh: [0, 0], hhW: 2, hhH: 1)],
            tileOriginX: 0, tileOriginY: 5)
        XCTAssertEqual([row.width, row.height], [4, 1])
        XCTAssertEqual(row.data, [5, 7, 10, 10])
    }

    func test_reversibleTileOfOneSample_withoutSamplesAtDeepLevels_decodesExactly() async throws {
        let image = try await Self.decoder.decode(Fixtures.reversibleNarrowTile)
        XCTAssertEqual(Self.samples(image.components[0]), Self.source(width: 37, height: 35, bits: 8))
    }

    func test_reversibleImageOffset_atReducedResolution_matchesOpenJPEG() async throws {
        let full = try await Self.decoder.decode(Fixtures.reversibleOffset)
        XCTAssertEqual(Self.samples(full.components[0]), Self.source(width: 37, height: 21, bits: 8))
        // ceil(38 / 2) - ceil(1 / 2) = 18 columns, not ceil(37 / 2) = 19.
        let reduced = try await Self.decoder.decodePartial(Fixtures.reversibleOffset, options: J2KPartialDecodingOptions(maxResolutionLevel: 1))
        XCTAssertEqual([reduced.width, reduced.height], [18, 10])
        XCTAssertEqual(reduced.components[0].data, Fixtures.reversibleOffsetReduced1)
    }

    func test_halvedChroma_inMisalignedTiles_decodesExactly() async throws {
        let image = try await Self.decoder.decode(Fixtures.halvedChromaTiles)
        XCTAssertEqual(image.components.map(\.width), [32, 16, 16])
        XCTAssertEqual(Self.samples(image.components[0]), Self.source(width: 32, height: 20, bits: 8))
        XCTAssertEqual(Self.samples(image.components[1]), (0..<20).flatMap { y in (0..<16).map { x in 60 + 3 * x + y } })
        XCTAssertEqual(Self.samples(image.components[2]), (0..<20).flatMap { y in (0..<16).map { x in 200 - 2 * x - 3 * y } })
    }

    /// Every sample at the DC level leaves no code-block in the packets; the reduced image still has its own size.
    func test_constantImage_atReducedResolution_hasTheReducedSize() async throws {
        let component = J2KComponent(index: 0, bitDepth: 8, signed: false, width: 64, height: 48, data: Data(repeating: 128, count: 64 * 48))
        let codestream = try await J2KEncoder(encodingConfiguration: J2KEncodingConfiguration(
            quality: 1, lossless: true, decompositionLevels: 3)).encode(
                J2KImage(width: 64, height: 48, components: [component], colorSpace: .grayscale))
        let image = try await Self.decoder.decodePartial(codestream, options: J2KPartialDecodingOptions(maxResolutionLevel: 1))
        XCTAssertEqual([image.width, image.height], [16, 12])
        XCTAssertEqual(image.components[0].data, Data(repeating: 128, count: 16 * 12))
    }

    // MARK: - Helpers

    private static let decoder = J2KDecoder(sampleByteOrder: .littleEndian)

    /// The image the fixtures were compressed from.
    private static func source(width: Int, height: Int, bits: Int) -> [Int] {
        (0..<height).flatMap { y in
            (0..<width).map { x in
                let value = 20 + x * x / (width * width / 140 + 1) + y * (height - y) / (height * height / 240 + 1)
                switch bits {
                case 12: return 16 * value + (x + y) / 4
                case 16: return 256 * value + x + y
                default: return value
                }
            }
        }
    }

    /// Bytes up to 8 bits, little-endian words above.
    private static func samples(_ component: J2KComponent) -> [Int] {
        let bytes = [UInt8](component.data)
        if component.bitDepth <= 8 { return bytes.map(Int.init) }
        return stride(from: 0, to: bytes.count - 1, by: 2).map { Int(bytes[$0]) | Int(bytes[$0 + 1]) << 8 }
    }

    /// The 9/7 forward transform by lifting on the symmetrically extended signal; `origin` is the coordinate of the
    /// first sample, and the even coordinates are the lowpass ones. A single sample is doubled at an odd coordinate.
    private static func forward97(_ signal: [Double], origin: Int) -> (low: [Double], high: [Double]) {
        guard signal.count > 1 else { return origin % 2 == 0 ? (signal, []) : ([], signal.map { 2 * $0 }) }
        var x = signal
        let last = signal.count - 1
        func mirrored(_ index: Int) -> Double { x[index < 0 ? -index : index > last ? 2 * last - index : index] }
        for (parity, factor) in [(1, -1.586134342), (0, -0.05298011854), (1, 0.8829110762), (0, 0.4435068522)] {
            for index in x.indices where (origin + index) % 2 == parity {
                x[index] += factor * (mirrored(index - 1) + mirrored(index + 1))
            }
        }
        let gain = 1.230174105
        return (x.indices.filter { (origin + $0) % 2 == 0 }.map { x[$0] / gain },
                x.indices.filter { (origin + $0) % 2 == 1 }.map { x[$0] * gain })
    }

    private static func forward97Columns(_ rows: [[Double]], origin: Int) -> (low: [[Double]], high: [[Double]]) {
        let columns = rows[0].indices.map { column in forward97(rows.map { $0[column] }, origin: origin) }
        let lowCount = rows.indices.filter { (origin + $0) % 2 == 0 }.count
        return ((0..<lowCount).map { row in columns.map { $0.low[row] } },
                (0..<(rows.count - lowCount)).map { row in columns.map { $0.high[row] } })
    }

    private static func assertEqual(_ values: [[Double]], _ expected: [[Double]], _ message: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(values.map(\.count), expected.map(\.count), message, file: file, line: line)
        for (value, other) in zip(values.joined(), expected.joined()) {
            XCTAssertEqual(value, other, accuracy: 1e-9, message, file: file, line: line)
        }
    }

    private static func assertClose(_ values: [Int], _ expected: [Int], within tolerance: Int, _ message: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(values.count, expected.count, message, file: file, line: line)
        let difference = zip(values, expected).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThanOrEqual(difference, tolerance, message, file: file, line: line)
    }
}
