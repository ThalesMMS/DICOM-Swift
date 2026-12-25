//
//  J2KPacketProgressionTests.swift
//  DicomCoreTests
//
//  The packets of a JPEG 2000 tile are produced one at a time (#3739): a short codestream that declares
//  1x1 precincts and 65,535 layers decodes without a list of its packets, and the five progression orders
//  of ISO/IEC 15444-1 | ITU-T T.800 B.12 keep their order. The tile-parts of many tiles are joined without
//  a search over the tiles. Every codestream is built here.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomJPEG2000

/// Packets of a JPEG 2000 tile produced on demand in the five progression orders (#3739).
final class J2KPacketProgressionTests: XCTestCase {
    private static let rpcl: UInt8 = 2

    // MARK: - Headers that declare more packets than the body holds

    /// 262,144 precincts of 65,535 layers over a body of four empty packets: the image is the DC level.
    func test_oneSamplePrecinctsAndManyLayers_decodeToTheFewPacketsPresent() async throws {
        for progression in 0..<UInt8(5) {
            let image = try await J2KDecoder().decode(Self.hostileCodestream(progression: progression))
            XCTAssertEqual([image.width, image.height], [512, 512], "progression \(progression)")
            XCTAssertEqual(image.components[0].data, Data(repeating: 128, count: 512 * 512), "progression \(progression)")
        }
    }

    func test_packetWalk_stopsAtTheFirstRefusedPacket() throws {
        for progression in 0..<UInt8(5) {
            let metadata = try DecoderPipeline().parseCodestream(Self.hostileCodestream(progression: progression)).0
            var packets = 0
            try DecoderPipeline.forEachPacket(metadata: metadata, tileWidth: 512, tileHeight: 512, tileOriginX: 0, tileOriginY: 0,
                                              layers: 65_535) { _ in
                packets += 1
                return packets < 5
            }
            XCTAssertEqual(packets, 5, "progression \(progression)")
        }
    }

