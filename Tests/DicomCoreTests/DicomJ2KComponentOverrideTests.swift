//
//  DicomJ2KComponentOverrideTests.swift
//  DicomCoreTests
//
//  Components with their own coding style or quantization in the JPEG 2000 main header (COC and QCC,
//  ISO/IEC 15444-1 | ITU-T T.800 A.6.2 and A.6.5) and irreversible step sizes that follow the depth of
//  the component itself (Equation E-3), issue #3444. The codestreams are stored fixtures assembled from
//  components OpenJPEG coded one at a time, each next to what `opj_decompress` reconstructs from it
//  (`Scripts/conformance/jpeg2000_component_override_corpus.py`); OpenJPEG is not run here.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import CryptoKit
import Foundation
import XCTest
@testable import DicomJPEG2000

/// Main-header COC and QCC segments applied per component, and tile-part ones refused unless they restate the
/// main header (issue #3444).
final class DicomJ2KComponentOverrideTests: XCTestCase {
    private struct Manifest: Decodable {
        struct Fixture: Decodable {
            struct Component: Decodable {
                let precision: Int
            }
            let id: String
            let path: String
            let sha256: String
            let reference: String
            let referenceSHA256: String
            let componentOverrides: [String]
            let referenceIsTheSource: Bool
            let components: [Component]
        }
        let columns: Int
        let rows: Int
        let fixtures: [Fixture]
    }

    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Codestreams/ComponentOverrides")

