//
//  JPEG2000Part2WaveletTests.swift
//  DicomCoreTests
//
//  The wavelet-based multiple component transformation of the JPEG 2000 Part 2 Multi-component
//  syntaxes (`.92/.93`, ISO/IEC 15444-2 | ITU-T T.801 J.3.2, issue #3396), checked without any
//  external tool: the synthesis against an analysis written here from Part 1 Annex F, codestreams
//  whose Annex J marker segments are assembled here byte by byte, and codestreams Kakadu wrote
//  (stored fixtures with their `kdu_expand` references). The runs of Kakadu itself are in
//  `JPEG2000Part2InteropTests`.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import Foundation
import XCTest
@testable import DicomCore
@testable import DicomJPEG2000

/// The wavelet-based multiple component transformation of `.92/.93` (T.801 J.3.2, issue #3396) without external
/// tools: the synthesis against an analysis written here from Part 1 Annex F, hand-assembled Annex J marker
/// segments decoded end to end, and stored codestreams written by Kakadu with their `kdu_expand` references.
final class JPEG2000Part2WaveletTests: XCTestCase {
    private static let lossless = DicomTransferSyntax.jpeg2000Part2MulticomponentLossless
    private static let general = DicomTransferSyntax.jpeg2000Part2Multicomponent

    // MARK: - Analysis (Part 1 F.4, written for the tests)

    private static let alpha = -1.586134342059924, beta = -0.052980118572961
    private static let gamma = 0.882911075530934, delta = 0.443506852043971, scaling = 1.230174104914001

    /// The periodic symmetric extension of Part 1 F.4.7 by four samples on each side; the result's sample `k` is
    /// position `first − 4 + k`.
    private static func extended<Sample>(_ signal: [Sample]) -> [Sample] {
        let period = 2 * (signal.count - 1)
        return (-4..<(signal.count + 4)).map { position in
            let folded = ((position % period) + period) % period
            return signal[min(folded, period - folded)]
        }
    }

    /// 1D_SD with the reversible 5-3 filter (Equations F-9 and F-10) of a signal whose first position is `first`.
    private static func analysed(_ signal: [Int], first: Int) -> [Int] {
        guard signal.count > 1 else { return first & 1 == 0 ? signal : signal.map { 2 * $0 } }
        var x = extended(signal)
        func isEven(_ k: Int) -> Bool { (first - 4 + k) & 1 == 0 }
        for k in 1..<(x.count - 1) where !isEven(k) { x[k] -= (x[k - 1] + x[k + 1]) >> 1 }
        for k in 2..<(x.count - 2) where isEven(k) { x[k] += (x[k - 1] + x[k + 1] + 2) >> 2 }
        return Array(x[4..<(4 + signal.count)])
    }

    /// 1D_SD with the irreversible 9-7 filter (Equation F-11, Table F.4).
    private static func analysed(_ signal: [Double], first: Int) -> [Double] {
        guard signal.count > 1 else { return first & 1 == 0 ? signal : signal.map { 2 * $0 } }
        var x = extended(signal)
        func isEven(_ k: Int) -> Bool { (first - 4 + k) & 1 == 0 }
        for (step, (even, factor)) in [(false, alpha), (true, beta), (false, gamma), (true, delta)].enumerated() {
            for k in (step + 1)..<(x.count - step - 1) where isEven(k) == even { x[k] += factor * (x[k - 1] + x[k + 1]) }
        }
        return (0..<signal.count).map { x[4 + $0] * (isEven(4 + $0) ? 1 / scaling : scaling) }
    }

    /// The forward transformation of T.801 J.3.2 over one location: `levels` decompositions of the component axis,
    /// whose first component sits at `origin`; the result lists the lowest band, then the high bands from the
    /// deepest level to the first.
    private static func decomposed<Sample>(_ samples: [Sample], levels: Int, origin: Int, analyse: ([Sample], Int) -> [Sample]) -> [Sample] {
        var low = samples, first = origin
        var highs: [[Sample]] = []
        for _ in 0..<levels {
            let bands = analyse(low, first)
            low = bands.enumerated().filter { (first + $0.offset) & 1 == 0 }.map(\.element)
            highs.append(bands.enumerated().filter { (first + $0.offset) & 1 != 0 }.map(\.element))
            first = (first + 1) / 2
        }
        return low + highs.reversed().flatMap { $0 }
    }