    /// The tile of a cancelled task is read without the stages around it, which check cancellation on their own: the
    /// loop over the packets stops, with one layer and with several. In LRCP and RLCP nothing else would notice.
    func test_cancellation_whilePacketsAreProduced_stopsTheTile() async throws {
        for progression in 0..<UInt8(5) {
            for layers in [1, 65_535] {
                let codestream = Self.hostileCodestream(progression: progression, layers: layers)
                let (metadata, tiles) = try DecoderPipeline().parseCodestream(codestream)
                let body = try XCTUnwrap(tiles.first).tileData
                let message = "progression \(progression), \(layers) layers"
                XCTAssertNoThrow(try DecoderPipeline().extractTileData(body, metadata: metadata), message)
                let task = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try DecoderPipeline().extractTileData(body, metadata: metadata).count
                }
                do {
                    _ = try await task.value
                    XCTFail("the packets were read after the cancellation: \(message)")
                } catch { XCTAssertTrue(error is CancellationError, "\(message): \(error)") }
            }
        }
    }

    /// A position-driven order looks for the next precinct over the reference grid, and checks between rows.
    func test_cancellation_betweenRowsOfPositions_stopsTheWalk() async throws {
        let metadata = try DecoderPipeline().parseCodestream(Self.hostileCodestream(progression: Self.rpcl)).0
        let packets = await Task { () -> Int in
            var packets = 0
            do {
                try DecoderPipeline.forEachPacket(metadata: metadata, tileWidth: 512, tileHeight: 512, tileOriginX: 0, tileOriginY: 0,
                                                  layers: 1) { _ in
                    packets += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                }
                return -1
            } catch { return error is CancellationError ? packets : -2 }
        }.value
        XCTAssertEqual(packets, 512, "the packets of the first row")
    }

    func test_qualityIndex_keepsTheTotalsOfTheLayersWithPackets() async throws {
        let codestream = Self.hostileCodestream(progression: Self.rpcl)
        let session = J2KQualityRefinementSession(data: codestream)
        let totals = try await session.index()
        XCTAssertEqual(totals.count, 65_535)
        XCTAssertEqual(Array(totals.prefix(5)), [1, 1, 1, 1, 0])
        let entry = try XCTUnwrap(session.cache.entry(for: .init(tileOriginX: 0, tileOriginY: 0, byteCount: 4)))
        XCTAssertEqual(entry.packetBytesPerLayer, [1, 1, 1, 1])
    }

    // MARK: - Tile-parts

    /// Every tile-part finds its tile without a walk over the tiles before it: 40,000 tile-parts of 20,000 tiles are
    /// read in about the time of 40,000 tile-parts of 500 tiles.
    func test_manyTilesInTileParts_takeTheTimeOfFewTiles() throws {
        let few = Self.codestream(width: 25, height: 20, levels: 0, precincts: nil, tileSize: 1, tileParts: 80)
        let many = Self.codestream(width: 200, height: 100, levels: 0, precincts: nil, tileSize: 1, tileParts: 2)
        let fewTime = try ContinuousClock().measure { _ = try DecoderPipeline().parseCodestream(few) }
        var tiles: [(tileIndex: Int, tileData: Data)] = []
        let manyTime = try ContinuousClock().measure { tiles = try DecoderPipeline().parseCodestream(many).1 }

        XCTAssertEqual(tiles.map(\.tileIndex), Array(0..<20_000))
        XCTAssertTrue(tiles.allSatisfy { $0.tileData == Data([0, 0, 0, 0]) })
        XCTAssertLessThan(manyTime, fewTime * 10)
    }

    /// The tile-parts of four tiles in turns, one of them without packets: each goes to the end of its own tile.
    func test_interleavedTileParts_decodeAsTheTilesInOnePart() async throws {
        let samples = Data((0..<(37 * 29)).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 37 * 11) })
        let component = J2KComponent(index: 0, bitDepth: 8, signed: false, width: 37, height: 29, data: samples)
        let whole = try await J2KEncoder(encodingConfiguration: J2KEncodingConfiguration(
            quality: 1, lossless: true, decompositionLevels: 2, tileSize: (width: 19, height: 17))).encode(
                J2KImage(width: 37, height: 29, components: [component], colorSpace: .grayscale))
        let tiles = try DecoderPipeline().parseCodestream(whole).1
        XCTAssertEqual(tiles.count, 4)
        let firstTile = try XCTUnwrap(whole.firstRange(of: Data([0xFF, 0x90, 0, 10])))
        var divided = Data(whole[..<firstTile.lowerBound])
        for part in 0..<4 {
            for (tile, body) in tiles.reversed() {
                // The third part is empty, as that of a resolution level without samples.
                let cuts = [0, body.count / 5, body.count / 2, body.count / 2, body.count].map { body.startIndex + $0 }
                divided.append(contentsOf: Self.tilePart(part, of: 4, tile: tile, body: [UInt8](body[cuts[part]..<cuts[part + 1]])))
            }
        }
        divided.append(contentsOf: [0xFF, 0xD9])
        let image = try await J2KDecoder().decode(divided)
        XCTAssertEqual(image.components[0].data, samples)
    }

    func test_cancellation_whileTilePartsAreRead_stopsTheParser() async throws {
        let codestream = Self.codestream(width: 8, height: 8, levels: 0, precincts: nil, tileSize: 1, tileParts: 2)
        XCTAssertEqual(try DecoderPipeline().parseCodestream(codestream).1.count, 64)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DecoderPipeline().parseCodestream(codestream).1.count
        }
        do {
            _ = try await task.value
            XCTFail("the tile-parts were read after the cancellation")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    // MARK: - Headers outside T.800

    func test_precinctExponentZero_aboveTheLowestResolutionLevel_isRefused() async throws {
        let allowed = Self.codestream(levels: 1, precincts: [0x00, 0x11])
        let image = try await J2KDecoder().decode(allowed)
        XCTAssertEqual(image.width, 32)
        for precincts: [UInt8] in [[0x00, 0x00], [0x11, 0x01], [0x11, 0x10]] {
            await assertRefused(Self.codestream(levels: 1, precincts: precincts), "COD \(precincts)")
            let coc: [UInt8] = [0xFF, 0x53, 0, 11, 0, 1, 1, 4, 4, 0, 1] + precincts
            await assertRefused(Self.codestream(levels: 1, precincts: nil, segments: coc), "COC \(precincts)")
        }
    }

    /// 2^70 does not fit the integers the level sizes are divided by.
    func test_moreThan32DecompositionLevels_areRefused() async {
        await assertRefused(Self.codestream(levels: 70, precincts: nil), "70 levels")
    }

    // MARK: - HT code-blocks with refinement passes

    /// ISO/IEC 15444-15 gives a code-block with SigProp or MagRef passes a second length, and this decoder reads the
    /// cleanup pass only (issue #3741). The packet headers are written bit by bit: packet and block present, no missing
    /// bit-plane, the number of passes, Lblock 3 and the lengths.
    func test_htBlockWithRefinementPasses_isRefusedAsUnsupported() async throws {
        let cases: [(name: String, layers: Int, passes: Int, body: [UInt8])] = [
            // 1 1 1, 10, 0, 011, 001: two passes, a cleanup of 3 bytes and a refinement of 1.
            ("two passes", 1, 2, [0b1111_0001, 0b1001_0000, 1, 2, 3, 4]),
            // 1 1 1, 1100, 0, 011, 0001: three passes, the refinement length with one more bit.
            ("three passes", 1, 3, [0b1111_1000, 0b0110_0010, 1, 2, 3, 4]),
            ("two passes in the first layer", 2, 2, [0b1111_0001, 0b1001_0000, 1, 2, 3, 4, 0]),
            // 1 1 1, 0, 0, 011 and, in the second layer, 1 1, 0, 0, 001: the refinement comes after the cleanup.
            ("a pass in each layer", 2, 2, [0b1110_0011, 1, 2, 3, 0b1100_0010, 4])
        ]
        for testCase in cases {
            let codestream = Self.codestream(levels: 0, layers: testCase.layers, precincts: nil, blockStyle: 0x40, body: testCase.body)
            do {
                _ = try await J2KDecoder().decode(codestream)
                XCTFail("\(testCase.name) was decoded")
            } catch J2KError.notImplemented(let reason) {
                XCTAssertTrue(reason.contains("\(testCase.passes) coding passes"), "\(testCase.name): \(reason)")
            } catch { XCTFail("\(testCase.name): \(error)") }
        }
    }

    // MARK: - Order of the packets

    /// The packets of a tile away from the grid origin, with subsampled components and a precinct size per level,
    /// against a list sorted by the keys of B.12.1.1 to B.12.1.5.
    func test_packetOrder_followsTheFiveProgressions() throws {
        let components: [(x: UInt8, y: UInt8)] = [(1, 1), (2, 1), (2, 2), (3, 2)]
        for progression in 0..<UInt8(5) {
            let codestream = Self.codestream(width: 128, height: 128, components: components, levels: 2, layers: 2,
                                             progression: progression, precincts: [0x21, 0x23, 0x34])
            let metadata = try DecoderPipeline().parseCodestream(codestream).0
            for (originX, originY, width, height) in [(0, 0, 128, 128), (13, 7, 90, 70), (63, 32, 65, 1)] {
                var packets: [[Int]] = []
                try DecoderPipeline.forEachPacket(metadata: metadata, tileWidth: width, tileHeight: height,
                                                  tileOriginX: originX, tileOriginY: originY, layers: 2) {
                    packets.append([$0.layer, $0.res, $0.comp, $0.py, $0.px])
                    return true
                }
                let expected = Self.sortedPackets(metadata, progression: progression, x: originX, y: originY, width: width, height: height)
                XCTAssertFalse(expected.isEmpty)
                XCTAssertEqual(packets, expected, "progression \(progression), tile \(width)x\(height) at (\(originX), \(originY))")
            }
        }
    }

    private static func sortedPackets(
        _ metadata: CodestreamMetadata, progression: UInt8, x: Int, y: Int, width: Int, height: Int
    ) -> [[Int]] {
        let levels = metadata.configuration.decompositionLevels
        let exponents = metadata.configuration.precinctExponents ?? []
        var packets: [(key: [Int], packet: [Int])] = []
        for (comp, component) in metadata.components.enumerated() {
            let tile = DecoderPipeline.componentTile(component, tileWidth: width, tileHeight: height, tileOriginX: x, tileOriginY: y)
            for res in 0...levels {
                let grid = DecoderPipeline.resolutionPrecinctGrid(
                    tileWidth: tile.width, tileHeight: tile.height, tileOriginX: tile.originX, tileOriginY: tile.originY,
                    levels: levels, resLevel: res, precinctExps: exponents)
                let stepX = component.subsamplingX << (exponents[res].widthExp + levels - res)
                let stepY = component.subsamplingY << (exponents[res].heightExp + levels - res)
                for py in 0..<grid.count.y {
                    for px in 0..<grid.count.x {
                        // The reference-grid position of the first sample of the precinct in the tile.
                        let left = max(x, (grid.first.x + px) * stepX), top = max(y, (grid.first.y + py) * stepY)
                        for layer in 0..<metadata.configuration.qualityLayers {
                            let key: [Int]
                            switch progression {
                            case 0: key = [layer, res, comp, py, px]
                            case 1: key = [res, layer, comp, py, px]
                            case 2: key = [res, top, left, comp, layer]
                            case 3: key = [top, left, comp, res, layer]
                            default: key = [comp, top, left, res, layer]
                            }
                            packets.append((key, [layer, res, comp, py, px]))
                        }
                    }
                }
            }
        }
        return packets.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.packet)
    }

    // MARK: - Codestreams

    private static func hostileCodestream(progression: UInt8, layers: Int = 65_535) -> Data {
        codestream(width: 512, height: 512, levels: 0, layers: layers, progression: progression, precincts: [0x00])
    }

    /// A reversible codestream of 8-bit components where the body of a tile, four empty packets by default, is all in its
    /// first tile-part. The tiles are squares of `tileSize`, which divides the image, or without one the image.
    private static func codestream(
        width: Int = 32, height: Int = 32, components: [(x: UInt8, y: UInt8)] = [(1, 1)], levels: Int, layers: Int = 1,
        progression: UInt8 = 0, precincts: [UInt8]?, segments: [UInt8] = [], tileSize: Int? = nil, tileParts: Int = 1,
        blockStyle: UInt8 = 0, body: [UInt8] = [0, 0, 0, 0]
    ) -> Data {
        let tile = (width: tileSize ?? width, height: tileSize ?? height)
        let siz = word(0) + long(width) + long(height) + long(0) + long(0) + long(tile.width) + long(tile.height) + long(0) + long(0)
            + word(components.count) + components.flatMap { [7, $0.x, $0.y] }
        let cod = [precincts == nil ? 0 : 1, progression] + word(layers) + [0, UInt8(levels), 4, 4, blockStyle, 1] + (precincts ?? [])
        let qcd = [0x40] + [UInt8](repeating: 8 << 3, count: 1 + 3 * levels)
        var codestream = Data([0xFF, 0x4F] + segment(0x51, siz) + segment(0x52, cod) + segment(0x5C, qcd) + segments)
        for part in 0..<tileParts {
            for index in 0..<(width / tile.width * (height / tile.height)) {
                codestream.append(contentsOf: tilePart(part, of: tileParts, tile: index, body: part == 0 ? body : []))
            }
        }
        return codestream + [0xFF, 0xD9]
    }

    private static func tilePart(_ part: Int, of count: Int, tile: Int, body: [UInt8]) -> [UInt8] {
        segment(0x90, word(tile) + long(14 + body.count) + [UInt8(part), UInt8(count)]) + [0xFF, 0x93] + body
    }

    private static func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    private static func long(_ value: Int) -> [UInt8] { word(value >> 16) + word(value) }
    private static func segment(_ code: UInt8, _ body: [UInt8]) -> [UInt8] { [0xFF, code] + word(body.count + 2) + body }

    private func assertRefused(_ codestream: Data, _ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await J2KDecoder().decode(codestream)
            XCTFail("\(message) was accepted", file: file, line: line)
        } catch J2KError.decodingError {
        } catch { XCTFail("\(message): \(error)", file: file, line: line) }
    }
}
