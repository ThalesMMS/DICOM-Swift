//
//  J2KLossyStepSizeTests.swift
//  DicomCoreTests
//
//  The step the JPEG 2000 and HTJ2K encoder divides a sub-band by is the one the codestream signals: every depth and quality
//  (#3850), deep images at high qualities, images without decomposition levels, components of different depths, tiles, and
//  the combinations the encoder refuses (#3847).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import CryptoKit
@testable import DicomJPEG2000
import Foundation
import XCTest

final class J2KLossyStepSizeTests: XCTestCase {
    // MARK: - Fixtures

    private struct Picture {
        let width: Int
        let height: Int
        /// Bits per sample of each component.
        let precisions: [Int]
        /// One plane per component, unsigned.
        let planes: [[Int]]

        /// Ramps plus deterministic noise over the whole range of the precision.
        init(width: Int, height: Int, precision: Int, components: Int = 1) {
            self.init(width: width, height: height, precisions: Array(repeating: precision, count: components))
        }

        init(width: Int, height: Int, precisions: [Int]) {
            self.width = width
            self.height = height
            self.precisions = precisions
            var state: UInt32 = 3847
            planes = precisions.enumerated().map { component, precision in
                let limit = 1 << precision
                return (0..<(width * height)).map { index in
                    state = state &* 1_664_525 &+ 1_013_904_223
                    let ramp = (index % width) * limit / width / 2 + (index / width) * limit / height / 4
                    return (ramp + Int(state >> 8) % max(1, limit / 8) + component * limit / 16) % limit
                }
            }
        }

        /// Diagonal waves of 32 to 64 pixels over the whole range: the content of the coarsest diagonal band.
        init(diagonalWavesOfPrecision precision: Int, width: Int, height: Int) {
            self.width = width
            self.height = height
            precisions = [precision]
            let amplitude = Double((1 << precision) - 1) / 2
            planes = [(0..<(width * height)).map { index in
                let x = Double(index % width), y = Double(index / width)
                let period = 32 + 32 * x / Double(width)
                return Int((amplitude * (1 + cos(2 * .pi * x / period) * cos(2 * .pi * y / period))).rounded())
            }]
        }

        var image: J2KImage {
            let components = planes.enumerated().map { index, plane in
                let precision = precisions[index]
                return J2KComponent(
                    index: index, bitDepth: precision, width: width, height: height,
                    data: precision > 8
                        ? Data(plane.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) : Data(plane.map(UInt8.init)),
                    sampleByteOrder: precision > 8 ? .littleEndian : nil)
            }
            return J2KImage(width: width, height: height, components: components,
                            colorSpace: planes.count == 3 ? .sRGB : .grayscale)
        }

        /// Largest and root-mean-square difference to a decoded image of the same shape.
        func error(of decoded: J2KImage) -> (peak: Int, rms: Double) {
            var peak = 0, squares = 0.0
            XCTAssertEqual(decoded.components.count, planes.count)
            for (index, plane) in planes.enumerated() {
                let precision = precisions[index]
                let bytes = [UInt8](decoded.components[index].data)
                XCTAssertEqual(bytes.count, plane.count * (precision > 8 ? 2 : 1))
                for index in plane.indices {
                    let value = precision > 8 ? Int(bytes[2 * index]) | Int(bytes[2 * index + 1]) << 8 : Int(bytes[index])
                    let difference = abs(value - plane[index])
                    peak = max(peak, difference)
                    squares += Double(difference * difference)
                }
            }
            return (peak, (squares / Double(planes.count * width * height)).squareRoot())
        }
    }