    /// The subband planes of `frames` (one plane per frame, level-shifted by `shift` first).
    static func bands(_ frames: [[Int]], shift: Int, levels: Int, origin: Int) -> [[Int]] {
        var planes = [[Int]](repeating: [Int](repeating: 0, count: frames[0].count), count: frames.count)
        for sample in frames[0].indices {
            let column = decomposed(frames.map { $0[sample] - shift }, levels: levels, origin: origin) { analysed($0, first: $1) }
            for (band, value) in column.enumerated() { planes[band][sample] = value }
        }
        return planes
    }

    private static func realBands(_ frames: [[Int]], shift: Int, levels: Int, origin: Int) -> [[Double]] {
        var planes = [[Double]](repeating: [Double](repeating: 0, count: frames[0].count), count: frames.count)
        for sample in frames[0].indices {
            let column = decomposed(frames.map { Double($0[sample] - shift) }, levels: levels, origin: origin) { analysed($0, first: $1) }
            for (band, value) in column.enumerated() { planes[band][sample] = value }
        }
        return planes
    }

    // MARK: - Samples

    /// Frames over the whole range of `precision`: the extremes, alternating extremes along both axes and noise.
    static func frames(count: Int, sampleCount: Int, precision: Int, signed: Bool, seed: UInt64) -> [[Int]] {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33)
        }
        let low = signed ? -(1 << (precision - 1)) : 0
        let high = signed ? (1 << (precision - 1)) - 1 : (1 << precision) - 1
        return (0..<count).map { frame in
            (0..<sampleCount).map { sample in
                switch sample {
                case 0: return low
                case 1: return high
                case 2: return frame & 1 == 0 ? low : high
                case 3: return frame & 1 == 0 ? high : low
                case 4: return (frame / 2) & 1 == 0 ? low : high
                default: return low + next() % (high - low + 1)
                }
            }
        }
    }

    static func stored(_ samples: [Int], precision: Int) -> Data {
        var data = Data(capacity: samples.count * (precision > 8 ? 2 : 1))
        for value in samples {
            if precision > 8 {
                let word = UInt16(truncatingIfNeeded: value)
                data.append(UInt8(word & 0xFF)); data.append(UInt8(word >> 8))
            } else {
                data.append(UInt8(truncatingIfNeeded: value))
            }
        }
        return data
    }

    static func samples(_ stored: Data, precision: Int, signed: Bool) -> [Int] {
        let bytes = [UInt8](stored)
        guard precision > 8 else { return bytes.map { signed ? Int(Int8(bitPattern: $0)) : Int($0) } }
        return stride(from: 0, to: bytes.count - 1, by: 2).map {
            let word = UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
            return signed ? Int(Int16(bitPattern: word)) : Int(word)
        }
    }

    static func maxDifference(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }

    // MARK: - Marker segments (T.801 A.3.7–A.3.10, assembled here)

    private static func segment(_ marker: UInt8, _ body: [UInt8]) -> [UInt8] {
        [0xFF, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xFF)] + body
    }

    private static func bigEndian32(_ value: Int) -> [UInt8] {
        let word = UInt32(truncatingIfNeeded: value)
        return [UInt8(word >> 24), UInt8((word >> 16) & 0xFF), UInt8((word >> 8) & 0xFF), UInt8(word & 0xFF)]
    }

    /// CBD: Ncbd, then one BDcbd byte per reconstructed component.
    static func cbd(count: Int, precision: Int, signed: Bool) -> [UInt8] {
        segment(0x78, [UInt8(count >> 8), UInt8(count & 0xFF)] + Array(repeating: UInt8((signed ? 0x80 : 0) | (precision - 1)), count: count))
    }

    /// MCT: Zmct 0, Imct (array index, type 2 = offsets, int32 elements), Ymct 0, the offsets.
    static func offsetArray(index: Int, values: [Int]) -> [UInt8] {
        let imct = index | (2 << 8) | (1 << 10)
        return segment(0x74, [0, 0, UInt8(imct >> 8), UInt8(imct & 0xFF), 0, 0] + values.flatMap(bigEndian32))
    }

    /// MCC with one wavelet-based collection: Zmcc 0, Imcc, Ymcc 0, Qmcc 1, Xmcc 3, Nmcc + inputs, Mmcc + outputs,
    /// Tmcc (levels in bits 16–21, offset array index in bits 8–15, kernel in bits 0–7: 0 the 9-7, 1 the 5-3) and
    /// Omcc (the position of the first component).
    static func waveletCollection(index: Int, components: [Int], kernel: Int, offsetIndex: Int, levels: Int, origin: Int,
                                          xmcc: UInt8 = 3) -> [UInt8] {
        var body: [UInt8] = [0, 0, UInt8(index), 0, 0, 0, 1, xmcc]
        for _ in 0..<2 { body += [UInt8(components.count >> 8), UInt8(components.count & 0xFF)] + components.map { UInt8($0) } }
        body += [UInt8(levels), UInt8(offsetIndex), UInt8(kernel)] + bigEndian32(origin)
        return segment(0x75, body)
    }

    /// MCO: Nmco 1 and the index of the stage's MCC.
    static func order(_ index: Int) -> [UInt8] { segment(0x77, [1, UInt8(index)]) }

    /// The body of a marker segment built by `segment`.
    private static func body(_ segment: [UInt8]) -> Data { Data(segment.dropFirst(4)) }

    /// Replaces the Annex J marker segments of a codestream's main header (CBD, MCT, MCC, MCO) with `segments`.
    static func withAnnexJ(_ codestream: Data, segments: [UInt8]) -> Data {
        var out = Data(codestream.prefix(2))
        var cursor = 2
        while cursor + 4 <= codestream.count, codestream[cursor] == 0xFF, codestream[cursor + 1] != 0x90 {
            let length = Int(codestream[cursor + 2]) << 8 | Int(codestream[cursor + 3])
            if ![0x74, 0x75, 0x77, 0x78].contains(codestream[cursor + 1]) { out.append(Data(codestream[cursor..<(cursor + 2 + length)])) }
            cursor += 2 + length
        }
        out.append(contentsOf: segments)
        out.append(Data(codestream[cursor..<codestream.count]))
        return out
    }

    /// Codes `planes` (signed, `depth` bits) losslessly as the components of one codestream with the own encoder.
    /// The encoder runs the Part 1 colour transformation over three or more components unless an Annex J one is
    /// set, so it is given the identity: the planes are coded as they are, with Rsiz 0x8100 and the multiple
    /// component transformation byte of COD at 2, and `withAnnexJ` then replaces the segments it wrote.
    static func codedComponents(_ planes: [[Int]], width: Int, height: Int, depth: Int) async throws -> Data {
        let count = planes.count
        let components = planes.enumerated().map { index, plane in
            J2KComponent(index: index, bitDepth: depth, signed: true, width: width, height: height,
                         data: stored(plane, precision: 16), sampleByteOrder: .littleEndian)
        }
        let identity = try J2KMCTMatrix(size: count, coefficients: (0..<(count * count)).map { $0 / count == $0 % count ? 1 : 0 }, precision: .integer)
        let configuration = J2KEncodingConfiguration(quality: 1, lossless: true, decompositionLevels: 3, qualityLayers: 1, progressionOrder: .lrcp,
                                                     bitrateMode: .lossless, maxThreads: 0, useHTJ2K: false, useReversibleFilter: true,
                                                     mctConfiguration: J2KMCTEncodingConfiguration(mode: .arrayBased(identity)))
        let image = J2KImage(width: width, height: height, components: components, colorSpace: .grayscale)
        let codestream = try await J2KEncoder(encodingConfiguration: configuration).encode(image)
        // The planes come back unchanged, so they are what the codestream codes.
        let decoded = try await J2KDecoder(sampleByteOrder: .littleEndian).decode(codestream)
        XCTAssertEqual(decoded.components.map { samples($0.data, precision: 16, signed: true) }, planes, "the coded components are the planes")
        return codestream
    }

    /// A MONOCHROME2 Secondary Capture object whose Pixel Data holds one collection codestream.
    private static func object(_ collection: Data, syntax: DicomTransferSyntax, frames: Int, width: Int, height: Int, precision: Int, signed: Bool) throws -> Data {
        try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33960001"])),
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33960002"])),
            DicomDataElement(tag: DicomTag.seriesInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33960003"])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["OT"])),
            DicomDataElement(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["PART2^WAVELET"])),
            DicomDataElement(tag: DicomTag.patientID.rawValue, vr: .LO, value: .strings(["PART2-3396"])),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([UInt(height)])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([UInt(width)])),
            DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS, value: .strings(["MONOCHROME2"])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([precision > 8 ? 16 : 8])),
            DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([UInt(precision)])),
            DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([UInt(precision - 1)])),
            DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US, value: .unsignedIntegers([signed ? 1 : 0])),
            DicomDataElement(tag: DicomTag.numberOfFrames.rawValue, vr: .IS, value: .strings(["\(frames)"])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB,
                             value: .bytes(try DicomTranscoder.encapsulate(fragments: [collection], emptyBasicOffsetTable: true).pixelData))
        ]), options: .init(transferSyntax: syntax))
    }

    /// The transformation of one wavelet-based collection over `count` components, parsed from segments assembled here.
    private static func transforms(count: Int, kernel: Int, levels: Int, origin: Int, offsets: [Int]?) throws -> J2KPart2ComponentTransforms {
        var transforms = J2KPart2ComponentTransforms()
        if let offsets { try transforms.add(mctSegment: body(offsetArray(index: 4, values: offsets))) }
        transforms.collections = [try J2KPart2MCCMarker.parse(body(waveletCollection(
            index: 9, components: Array(0..<count), kernel: kernel, offsetIndex: offsets == nil ? 0 : 4, levels: levels, origin: origin)))]
        transforms.order = try J2KPart2MCOMarker.parse(body(order(9)))
        return transforms
    }

    // MARK: - Synthesis against the analysis

    /// The reversible 5-3 synthesis restores the frames exactly from the analysis written here, for 8/12/16 bits,
    /// signed and unsigned, odd and even component counts, 0 to 6 levels and several origins.
    func test_reversibleSynthesis_restoresTheFramesOfADirectAnalysisExactly() throws {
        for (precision, signed) in [(8, false), (8, true), (12, false), (12, true), (16, false), (16, true)] {
            for count in [1, 2, 3, 4, 5, 7, 8, 13, 64] {
                for levels in [0, 1, 2, 3, 6] {
                    for origin in [0, 1, 2, 5] {
                        let label = "\(precision)-bit \(signed ? "signed" : "unsigned") ×\(count), \(levels) levels, origin \(origin)"
                        let frames = Self.frames(count: count, sampleCount: 19, precision: precision, signed: signed,
                                                 seed: UInt64(precision * 1000 + count * 10 + levels + origin))
                        let shift = signed ? 0 : 1 << (precision - 1)
                        let bands = Self.bands(frames, shift: shift, levels: levels, origin: origin)
                        let transforms = try Self.transforms(count: count, kernel: 1, levels: levels, origin: origin,
                                                             offsets: signed ? nil : Array(repeating: shift, count: count))
                        var components = bands.map { $0.map(Double.init) }
                        // The coded depth only sets the Part 1 level shift, which a stage's outputs do not take.
                        let shifts = try transforms.applyInverse(to: &components, codedDepths: Array(repeating: (precision + levels + 1, false), count: count))
                        XCTAssertEqual(shifts, Array(repeating: 0, count: count), label)
                        XCTAssertEqual(components.map { $0.map { Int($0) } }, frames, label)
                    }
                }
            }
        }
    }

    /// The irreversible 9-7 synthesis restores the frames of the analysis written here within floating-point error.
    func test_irreversibleSynthesis_restoresTheFramesOfADirectAnalysisWithinTolerance() throws {
        for (precision, signed) in [(8, false), (12, true), (16, false), (16, true)] {
            for count in [1, 2, 3, 4, 5, 8, 13, 64] {
                for levels in [0, 1, 2, 3, 6] {
                    for origin in [0, 1, 5] {
                        let label = "\(precision)-bit \(signed ? "signed" : "unsigned") ×\(count), \(levels) levels, origin \(origin)"
                        let frames = Self.frames(count: count, sampleCount: 19, precision: precision, signed: signed,
                                                 seed: UInt64(precision * 977 + count * 10 + levels + origin))
                        let shift = signed ? 0 : 1 << (precision - 1)
                        var components = Self.realBands(frames, shift: shift, levels: levels, origin: origin)
                        let transforms = try Self.transforms(count: count, kernel: 0, levels: levels, origin: origin,
                                                             offsets: signed ? nil : Array(repeating: shift, count: count))
                        _ = try transforms.applyInverse(to: &components, codedDepths: Array(repeating: (precision + levels + 1, true), count: count))
                        for (index, frame) in frames.enumerated() {
                            let error = zip(components[index], frame).map { abs($0 - Double($1)) }.max() ?? 0
                            XCTAssertLessThan(error, 1e-6, "\(label): frame \(index)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Marker segments

    /// A wavelet-based collection parses to its kernel, levels, offset array and origin and is written back byte
    /// for byte; reserved types, ATK kernels, truncated segments and unequal component counts fail typed.
    func test_waveletCollectionSegments_parseAndRefuseWhatTheSyntaxesDoNotPermit() throws {
        let segment = Self.waveletCollection(index: 25, components: [0, 1, 2, 3, 4, 5], kernel: 1, offsetIndex: 4, levels: 2, origin: 7)
        // The bytes Kakadu writes for `Mstage_xforms={DWT,1,4,2,0}` over six components, with another origin.
        XCTAssertEqual(segment.map { String(format: "%02x", $0) }.joined(),
                       "ff75002100001900000001030006000102030405000600010203040502040100000007")
        let marker = try J2KPart2MCCMarker.parse(Self.body(segment))
        let collection = try XCTUnwrap(marker.collections.first)
        XCTAssertEqual(marker.index, 25)
        XCTAssertEqual(collection.kind, .waveletBased)
        XCTAssertEqual(collection.waveletKernel, 1)
        XCTAssertEqual(collection.waveletLevels, 2)
        XCTAssertEqual(collection.offsetIndex, 4)
        XCTAssertEqual(collection.origin, 7)
        XCTAssertTrue(collection.isReversible)
        XCTAssertEqual([UInt8](marker.encoded()), segment)
        let irreversible = try J2KPart2MCCMarker.parse(Self.body(Self.waveletCollection(index: 1, components: [0, 1], kernel: 0, offsetIndex: 0, levels: 1, origin: 0)))
        XCTAssertFalse(irreversible.collections[0].isReversible, "an odd level count is not the reversible flag of the array-based collections")

        // Xmcc 2 is reserved.
        XCTAssertThrowsError(try J2KPart2MCCMarker.parse(Self.body(Self.waveletCollection(index: 1, components: [0, 1], kernel: 1, offsetIndex: 0, levels: 1,
                                                                                         origin: 0, xmcc: 2))))
        // A wavelet-based collection without its Omcc.
        XCTAssertThrowsError(try J2KPart2MCCMarker.parse(Self.body(segment).dropLast(4)))
        // An ATK kernel (index 2 and above) is not one of the Part 1 filters.
        var arbitrary = try Self.transforms(count: 3, kernel: 2, levels: 1, origin: 0, offsets: nil)
        XCTAssertThrowsError(try arbitrary.resolvedStages(componentCount: 3)) { error in
            guard case J2KError.notImplemented(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("ATK"), reason)
        }
        // More outputs than inputs.
        arbitrary.collections = [J2KPart2MCCMarker(index: 9, collections: [
            J2KPart2ComponentCollection(kind: .waveletBased, inputs: [0, 1], outputs: [0, 1, 2], transformParameters: 1 | (1 << 16))
        ])]
        XCTAssertThrowsError(try arbitrary.resolvedStages(componentCount: 3))
    }

    // MARK: - Hand-assembled codestreams, end to end

    /// Codestreams whose components are the 5-3 subbands of the frames, with CBD, MCT, MCC and MCO segments
    /// assembled here, pass the `.92` profile and decode exactly through the backend, the validator and the
    /// viewer's frame session.
    func test_handAssembledReversibleWaveletCollections_decodeExactlyUnderTheLosslessSyntax() async throws {
        let width = 23, height = 17
        let shapes: [(precision: Int, signed: Bool, count: Int, levels: Int, origin: Int)] = [
            (8, false, 5, 2, 0), (8, true, 2, 1, 0), (12, false, 7, 3, 1), (12, true, 4, 2, 0), (12, false, 6, 1, 3), (12, false, 1, 1, 1)
        ]
        for shape in shapes {
            let label = "\(shape.precision)-bit \(shape.signed ? "signed" : "unsigned") ×\(shape.count), \(shape.levels) levels, origin \(shape.origin)"
            let frames = Self.frames(count: shape.count, sampleCount: width * height, precision: shape.precision, signed: shape.signed,
                                     seed: UInt64(shape.precision * 31 + shape.count))
            let shift = shape.signed ? 0 : 1 << (shape.precision - 1)
            let bands = Self.bands(frames, shift: shift, levels: shape.levels, origin: shape.origin)
            let coded = try await Self.codedComponents(bands, width: width, height: height, depth: shape.precision + shape.levels + 1)
            let collection = Self.withAnnexJ(coded, segments: Self.cbd(count: shape.count, precision: shape.precision, signed: shape.signed)
                + Self.offsetArray(index: 4, values: Array(repeating: shift, count: shape.count))
                + Self.waveletCollection(index: 25, components: Array(0..<shape.count), kernel: 1, offsetIndex: 4, levels: shape.levels, origin: shape.origin)
                + Self.order(25))
            let inspection = try DicomJ2KCodestreamInspector.inspect(collection)
            XCTAssertEqual(inspection.capabilities, 0x8100, label)
            XCTAssertEqual(inspection.annexJ?.waveletBasedCollections, 1, label)
            XCTAssertEqual(inspection.annexJ?.arrayBasedCollections, 0, label)
            XCTAssertEqual(inspection.annexJ?.reversibleCollections, 1, label)
            XCTAssertEqual(inspection.annexJ?.arbitraryKernelCollections, 0, label)
            XCTAssertNil(DicomJ2KPart2Profile.violation(of: Self.lossless.rawValue, in: inspection), label)
            XCTAssertNil(DicomJ2KPart2Profile.unsupportedReason(inspection), label)
            let decoded = try await DicomJ2KSwiftBackend().decodeCollection(collection, transferSyntaxUID: Self.lossless.rawValue)
            XCTAssertEqual(decoded.bitsPerSample, shape.precision, label)
            XCTAssertEqual(decoded.isSigned, shape.signed, label)
            XCTAssertEqual(decoded.frames, frames.map { Self.stored($0, precision: shape.precision) }, label)

            let object = try Self.object(collection, syntax: Self.lossless, frames: shape.count, width: width, height: height,
                                         precision: shape.precision, signed: shape.signed)
            let report = try DicomInstanceValidator.validate(object)
            XCTAssertFalse(report.diagnostics.contains { [.codestreamProfileMismatch, .codestreamRuleUnavailable, .pixelMetadataContradiction].contains($0.code) },
                           "\(label): \(report.diagnostics.map(\.code))")
            let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: object))
            XCTAssertEqual(session.index.frameCount, shape.count, label)
            for index in 0..<shape.count {
                let pixels = try await session.frame(at: index).pixels
                // The session presents signed 16-bit frames shifted to unsigned storage.
                switch pixels {
                case .gray8(let values): XCTAssertEqual(values.map(Int.init), frames[index].map { shape.signed ? $0 + 128 : $0 }, "\(label): frame \(index)")
                case .gray16(let values): XCTAssertEqual(values.map(Int.init), frames[index].map { shape.signed ? $0 + 32768 : $0 }, "\(label): frame \(index)")
                default: XCTFail("\(label): unexpected pixel layout")
                }
            }
            await session.close()
        }
    }

    /// A collection whose components are the rounded 9-7 subbands of the frames is refused under `.92`, accepted
    /// under `.93` and decodes within the error the rounding of the subbands leaves.
    func test_handAssembledIrreversibleWaveletCollections_decodeWithinToleranceUnderTheGeneralSyntax() async throws {
        let width = 21, height = 16
        for (precision, signed, count, levels, origin) in [(8, false, 5, 2, 0), (12, true, 6, 2, 1), (12, false, 3, 1, 0)] {
            let label = "\(precision)-bit \(signed ? "signed" : "unsigned") ×\(count), \(levels) levels, origin \(origin)"
            let frames = Self.frames(count: count, sampleCount: width * height, precision: precision, signed: signed, seed: UInt64(precision * 17 + count))
            let shift = signed ? 0 : 1 << (precision - 1)
            let bands = Self.realBands(frames, shift: shift, levels: levels, origin: origin).map { $0.map { Int($0.rounded()) } }
            let coded = try await Self.codedComponents(bands, width: width, height: height, depth: precision + levels + 1)
            let collection = Self.withAnnexJ(coded, segments: Self.cbd(count: count, precision: precision, signed: signed)
                + Self.offsetArray(index: 4, values: Array(repeating: shift, count: count))
                + Self.waveletCollection(index: 7, components: Array(0..<count), kernel: 0, offsetIndex: 4, levels: levels, origin: origin)
                + Self.order(7))
            let inspection = try DicomJ2KCodestreamInspector.inspect(collection)
            XCTAssertEqual(inspection.annexJ?.reversibleCollections, 0, label)
            XCTAssertNotNil(DicomJ2KPart2Profile.violation(of: Self.lossless.rawValue, in: inspection), "\(label): an irreversible transformation under .92")
            XCTAssertNil(DicomJ2KPart2Profile.violation(of: Self.general.rawValue, in: inspection), label)
            XCTAssertNil(DicomJ2KPart2Profile.unsupportedReason(inspection), label)
            let decoded = try await DicomJ2KSwiftBackend().decodeCollection(collection, transferSyntaxUID: Self.general.rawValue)
            for index in 0..<count {
                // Rounding every subband to an integer leaves at most a few codes after `levels` synthesis passes.
                XCTAssertLessThanOrEqual(Self.maxDifference(Self.samples(decoded.frames[index], precision: precision, signed: signed), frames[index]), 3,
                                         "\(label): frame \(index)")
            }
        }
    }

    /// A wavelet-based collection with an ATK kernel is a profile violation of both syntaxes, and the reserved
    /// transformation type 2 is not a parseable collection.
    func test_arbitraryKernelAndReservedTypeCollections_areRefusedTyped() async throws {
        let width = 8, height = 8, count = 3
        let frames = Self.frames(count: count, sampleCount: width * height, precision: 8, signed: true, seed: 5)
        let coded = try await Self.codedComponents(frames, width: width, height: height, depth: 10)
        let collection = Self.withAnnexJ(coded, segments: Self.cbd(count: count, precision: 8, signed: true)
            + Self.waveletCollection(index: 1, components: Array(0..<count), kernel: 2, offsetIndex: 0, levels: 1, origin: 0) + Self.order(1))
        let inspection = try DicomJ2KCodestreamInspector.inspect(collection)
        XCTAssertEqual(inspection.annexJ?.arbitraryKernelCollections, 1)
        let violation = try XCTUnwrap(DicomJ2KPart2Profile.violation(of: Self.general.rawValue, in: inspection))
        XCTAssertTrue(violation.contains("arbitrary transformation kernel"), violation)
        for syntax in [Self.lossless, Self.general] {
            XCTAssertNotNil(DicomJ2KPart2Profile.violation(of: syntax.rawValue, in: inspection))
            do {
                _ = try await DicomJ2KSwiftBackend().decodeCollection(collection, transferSyntaxUID: syntax.rawValue)
                XCTFail("an ATK kernel is refused")
            } catch let error as DicomJ2KSwiftBackendError {
                guard case .metadataMismatch = error else { return XCTFail("\(error)") }
            }
        }
        let reserved = Self.withAnnexJ(coded, segments: Self.cbd(count: count, precision: 8, signed: true)
            + Self.waveletCollection(index: 1, components: Array(0..<count), kernel: 1, offsetIndex: 0, levels: 1, origin: 0, xmcc: 2) + Self.order(1))
        XCTAssertThrowsError(try DicomJ2KCodestreamInspector.inspect(reserved))
        do {
            _ = try await DicomJ2KSwiftBackend().decodeCollection(reserved, transferSyntaxUID: Self.lossless.rawValue)
            XCTFail("the reserved transformation type is refused")
        } catch let error as DicomJ2KSwiftBackendError {
            guard case .unsupportedShape = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Codestreams written by Kakadu (stored)

    /// Wavelet-based collections that `kdu_compress` 8.4.1 wrote (the DcmSwift test corpus, MIT) decode to the
    /// frames `kdu_expand` 8.4.1 reconstructed from them, stored next to the codestreams: exactly for the reversible
    /// 5-3 kernel, within one code for the irreversible 9-7. Kakadu is not run here.
    func test_storedKakaduWaveletCollections_decodeToTheStoredKakaduReconstruction() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Codestreams/Part2Wavelet")
        // 2 frames in 1 level; 6 in 2 levels with offsets; 7 in 3 levels from origin 1; signed 16-bit in 2 levels
        // without offsets; 3 frames in 2×2 tiles; 5 frames with the 9-7 kernel in 2 levels.
        let fixtures: [(name: String, frames: Int, rows: Int, columns: Int, precision: Int, signed: Bool, tolerance: Int)] = [
            ("dwt53-2f", 2, 33, 40, 12, false, 0),
            ("dwt53-6f", 6, 33, 40, 12, false, 0),
            ("dwt53-7f-odd", 7, 20, 17, 12, false, 0),
            ("dwt53-s16", 4, 16, 16, 16, true, 0),
            ("dwt53-tiles", 3, 40, 36, 12, false, 0),
            ("dwt97-5f", 5, 24, 30, 12, false, 1)
        ]
        for fixture in fixtures {
            let codestream = try Data(contentsOf: directory.appendingPathComponent("kakadu-\(fixture.name).j2c"))
            let reference = Self.samples(try Data(contentsOf: directory.appendingPathComponent("kakadu-\(fixture.name).raw")),
                                         precision: fixture.precision, signed: fixture.signed)
            let frameSamples = fixture.rows * fixture.columns
            XCTAssertEqual(reference.count, fixture.frames * frameSamples, fixture.name)
            let syntax = fixture.tolerance == 0 ? Self.lossless : Self.general
            let inspection = try DicomJ2KCodestreamInspector.inspect(codestream)
            XCTAssertEqual(inspection.capabilities, 0x8100, fixture.name)
            XCTAssertEqual(inspection.annexJ?.waveletBasedCollections, 1, fixture.name)
            XCTAssertEqual(inspection.annexJ?.reversibleCollections, fixture.tolerance == 0 ? 1 : 0, fixture.name)
            XCTAssertNil(DicomJ2KPart2Profile.violation(of: syntax.rawValue, in: inspection), fixture.name)
            XCTAssertNil(DicomJ2KPart2Profile.unsupportedReason(inspection), fixture.name)
            if fixture.tolerance > 0 {
                XCTAssertNotNil(DicomJ2KPart2Profile.violation(of: Self.lossless.rawValue, in: inspection), "\(fixture.name): irreversible under .92")
            }
            let decoded: DicomJ2KDecodedCollection
            do { decoded = try await DicomJ2KSwiftBackend().decodeCollection(codestream, transferSyntaxUID: syntax.rawValue) } catch {
                XCTFail("\(fixture.name): \(error)")
                continue
            }
            XCTAssertEqual(decoded.frames.count, fixture.frames, fixture.name)
            XCTAssertEqual(decoded.bitsPerSample, fixture.precision, fixture.name)
            XCTAssertEqual(decoded.isSigned, fixture.signed, fixture.name)
            for (index, frame) in decoded.frames.enumerated() {
                let expected = Array(reference[(index * frameSamples)..<((index + 1) * frameSamples)])
                let own = Self.samples(frame, precision: fixture.precision, signed: fixture.signed)
                XCTAssertLessThanOrEqual(Self.maxDifference(own, expected), fixture.tolerance, "\(fixture.name): frame \(index)")
                XCTAssertEqual(own.count, expected.count, "\(fixture.name): frame \(index)")
            }
        }
    }
}