    private static func manifest() throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    }

    private static func fixture(_ id: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(id + ".j2k"))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The samples of a decoded component: bytes up to 8 bits, little-endian words above.
    private static func samples(_ component: J2KComponent) -> [Int] {
        let bytes = [UInt8](component.data)
        if component.bitDepth <= 8 { return bytes.map(Int.init) }
        return stride(from: 0, to: bytes.count - 1, by: 2).map { Int(bytes[$0]) | Int(bytes[$0 + 1]) << 8 }
    }

    private static func decodedPlanes(_ codestream: Data) async throws -> [[Int]] {
        try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream).components.map(samples)
    }

    private static func maxDifference(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }

    /// The position of the first marker `code` at or after `start`, walking the marker segments of a header.
    private static func segmentRange(of code: UInt8, in codestream: Data, from start: Int = 2) throws -> Range<Int> {
        let bytes = [UInt8](codestream)
        var position = start
        while position + 4 <= bytes.count, bytes[position] == 0xFF, bytes[position + 1] != 0x93 {
            let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            if bytes[position + 1] == code { return position..<(position + 2 + length) }
            position += 2 + length
        }
        throw J2KError.decodingError("marker 0x\(String(code, radix: 16)) not found")
    }

    /// `codestream` with `segment` added to the header of its first tile-part, Psot adjusted.
    private static func addingToFirstTilePartHeader(_ codestream: Data, segment: [UInt8]) throws -> Data {
        let sot = try segmentRange(of: 0x90, in: codestream)
        var bytes = [UInt8](codestream)
        let psot = bytes[(sot.lowerBound + 6)..<(sot.lowerBound + 10)].reduce(0) { $0 << 8 | Int($1) } + segment.count
        bytes.replaceSubrange((sot.lowerBound + 6)..<(sot.lowerBound + 10), with: (0..<4).map { UInt8(psot >> (24 - 8 * $0) & 0xFF) })
        bytes.insert(contentsOf: segment, at: sot.upperBound)
        return Data(bytes)
    }

    private static func segment(_ code: UInt8, _ body: [UInt8]) -> [UInt8] {
        [0xFF, code, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xFF)] + body
    }

    // MARK: - Stored fixtures against the OpenJPEG reconstruction

    /// Every fixture is the file the manifest records and decodes to the stored `opj_decompress` reconstruction:
    /// exactly where the reference is the source (reversible, every packet present), within one code elsewhere.
    func test_storedFixtures_decodeToTheStoredOpenJPEGReconstruction() async throws {
        let manifest = try Self.manifest()
        XCTAssertEqual(manifest.fixtures.count, 12)
        let planeSamples = manifest.columns * manifest.rows
        for fixture in manifest.fixtures {
            let codestream = try Self.fixture(fixture.id)
            let referenceData = try Data(contentsOf: Self.directory.appendingPathComponent(fixture.reference))
            XCTAssertEqual(Self.sha256(codestream), fixture.sha256, fixture.id)
            XCTAssertEqual(Self.sha256(referenceData), fixture.referenceSHA256, fixture.id)
            let referenceBytes = [UInt8](referenceData)
            let reference = stride(from: 0, to: referenceBytes.count, by: 2).map { Int(referenceBytes[$0]) | Int(referenceBytes[$0 + 1]) << 8 }
            XCTAssertEqual(reference.count, fixture.components.count * planeSamples, fixture.id)

            let image: J2KImage
            do { image = try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream) } catch {
                XCTFail("\(fixture.id): \(error)")
                continue
            }
            XCTAssertEqual(image.components.map(\.bitDepth), fixture.components.map(\.precision), fixture.id)
            for (index, component) in image.components.enumerated() {
                let expected = Array(reference[(index * planeSamples)..<((index + 1) * planeSamples)])
                let own = Self.samples(component)
                XCTAssertEqual(own.count, expected.count, "\(fixture.id): component \(index)")
                XCTAssertLessThanOrEqual(Self.maxDifference(own, expected), fixture.referenceIsTheSource ? 0 : 1,
                                         "\(fixture.id): component \(index)")
            }
        }
    }

    /// The fixtures carry the segments their names say, read from the main header by the decoder's own parser.
    func test_storedFixtures_carryTheComponentSegmentsTheManifestRecords() throws {
        let pipeline = DecoderPipeline()
        for fixture in try Self.manifest().fixtures {
            let codestream = try Self.fixture(fixture.id)
            let hasCOC = (try? Self.segmentRange(of: 0x53, in: codestream)) != nil
            let hasQCC = (try? Self.segmentRange(of: 0x5D, in: codestream)) != nil
            XCTAssertEqual(hasCOC, fixture.componentOverrides.contains("COC"), fixture.id)
            XCTAssertEqual(hasQCC, fixture.componentOverrides.contains("QCC"), fixture.id)
            let metadata = try pipeline.parseCodestream(codestream).0
            XCTAssertEqual(!metadata.componentConfigurations.isEmpty, hasCOC, fixture.id)
        }
    }

    // MARK: - Main header

    /// A COC gives its component the decomposition levels, code-block size and style, wavelet and precinct sizes
    /// of the segment; the others keep the COD's.
    func test_mainHeaderCOC_givesTheComponentItsOwnCodingParameters() throws {
        let pipeline = DecoderPipeline()
        let precincts = try pipeline.parseCodestream(Self.fixture("coc-53-levels-blocks-precincts")).0
        XCTAssertEqual(precincts.configuration.decompositionLevels, 4)
        XCTAssertEqual(precincts.configuration(forComponent: 0).codeBlockSize.width, 64)
        XCTAssertNil(precincts.configuration(forComponent: 0).precinctExponents)
        let second = precincts.configuration(forComponent: 1)
        XCTAssertEqual(second.decompositionLevels, 2)
        XCTAssertEqual(second.codeBlockSize.width, 16)
        XCTAssertEqual(second.codeBlockSize.height, 16)
        XCTAssertEqual(second.precinctExponents?.map(\.widthExp), [3, 4, 4])
        XCTAssertEqual(second.precinctExponents?.map(\.heightExp), [3, 4, 4])
        XCTAssertEqual(second.progressionOrder, precincts.configuration.progressionOrder)

        let style = try pipeline.parseCodestream(Self.fixture("coc-97-in-53-block-style")).0
        guard case .reversible53 = style.configuration(forComponent: 0).waveletFilter else { return XCTFail("component 0 is 5-3") }
        let lossy = style.configuration(forComponent: 1)
        guard case .irreversible97 = lossy.waveletFilter else { return XCTFail("component 1 is 9-7") }
        XCTAssertEqual(lossy.decompositionLevels, 4)
        XCTAssertTrue(lossy.useSelectiveArithmeticBypass && lossy.resetContextOnEachPass && lossy.terminateOnEachPass)
        XCTAssertTrue(lossy.verticallyCausalContext && lossy.usePredictableTermination && lossy.useSegmentationSymbols)
        XCTAssertFalse(style.configuration(forComponent: 0).terminateOnEachPass)
    }

    /// The step sizes of a component follow its own depth: under one QCD a 12-bit component has sixteen times the
    /// steps of an 8-bit one, and the same Kb (T.800 Equation E-3).
    func test_irreversibleSteps_followTheDepthOfTheComponent() throws {
        let metadata = try DecoderPipeline().parseCodestream(Self.fixture("qcd-shared-97-u8-declared-u12")).0
        XCTAssertEqual(metadata.components.map(\.bitDepth), [8, 12])
        let first = metadata.quantizationSteps(forComponent: 0), second = metadata.quantizationSteps(forComponent: 1)
        XCTAssertEqual(first.count, 10)
        XCTAssertEqual(Set(first.keys), Set(second.keys))
        for (key, step) in first { XCTAssertEqual(second[key], step * 16, key) }
        XCTAssertNil(metadata.componentBandKbValues[1], "one QCD gives both components the same exponents")
    }

    /// A derived segment gives every subband the step of the expounded segment that spells the same exponents and
    /// mantissa out (Equation E-5), and a QCC with quantization reaches its component.
    func test_quantizationSegments_derivedAndExpoundedAndWithoutQuantization() throws {
        // Guard bits 2, exponent 13 and mantissa 0x123 for the LL band of three decomposition levels.
        let derived = try DecoderPipeline.quantization(body: Data([0x41, 13 << 3 | 0x01, 0x23]), levels: 3, bitDepth: 12)
        var spelled: [UInt8] = [0x42]
        for exponent in [13, 13, 13, 13, 12, 12, 12, 11, 11, 11] { spelled += [UInt8(exponent << 3 | 0x01), 0x23] }
        let expounded = try DecoderPipeline.quantization(body: Data(spelled), levels: 3, bitDepth: 12)
        XCTAssertEqual(derived.steps, expounded.steps)
        XCTAssertEqual(derived.bandKb, expounded.bandKb)
        XCTAssertEqual(derived.guardBits, 2)
        XCTAssertEqual(derived.bandKb["LL_0"], 14)
        XCTAssertEqual(derived.bandKb["HH_3"], 12)
        XCTAssertEqual(try XCTUnwrap(derived.steps["LL_0"]), pow(2, -1) * (1 + Double(0x123) / 2048), accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(derived.steps["HH_3"]), pow(2, 3) * (1 + Double(0x123) / 2048), accuracy: 1e-12)

        let reversible = try DecoderPipeline.quantization(body: Data([0x40, 9 << 3, 10 << 3, 10 << 3, 11 << 3]), levels: 1, bitDepth: 8)
        XCTAssertEqual(reversible.steps, ["LL_0": 1, "HL_1": 1, "LH_1": 1, "HH_1": 1])
        XCTAssertEqual(reversible.bandKb, ["LL_0": 10, "HL_1": 11, "LH_1": 11, "HH_1": 12])

        // A segment shorter than its subbands is refused instead of read into the next marker.
        XCTAssertThrowsError(try DecoderPipeline.quantization(body: Data([0x42, 0x68, 0x00]), levels: 1, bitDepth: 8))
        XCTAssertThrowsError(try DecoderPipeline.quantization(body: Data([0x40, 0x48]), levels: 1, bitDepth: 8))
        XCTAssertThrowsError(try DecoderPipeline.quantization(body: Data([0x41, 0x08]), levels: 1, bitDepth: 8))

        let stored = try DecoderPipeline().parseCodestream(Self.fixture("qcc-derived-97-u8-u12")).0
        XCTAssertNotNil(stored.componentQuantizationSteps[1])
        XCTAssertNotNil(stored.componentBandKbValues[1])
    }

    /// COC and QCC may come before the COD and QCD of the main header (T.800 A.3 fixes only the SIZ).
    func test_componentSegmentsBeforeCODAndQCD_decodeTheSame() async throws {
        let codestream = try Self.fixture("coc-53-levels-blocks-precincts")
        let cod = try Self.segmentRange(of: 0x52, in: codestream), coc = try Self.segmentRange(of: 0x53, in: codestream)
        let qcc = try Self.segmentRange(of: 0x5D, in: codestream)
        let bytes = [UInt8](codestream)
        // SIZ, COC, QCC, COD, QCD, the rest.
        let reordered = Data(Array(bytes[..<cod.lowerBound]) + Array(bytes[coc]) + Array(bytes[qcc])
            + Array(bytes[cod.lowerBound..<coc.lowerBound]) + Array(bytes[qcc.upperBound...]))
        XCTAssertEqual(reordered.count, codestream.count)
        let reorderedPlanes = try await Self.decodedPlanes(reordered)
        let planes = try await Self.decodedPlanes(codestream)
        XCTAssertEqual(reorderedPlanes, planes)
    }

    /// A COC or QCC for a component the SIZ does not list, or a truncated one, is refused.
    func test_malformedComponentSegments_areRefused() async throws {
        let codestream = try Self.fixture("coc-53-levels-blocks-precincts")
        var bytes = [UInt8](codestream)
        let coc = try Self.segmentRange(of: 0x53, in: codestream)
        bytes[coc.lowerBound + 4] = 2
        await assertThrows(Data(bytes), "COC for component 2 of 2")

        bytes = [UInt8](codestream)
        // SPcoc without its last precinct size.
        bytes.remove(at: coc.upperBound - 1)
        bytes[coc.lowerBound + 3] -= 1
        await assertThrows(Data(bytes), "COC without a precinct size")
    }

    private func assertThrows(_ codestream: Data, _ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream)
            XCTFail("\(message): decoded", file: file, line: line)
        } catch {}
    }

    // MARK: - Tile-part headers

    /// A tile-part COC or QCC that repeats what the main header gives its component changes nothing; one that
    /// gives other parameters, and a tile-part COD that would override the main header's COC, are refused typed.
    func test_tilePartComponentSegments_restatementsDecodeAndOverridesAreRefusedTyped() async throws {
        let codestream = try Self.fixture("coc-53-levels-blocks-precincts")
        let bytes = [UInt8](codestream)
        let planes = try await Self.decodedPlanes(codestream)
        let coc = Array(bytes[try Self.segmentRange(of: 0x53, in: codestream)])
        let qcc = Array(bytes[try Self.segmentRange(of: 0x5D, in: codestream)])
        let cod = Array(bytes[try Self.segmentRange(of: 0x52, in: codestream)])
        let qcd = Array(bytes[try Self.segmentRange(of: 0x5C, in: codestream)])

        // The main header's own COC and QCC of component 1, and the COD and QCD as a COC and QCC of component 0.
        let codAsCOC = Self.segment(0x53, [0, cod[4] & 0x01] + cod[9...])
        let qcdAsQCC = Self.segment(0x5D, [0] + qcd[4...])
        let restated = try Self.addingToFirstTilePartHeader(codestream, segment: coc + qcc + codAsCOC + qcdAsQCC)
        let restatedPlanes = try await Self.decodedPlanes(restated)
        XCTAssertEqual(restatedPlanes, planes)

        var otherLevels = coc
        otherLevels[6] = 1
        var otherExponents = qcc
        otherExponents[6] ^= 0x08
        // The COD's parameters for component 1, whose main-header COC gives it others.
        let codForSecond = Self.segment(0x53, [1, cod[4] & 0x01] + cod[9...])
        for (name, segment) in [("COC with other levels", otherLevels), ("QCC with other exponents", otherExponents),
                                ("COC of the COD's parameters over a main-header COC", codForSecond),
                                ("COD over a main-header COC", cod), ("QCD over a main-header QCC", qcd)] {
            do {
                _ = try await Self.decodedPlanes(try Self.addingToFirstTilePartHeader(codestream, segment: segment))
                XCTFail("\(name): decoded")
            } catch J2KError.notImplemented(let message) {
                XCTAssertTrue(message.contains("tile-part header marker"), "\(name): \(message)")
            } catch {
                XCTFail("\(name): \(error)")
            }
        }
    }

    // MARK: - Partial decode

    /// Dropping resolution levels from components with different numbers of decomposition levels is refused typed;
    /// a full decode of the same codestream and a reduced decode of components that share one number are not.
    func test_partialResolution_acrossDifferentDecompositionLevelsIsRefusedTyped() async throws {
        let decoder = J2KDecoder(sampleByteOrder: .littleEndian)
        do {
            _ = try await decoder.decodePartialResolution(data: try Self.fixture("coc-53-levels-blocks-precincts"), level: 1)
            XCTFail("decoded")
        } catch J2KError.notImplemented(let message) {
            XCTAssertTrue(message.contains("decomposition levels"), message)
        }
        let reduced = try await decoder.decodePartialResolution(data: try Self.fixture("qcc-reversible-53-u8-u12"), level: 2)
        XCTAssertEqual(reduced.components.count, 2)
        XCTAssertEqual(reduced.components[0].width, 20)
        XCTAssertEqual(reduced.components[1].width, 20)
    }
}