    /// The configuration of `DicomJ2KSwiftBackend`; a nil quality is a reversible encode.
    private static func configuration(
        highThroughput: Bool, quality: Double?, levels: Int = 5, tile: (width: Int, height: Int) = (0, 0)
    ) -> J2KEncodingConfiguration {
        J2KEncodingConfiguration(
            quality: quality ?? 1, lossless: quality == nil, decompositionLevels: levels, qualityLayers: 1,
            progressionOrder: .lrcp, tileSize: tile,
            bitrateMode: quality.map { .fixedQstep(qstep: max(0.0001, (1 - $0) * 0.05)) } ?? .lossless,
            maxThreads: 0, useHTJ2K: highThroughput, useReversibleFilter: quality == nil)
    }

    private static func encode(_ picture: Picture, _ configuration: J2KEncodingConfiguration) async throws -> Data {
        try await J2KEncoder(encodingConfiguration: configuration).encode(picture.image)
    }

    private static func roundTripError(
        _ picture: Picture, _ configuration: J2KEncodingConfiguration
    ) async throws -> (peak: Int, rms: Double) {
        let codestream = try await encode(picture, configuration)
        return picture.error(of: try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream))
    }

    /// The samples `opj_decompress` reconstructs from a one-component 16-bit codestream.
    private static func openJPEGSamples(_ codestream: Data) throws -> [Int] {
        let tool = "/opt/homebrew/bin/opj_decompress"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool), "opj_decompress is not installed")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("J2KLossyStepSizeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("in.j2k"), output = directory.appendingPathComponent("out.rawl")
        try codestream.write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-i", input.path, "-o", output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let bytes = [UInt8](try Data(contentsOf: output))
        return stride(from: 0, to: bytes.count - 1, by: 2).map { Int(bytes[$0]) | Int(bytes[$0 + 1]) << 8 }
    }

    /// The payload of the QCD segment of the main header, or of the first QCC (0x5D).
    private static func quantizationSegment(_ codestream: Data, marker: UInt8 = 0x5C) -> Data? {
        var cursor = 2
        while cursor + 4 <= codestream.count, codestream[cursor + 1] != 0x90 {
            let length = Int(codestream[cursor + 2]) << 8 | Int(codestream[cursor + 3])
            if codestream[cursor + 1] == marker { return codestream.subdata(in: (cursor + 4)..<(cursor + 2 + length)) }
            cursor += 2 + length
        }
        return nil
    }

    /// Low bytes of the marker codes of the main header, in order.
    private static func mainHeaderMarkers(_ codestream: Data) -> [UInt8] {
        var markers: [UInt8] = []
        var cursor = 2
        while cursor + 4 <= codestream.count, codestream[cursor + 1] != 0x90 {
            markers.append(codestream[cursor + 1])
            cursor += 2 + (Int(codestream[cursor + 2]) << 8 | Int(codestream[cursor + 3]))
        }
        return markers
    }

    // MARK: - The step of the marker

    /// With steps under half a grey level the transform alone never moves a sample, so any error is a step the decoder
    /// did not read: at 16 bits the rounding of the marker cost these images up to 10 grey levels.
    func test_lossyImage_everyQualityReconstructsTheSourceWithTheSignalledSteps() async throws {
        for precision in [8, 12, 16] {
            let diagonal = Picture(diagonalWavesOfPrecision: precision, width: 256, height: 192)
            let pictures = precision == 16 ? [Picture(width: 128, height: 96, precision: precision), diagonal] : [diagonal]
            for picture in pictures {
                for highThroughput in [true, false] {
                    for quality in [0.3, 0.7, 0.8, 0.95] {
                        let error = try await Self.roundTripError(
                            picture, Self.configuration(highThroughput: highThroughput, quality: quality))
                        XCTAssertEqual(error.peak, 0, "\(precision) bits, quality \(quality), HT \(highThroughput)")
                    }
                }
            }
        }
    }

    /// OpenJPEG scales the 9-7 high-pass samples by 1.625732422 instead of 2 / 1.230174105, which costs up to 3 grey
    /// levels at 16 bits whatever the quality.
    func test_deepDiagonalImage_openJPEGErrorStaysTheSameUpToTheHighestQuality() async throws {
        let picture = Picture(diagonalWavesOfPrecision: 16, width: 256, height: 192)
        for quality in [0.9, 0.92, 0.95] {
            let codestream = try await Self.encode(picture, Self.configuration(highThroughput: false, quality: quality))
            let samples = try Self.openJPEGSamples(codestream)
            XCTAssertEqual(samples.count, picture.planes[0].count)
            let peak = zip(samples, picture.planes[0]).map { abs($0 - $1) }.max() ?? .max
            XCTAssertLessThanOrEqual(peak, 3, "quality \(quality)")
        }
    }

    // MARK: - Deep images

    func test_jpeg2000DeepLossyImage_errorDoesNotGrowWithQuality() async throws {
        for precision in [14, 15, 16] {
            let picture = Picture(width: 128, height: 96, precision: precision)
            var previous = Double.infinity
            for quality in [0.9, 0.95, 0.99, 0.9999] {
                let error = try await Self.roundTripError(picture, Self.configuration(highThroughput: false, quality: quality))
                XCTAssertLessThanOrEqual(error.peak, 1 << (precision - 13), "\(precision) bits, quality \(quality)")
                XCTAssertLessThanOrEqual(error.rms, previous + 0.001, "\(precision) bits, quality \(quality)")
                previous = error.rms
            }
        }
    }

    func test_quantizationMarker_deepHighQualityImageStaysWithinThirtyBitPlanes() async throws {
        for highThroughput in [true, false] {
            let deep = try await Self.encode(Picture(width: 128, height: 96, precision: 16),
                                             Self.configuration(highThroughput: highThroughput, quality: 0.99))
            XCTAssertEqual(EncoderPipeline.maximumMagnitudeBitPlanes(qcd: try XCTUnwrap(Self.quantizationSegment(deep))), 30)
            // An image the block coder already took keeps its finer bands: 12 bits at 0.9 needs 28.
            let shallow = try await Self.encode(Picture(width: 128, height: 96, precision: 12),
                                                Self.configuration(highThroughput: highThroughput, quality: 0.9))
            XCTAssertEqual(EncoderPipeline.maximumMagnitudeBitPlanes(qcd: try XCTUnwrap(Self.quantizationSegment(shallow))), 28)
        }
    }

    /// The Annex J transform of a 16-bit collection codes 17-bit components, one exponent further than a single frame.
    func test_part2DeepLossyCollection_decodesCloseToTheSource() async throws {
        let picture = Picture(width: 128, height: 96, precision: 16, components: 3)
        var configuration = Self.configuration(highThroughput: false, quality: 0.9)
        configuration.mctConfiguration = J2KMCTEncodingConfiguration(mode: .arrayBased(try J2KMCTMatrix(
            size: 3, coefficients: [1, 0, 0, -1, 1, 0, 0, -1, 1], precision: .integer)))
        let error = try await Self.roundTripError(picture, configuration)
        XCTAssertLessThanOrEqual(error.peak, 1)
    }

    // MARK: - Images without decomposition levels

    func test_lossyImageWithoutDecompositionLevels_isQuantizedByTheSignalledStep() async throws {
        let pictures = [
            Picture(width: 64, height: 48, precision: 12), Picture(width: 3, height: 3, precision: 12),
            Picture(width: 64, height: 48, precision: 8, components: 3)
        ]
        for highThroughput in [true, false] {
            for picture in pictures {
                let error = try await Self.roundTripError(
                    picture, Self.configuration(highThroughput: highThroughput, quality: 0.9, levels: 0))
                XCTAssertLessThanOrEqual(error.peak, 1, "\(picture.width)x\(picture.height), HT \(highThroughput)")
            }
        }
    }

    // MARK: - Components of different depths

    /// The exponents of the QCD count from the depth of a component, so another depth needs a QCC. The colour transform
    /// is defined on three equal depths only.
    func test_componentsOfDifferentDepths_eachSignalTheirOwnQuantization() async throws {
        for precisions in [[8, 12], [16, 8], [8, 12, 8], [8, 8, 8, 1], [8, 8, 8, 12]] {
            let picture = Picture(width: 128, height: 96, precisions: precisions)
            for highThroughput in [true, false] {
                for quality in [nil, 0.9] as [Double?] {
                    for tile in [(width: 0, height: 0), (width: 96, height: 96)] {
                        let configuration = Self.configuration(highThroughput: highThroughput, quality: quality, tile: tile)
                        let codestream = try await Self.encode(picture, configuration)
                        XCTAssertEqual(Self.mainHeaderMarkers(codestream).count { $0 == 0x5D },
                                       precisions.count { $0 != precisions[0] })
                        let error = picture.error(
                            of: try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream))
                        XCTAssertEqual(error.peak, 0,
                                       "\(precisions), HT \(highThroughput), quality \(quality ?? 1), tile \(tile.width)")
                    }
                }
            }
        }
    }

    /// A constant quality scales the step with the depth: the QCC of the 8-bit component says what its own image would.
    func test_componentsOfDifferentDepths_atConstantQuality_keepTheStepsOfTheirDepth() async throws {
        let image = Picture(width: 128, height: 96, precisions: [16, 8]).image
        var configuration = Self.configuration(highThroughput: false, quality: 0.95)
        configuration.bitrateMode = .constantQuality
        let encoder = J2KEncoder(encodingConfiguration: configuration)
        let both = try await encoder.encode(image)
        let shallow = try await encoder.encode(
            J2KImage(width: 128, height: 96, components: [image.components[1]], colorSpace: .grayscale))
        XCTAssertEqual(try XCTUnwrap(Self.quantizationSegment(both, marker: 0x5D)),
                       Data([1]) + (try XCTUnwrap(Self.quantizationSegment(shallow))))
    }

    /// An HT code-block cannot be truncated, so the whole image is coded and the step alone sets the quality: each band is
    /// quantized by the base step over its norm, which bounds the error of the samples by about that step.
    func test_highThroughputAtConstantQuality_keepsEveryCodeBlock() async throws {
        for picture in [Picture(width: 256, height: 192, precision: 8), Picture(width: 256, height: 192, precision: 12),
                        Picture(width: 256, height: 192, precision: 16), Picture(width: 256, height: 192, precision: 8, components: 3)] {
            for quality in [0.1, 0.3, 0.5, 0.7, 0.9] {
                for tile in [(width: 0, height: 0), (width: 128, height: 128)] {
                    var configuration = Self.configuration(highThroughput: true, quality: quality, tile: tile)
                    configuration.bitrateMode = .constantQuality
                    let error = try await Self.roundTripError(picture, configuration)
                    let step = J2KQuantizationParameters.fromQuality(quality, bitDepth: picture.precisions[0]).baseStepSize
                    XCTAssertLessThanOrEqual(
                        error.rms, 2 * step,
                        "\(picture.precisions[0]) bits x\(picture.planes.count), quality \(quality), tile \(tile.width)")
                }
            }
        }
    }

    /// Above 0.75 the quality of an 8-bit image and up to 0.90 that of a 12-bit one is the base step unscaled.
    func test_highThroughputAtConstantQuality_equalsTheFixedStepOfThatQuality() async throws {
        for precision in [8, 12] {
            let picture = Picture(width: 256, height: 192, precision: precision)
            var configuration = Self.configuration(highThroughput: true, quality: 0.8)
            configuration.bitrateMode = .constantQuality
            let constantQuality = try await Self.encode(picture, configuration)
            configuration.bitrateMode = .fixedQstep(
                qstep: J2KQuantizationParameters.fromQuality(0.8, bitDepth: precision).baseStepSize)
            let fixedStep = try await Self.encode(picture, configuration)
            XCTAssertEqual(constantQuality, fixedStep, "\(precision) bits")
        }
    }

    // MARK: - Tiles

    func test_losslessTilesOffTheCodeBlockGrid_decodeExactly() async throws {
        let picture = Picture(width: 256, height: 160, precision: 12)
        for highThroughput in [true, false] {
            for tile in [(width: 96, height: 96), (width: 100, height: 70), (width: 51, height: 77)] {
                let error = try await Self.roundTripError(
                    picture, Self.configuration(highThroughput: highThroughput, quality: nil, tile: tile))
                XCTAssertEqual(error.peak, 0, "\(tile.width)x\(tile.height), HT \(highThroughput)")
            }
        }
    }

    /// Every tile is quantized by the steps of the one QCD, whatever its own content.
    func test_lossyTiles_shareTheStepsOfTheMainHeader() async throws {
        let picture = Picture(width: 256, height: 160, precision: 12)
        for highThroughput in [true, false] {
            let error = try await Self.roundTripError(
                picture, Self.configuration(highThroughput: highThroughput, quality: 0.9, tile: (96, 96)))
            XCTAssertLessThanOrEqual(error.peak, 1, "HT \(highThroughput)")
        }
    }

    // MARK: - Refusals

    func test_htBlockBeyondThirtyBitPlanes_throwsAnEncodingError() async throws {
        XCTAssertNoThrow(try HTBlockEncoderConformant.encode(coefficients: [2, 0, 0, 0], width: 2, height: 2, missingMSBs: 29))
        XCTAssertThrowsError(
            try HTBlockEncoderConformant.encode(coefficients: [2, 0, 0, 0], width: 2, height: 2, missingMSBs: 30)
        ) { error in
            guard case J2KError.encodingError = error else { return XCTFail("\(error)") }
        }

        // The same limit through the encoder: a reversible transform that widens 14-bit samples to 31 bits.
        var configuration = Self.configuration(highThroughput: true, quality: nil)
        configuration.mctConfiguration = J2KMCTEncodingConfiguration(mode: .arrayBased(try J2KMCTMatrix(
            size: 2, coefficients: [1, 0, 65_536, 1], precision: .integer)))
        do {
            _ = try await Self.encode(Picture(width: 32, height: 32, precision: 14, components: 2), configuration)
            XCTFail("31-bit coefficients have no HT code-block")
        } catch J2KError.encodingError {}
    }

    func test_samplesAboveSixteenBits_areRefusedInsteadOfEncodedAsZeros() async throws {
        let component = J2KComponent(index: 0, bitDepth: 24, width: 8, height: 8, data: Data(repeating: 0x40, count: 8 * 8 * 4))
        let image = J2KImage(width: 8, height: 8, components: [component], colorSpace: .grayscale)
        do {
            _ = try await J2KEncoder(encodingConfiguration: Self.configuration(highThroughput: false, quality: nil)).encode(image)
            XCTFail("24-bit samples are not read")
        } catch J2KError.unsupportedFeature {}
    }

    /// No marker segment names the kernel, so a codestream coded with one decodes to another image, lossless included.
    func test_arbitraryWaveletKernel_isRefusedInsteadOfWrittenAsAPart1Wavelet() async throws {
        let picture = Picture(width: 64, height: 64, precision: 12)
        let kernels: [J2KWaveletKernelConfiguration] = [
            .arbitrary(kernel: J2KWaveletKernelLibrary.haar), .arbitrary(kernel: J2KWaveletKernelLibrary.cdf97),
            .perTileComponent(kernelMap: [.init(tileIndex: 0, componentIndex: 0): J2KWaveletKernelLibrary.haar])
        ]
        for kernel in kernels {
            for highThroughput in [true, false] {
                for quality in [nil, 0.9] as [Double?] {
                    var configuration = Self.configuration(highThroughput: highThroughput, quality: quality)
                    configuration.waveletKernelConfiguration = kernel
                    do {
                        _ = try await Self.encode(picture, configuration)
                        XCTFail("no decoder can undo \(kernel)")
                    } catch J2KError.notImplemented {}
                }
            }
        }
    }

    /// Only the array-based transformation of a whole image has its marker segments written; the others gave a codestream
    /// whose components no decoder could bring back.
    func test_componentTransformationWithoutMarkerSegments_isRefused() async throws {
        let picture = Picture(width: 128, height: 96, precision: 12, components: 3)
        let matrix = try J2KMCTMatrix(size: 3, coefficients: [1, 0, 0, -1, 1, 0, 0, -1, 1], precision: .integer)
        let chain = try J2KDependencyChain(componentCount: 3, dependencies: [
            .init(outputComponent: 1, dependencies: [(0, 1.0)])
        ])
        let hierarchy = try J2KHierarchicalTransform(stages: [chain], totalComponents: 3)
        let whole = (width: 0, height: 0), tiled = (width: 64, height: 64)
        let refused: [(name: String, transformation: J2KMCTEncodingConfiguration, tile: (width: Int, height: Int))] = [
            ("dependency chain", .init(mode: .dependency(.init(transform: .chain(chain)))), whole),
            ("hierarchical dependency", .init(mode: .dependency(.init(transform: .hierarchical(hierarchy)))), whole),
            ("adaptive", .init(mode: .adaptive(candidates: [matrix], selectionCriteria: .correlation)), whole),
            ("per tile, one tile", .init(perTileMCT: [0: matrix]), whole),
            ("per tile", .init(perTileMCT: [1: matrix]), tiled),
            ("array over tiles", .init(mode: .arrayBased(matrix)), tiled)
        ]
        func assertRefused(_ configuration: J2KEncodingConfiguration, _ name: String) async throws {
            do {
                _ = try await Self.encode(picture, configuration)
                XCTFail("\(name) was encoded")
            } catch J2KError.notImplemented {}
        }
        for entry in refused {
            for highThroughput in [true, false] {
                for quality in [nil, 0.9] as [Double?] {
                    var configuration = Self.configuration(highThroughput: highThroughput, quality: quality, tile: entry.tile)
                    configuration.mctConfiguration = entry.transformation
                    try await assertRefused(configuration, entry.name)
                }
            }
        }

        var strict = Self.configuration(highThroughput: true, quality: 0.9)
        strict.mctConfiguration = .init(mode: .arrayBased(matrix))
        strict.bitrateMode = .constantBitrateStrict(bitsPerPixel: 2)
        try await assertRefused(strict, "array at a strict bit rate")

        var array = Self.configuration(highThroughput: false, quality: nil)
        array.mctConfiguration = .init(mode: .arrayBased(matrix))
        let error = try await Self.roundTripError(picture, array)
        XCTAssertEqual(error.peak, 0)
    }

    // MARK: - Reversible output

    /// Digests of the codestreams written before the lossy steps changed.
    func test_losslessCodestreams_keepTheirBytes() async throws {
        let expected: [(highThroughput: Bool, precision: Int, components: Int, digest: String)] = [
            (true, 12, 1, "dcbe25f2c9d3d0663a011483545e048c09a360139b36fc0a0d4db6374bc85bc9"),
            (true, 16, 1, "3f5a5b3338ce96a9aed55679eb021d8ccdb527b99511deebcfe80816569d9c04"),
            (true, 8, 3, "32d74a2c3f5979c9b0a28a71f0ea4757c308cc606078c140dfd91d7555a9b5a8"),
            (false, 16, 1, "d97d54678abf2b5673b80a9195f6329afd56a07f12e4e1bd0d079bce78795b29")
        ]
        for entry in expected {
            let picture = Picture(width: 128, height: 96, precision: entry.precision, components: entry.components)
            let codestream = try await Self.encode(
                picture, Self.configuration(highThroughput: entry.highThroughput, quality: nil))
            XCTAssertEqual(SHA256.hash(data: codestream).map { String(format: "%02x", $0) }.joined(), entry.digest,
                           "HT \(entry.highThroughput), \(entry.precision) bits, \(entry.components) components")
        }
    }
}
