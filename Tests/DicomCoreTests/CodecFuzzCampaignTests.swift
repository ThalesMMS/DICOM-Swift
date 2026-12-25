//
//  CodecFuzzCampaignTests.swift
//  DicomCoreTests
//
//  Seeded mutation campaign over the codestreams of every own codec (JPEG, JPEG-LS, JPEG 2000,
//  HTJ2K, JPEG XL, RLE), with the candidate input on disk before it is decoded, a time bound per
//  input, and the regression fixtures of the inputs that once brought a decoder down (#3399).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore

/// Seeded mutation campaign over the own decoders (issue #3399).
///
/// A decoder that refuses a mutated codestream with a thrown error passes. A failure is a trap, a hang or a
/// successful decode whose buffer does not have the size its own dimensions and precision announce. A trap ends the test process, so
/// every candidate is written to the failure directory before it is decoded and removed once the decoder returns:
/// the file left behind is the reproducer.
///
/// Environment:
/// - `DICOM_CODEC_FUZZ_ITERATIONS`: mutations per seed codestream (default 4, so a focused run stays fast).
/// - `DICOM_CODEC_FUZZ_SEED`: campaign seed (default 3399).
/// - `DICOM_CODEC_FUZZ_FIRST_ITERATION`: first iteration index, to resume after a reproducer (default 0).
/// - `DICOM_CODEC_FUZZ_TIMEOUT_SECONDS`: time bound of one decode (default 20).
/// - `DICOM_CODEC_FUZZ_FAILURE_DIR`: where candidates and reproducers are written
///   (default `<temporary directory>/dicom-codec-fuzz`).
///
/// `Scripts/fuzz_codecs_asan.sh` runs the same campaign in a build with AddressSanitizer, which covers the C of
/// `DicomJPEG2000NEON`. A reproducer becomes a regression fixture by copying it, name unchanged, to
/// `Fixtures/CodecFuzz/`.
final class CodecFuzzCampaignTests: XCTestCase {
    // MARK: - Campaigns

    func test_jpegMutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.jpegTargets)
    }

    func test_jpegLSMutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.jpegLSTargets)
    }

    func test_jpeg2000Mutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.jpeg2000Targets)
    }

    func test_htj2kMutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.htj2kTargets)
    }

    func test_jpegXLMutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.jpegXLTargets)
    }

    func test_rleMutations_failTypedWithinTheTimeBound() throws {
        try runCampaign(Self.rleTargets)
    }

    // MARK: - Regression fixtures

    /// Every input that once brought a decoder down is decoded again and has to be refused with a thrown error.
    func test_regressionFixtures_areRefusedWithATypedError() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/CodecFuzz")
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "bin" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let targets = Self.allTargets.sorted { $0.id.count > $1.id.count }
        for file in files {
            let name = file.lastPathComponent
            let target = try XCTUnwrap(targets.first { name.hasPrefix("fuzz-\($0.id)-") }, "no fuzz target for \(name)")
            let data = try Data(contentsOf: file)
            switch Self.blocking(timeout: Self.timeout, { try await target.decode(data) }) {
            case .value: XCTFail("\(name) decoded instead of being refused")
            case .failure(let error): XCTAssertFalse(error is InvariantViolation, "\(name): \(error)")
            case .timedOut: XCTFail("\(name) did not finish within \(Self.timeout) s")
            }
        }
    }

    // MARK: - JPEG DC predictor (issue #3738)

    /// A grayscale frame in which every block adds the largest difference of one DC category, so the predictor only
    /// rises: one-bit codes for that category and for EOB, no restart interval, quantization by 65535. No mutation of a
    /// short seed codestream reaches the block count that carries the sum past 2^31.
    private static func risingDCFrame(category: Int, width: Int, height: Int, progressive: Bool) -> Data {
        func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
            [0xFF, marker, UInt8((payload.count + 2) >> 8), UInt8((payload.count + 2) & 0xFF)] + payload
        }
        func oneCodeTable(_ selector: UInt8, symbol: UInt8) -> [UInt8] {
            segment(0xC4, [selector, 1] + [UInt8](repeating: 0, count: 15) + [symbol])
        }
        let size = [UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF)]
        var stream: [UInt8] = [0xFF, 0xD8]
        stream += segment(0xDB, [0x10] + [UInt8](repeating: 0xFF, count: 128))
        stream += segment(progressive ? 0xC2 : 0xC0, [8] + size + [1, 1, 0x11, 0])
        stream += oneCodeTable(0x00, symbol: UInt8(category)) + oneCodeTable(0x10, symbol: 0x00)
        stream += segment(0xDA, [1, 1, 0x00, 0, progressive ? 0 : 63, 0])
        // Eight blocks always fill whole bytes.
        let block = [0] + [Int](repeating: 1, count: category) + (progressive ? [] : [0])
        let bits = [[Int]](repeating: block, count: 8).flatMap { $0 }
        var eightBlocks: [UInt8] = []
        for start in stride(from: 0, to: bits.count, by: 8) {
            let byte = UInt8(bits[start..<(start + 8)].reduce(0) { $0 << 1 | $1 })
            eightBlocks += byte == 0xFF ? [0xFF, 0x00] : [byte]
        }
        var data = Data(stream)
        let blockCount = ((width + 7) / 8) * ((height + 7) / 8)
        for _ in 0..<((blockCount + 7) / 8) { data.append(contentsOf: eightBlocks) }
        data.append(contentsOf: [0xFF, 0xD9])
        return data
    }

    /// Category 16 belongs to lossless scans only; its 65535 per block reach 2^31 at block 32769.
    func test_jpegDCCategory16_isRefusedInSequentialAndProgressiveFrames() throws {
        for (syntax, progressive) in [(DicomTransferSyntax.jpegBaseline, false), (.jpegFullProgression, true)] {
            for size in [64, 1456] {
                let jpeg = Self.risingDCFrame(category: 16, width: size, height: size, progressive: progressive)
                let shape = Self.descriptor(syntax, precision: 8, width: size, height: size)
                XCTAssertThrowsError(try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: shape), "\(syntax) \(size)") { error in
                    guard case DicomJPEGSwiftBackendError.codestreamRejected(let reason) = error else { return XCTFail("\(syntax) \(size): \(error)") }
                    XCTAssertTrue(reason.contains("category 16"), reason)
                }
            }
        }
    }

    /// The categories the DCT processes do allow pass 2^31 too, with enough blocks: 65539 of category 15, 1049089 of
    /// category 11. The predictor wraps, as libjpeg's does, and dequantization and the inverse DCT take what results.
    /// The million blocks run in the progressive frame only, at 1/8: the sequential one takes half a minute in a debug
    /// build and adds to its predictor in the same way at every category.
    func test_jpegDCPredictorPast32Bits_doesNotStopTheDecoder() throws {
        for (category, width, height, progressive, scales) in [(15, 2048, 2056, false, [1]), (15, 2048, 2056, true, [4, 8]),
                                                               (11, 8192, 8200, true, [8])] {
            let jpeg = Self.risingDCFrame(category: category, width: width, height: height, progressive: progressive)
            let shape = Self.descriptor(progressive ? .jpegFullProgression : .jpegBaseline, precision: 8, width: width, height: height)
            for scale in scales {
                let frame = try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: shape, scale: scale)
                XCTAssertEqual(frame.buffer.data.count, (width / scale) * (height / scale),
                               "category \(category), progressive \(progressive), scale \(scale)")
            }
        }
    }

    // MARK: - Campaign driver

    private func runCampaign(_ targets: [Target]) throws {
        let iterations = Self.integer("DICOM_CODEC_FUZZ_ITERATIONS") ?? 4
        let first = Self.integer("DICOM_CODEC_FUZZ_FIRST_ITERATION") ?? 0
        let seed = UInt64(truncatingIfNeeded: Self.integer("DICOM_CODEC_FUZZ_SEED") ?? 3399)
        let directory = ProcessInfo.processInfo.environment["DICOM_CODEC_FUZZ_FAILURE_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("dicom-codec-fuzz")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for target in targets {
            let codestream: Data
            switch Self.blocking(timeout: 120, target.seed) {
            case .value(let data): codestream = data
            case .failure(let error): XCTFail("\(target.id): the seed codestream was not produced: \(error)"); continue
            case .timedOut: XCTFail("\(target.id): the seed codestream was not produced in time"); continue
            }
            guard case .value = Self.blocking(timeout: Self.timeout, { try await target.decode(codestream) }) else {
                XCTFail("\(target.id): the unmodified seed codestream does not decode")
                continue
            }
            var decoded = 0
            var refused = 0
            let start = Date()
            for iteration in first..<(first + iterations) {
                var generator = SplitMix64(seed: seed, stream: target.id, iteration: iteration)
                let candidate = Self.mutate(codestream, generator: &generator)
                let file = directory.appendingPathComponent("fuzz-\(target.id)-s\(seed)-i\(iteration).bin")
                try candidate.write(to: file)
                switch Self.blocking(timeout: Self.timeout, { try await target.decode(candidate) }) {
                case .value:
                    decoded += 1
                case .failure(let error as InvariantViolation):
                    XCTFail("\(target.id) seed=\(seed) iteration=\(iteration): \(error.reason); input kept at \(file.path)")
                    continue
                case .failure:
                    refused += 1
                case .timedOut:
                    // The decode is still running on its own thread; nothing else of this campaign can be trusted.
                    XCTFail("\(target.id) seed=\(seed) iteration=\(iteration): no result in \(Self.timeout) s; input kept at \(file.path)")
                    return
                }
                try FileManager.default.removeItem(at: file)
            }
            print(String(format: "codec-fuzz %@ seed=%llu iterations=%d..<%d decoded=%d refused=%d seconds=%.1f", target.id, seed,
                         first, first + iterations, decoded, refused, Date().timeIntervalSince(start)))
            fflush(stdout) // a later trap must not take the finished targets' lines with it
        }
    }

    private static var timeout: TimeInterval { TimeInterval(integer("DICOM_CODEC_FUZZ_TIMEOUT_SECONDS") ?? 20) }

    private static func integer(_ name: String) -> Int? {
        ProcessInfo.processInfo.environment[name].flatMap { Int($0) }
    }

    private enum Outcome<Value: Sendable>: Sendable {
        case value(Value)
        case failure(any Error)
        case timedOut
    }

    private final class OutcomeBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Outcome<Value> = .timedOut
        var outcome: Outcome<Value> {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Runs `operation` off the calling thread and waits for it at most `timeout` seconds.
    private static func blocking<Value: Sendable>(timeout: TimeInterval, _ operation: @escaping @Sendable () async throws -> Value) -> Outcome<Value> {
        let box = OutcomeBox<Value>()
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.outcome = .value(try await operation()) } catch { box.outcome = .failure(error) }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + timeout) == .success else { return .timedOut }
        return box.outcome
    }

    // MARK: - Mutations

    /// SplitMix64, seeded per campaign seed, target and iteration so one iteration reproduces alone.
    struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64, stream: String, iteration: Int) {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for byte in stream.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
            state = seed ^ hash ^ (UInt64(truncatingIfNeeded: iteration) &* 0xD134_2543_DE82_EF95)
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }

        /// A value in `0..<bound`; `bound` is positive.
        mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    }

    private static let interestingBytes: [UInt8] = [0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF]
    private static let interestingWords: [UInt32] = [0, 1, 2, 0x7F, 0x80, 0xFF, 0x100, 0x7FFF, 0x8000, 0xFFFF, 0x1_0000, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF]

    /// One to four stacked mutations (occasionally a burst), half of them aimed at the header bytes.
    static func mutate(_ source: Data, generator: inout SplitMix64) -> Data {
        var bytes = [UInt8](source)
        let operations = generator.below(16) == 0 ? 5 + generator.below(12) : 1 + generator.below(4)
        for _ in 0..<operations {
            guard !bytes.isEmpty else { break }
            let span = generator.below(2) == 0 ? min(bytes.count, 96) : bytes.count
            let position = generator.below(span)
            switch generator.below(10) {
            case 0:
                bytes[position] ^= 1 << UInt8(generator.below(8))
            case 1:
                bytes[position] = UInt8(truncatingIfNeeded: generator.next())
            case 2:
                bytes[position] = interestingBytes[generator.below(interestingBytes.count)]
            case 3:
                let word = interestingWords[generator.below(interestingWords.count)]
                bytes[position] = UInt8(truncatingIfNeeded: word >> 8)
                if position + 1 < bytes.count { bytes[position + 1] = UInt8(truncatingIfNeeded: word) }
            case 4:
                let word = interestingWords[generator.below(interestingWords.count)]
                for offset in 0..<4 where position + offset < bytes.count {
                    bytes[position + offset] = UInt8(truncatingIfNeeded: word >> UInt32(24 - 8 * offset))
                }
            case 5:
                bytes.removeSubrange(position...)
            case 6:
                bytes.removeSubrange(position..<min(bytes.count, position + 1 + generator.below(16)))
            case 7:
                let copied = Array(bytes[position..<min(bytes.count, position + 1 + generator.below(16))])
                bytes.insert(contentsOf: copied, at: generator.below(bytes.count + 1))
            case 8:
                let inserted = (0...generator.below(8)).map { _ in UInt8(truncatingIfNeeded: generator.next()) }
                bytes.insert(contentsOf: inserted, at: position)
            default:
                let value = interestingBytes[generator.below(interestingBytes.count)]
                for index in position..<min(bytes.count, position + 1 + generator.below(8)) { bytes[index] = value }
            }
        }
        return Data(bytes)
    }

    // MARK: - Targets

    /// A successful decode whose result contradicts the descriptor.
    private struct InvariantViolation: Error {
        let reason: String
    }

    /// One seed codestream and the decoder entry point the product reaches with it.
    private struct Target: Sendable {
        let id: String
        let seed: @Sendable () async throws -> Data
        let decode: @Sendable (Data) async throws -> Void
    }

    private static var allTargets: [Target] {
        jpegTargets + jpegLSTargets + jpeg2000Targets + htj2kTargets + jpegXLTargets + rleTargets
    }

    private static let width = 37
    private static let height = 29

    private static func descriptor(_ syntax: DicomTransferSyntax, precision: Int, components: Int = 1, signed: Bool = false,
                                   photometric: String? = nil, width: Int = width, height: Int = height) -> DicomCompressedFrameDescriptor {
        DicomCompressedFrameDescriptor(transferSyntaxUID: syntax.rawValue, rows: height, columns: width, bitsAllocated: precision > 8 ? 16 : 8,
                                       bitsStored: precision, highBit: precision - 1, pixelRepresentation: signed ? 1 : 0, samplesPerPixel: components,
                                       photometricInterpretation: photometric ?? (components == 3 ? "RGB" : "MONOCHROME2"),
                                       planarConfiguration: components == 3 ? 0 : nil)
    }

    /// Little-endian stored samples of a ramp with seeded texture, so the entropy coders see runs and noise.
    private static func stored(_ descriptor: DicomCompressedFrameDescriptor) -> Data {
        var generator = SplitMix64(seed: 3399, stream: "pixels", iteration: descriptor.bitsStored)
        let mask = (1 << descriptor.bitsStored) - 1
        var data = Data(capacity: descriptor.rows * descriptor.columns * descriptor.samplesPerPixel * (descriptor.bitsAllocated / 8))
        for row in 0..<descriptor.rows {
            for column in 0..<descriptor.columns {
                for component in 0..<descriptor.samplesPerPixel {
                    let ramp = (row * 7 + column * 3 + component * 11) * mask / 400
                    let noise = row > descriptor.rows / 2 ? generator.below(max(2, mask / 8)) : 0
                    let value = (ramp + noise) & mask
                    data.append(UInt8(truncatingIfNeeded: value))
                    if descriptor.bitsAllocated == 16 { data.append(UInt8(truncatingIfNeeded: value >> 8)) }
                }
            }
        }
        return data
    }

    /// The frame has the descriptor's dimensions and a buffer of the size its own components and precision announce
    /// (a codestream less precise than Bits Stored keeps its precision, so 8-bit samples can answer a 16-bit descriptor).
    private static func checked(_ frame: DicomCodecDecodedFrame, _ descriptor: DicomCompressedFrameDescriptor) throws {
        let expected = descriptor.rows * descriptor.columns * frame.componentCount * (frame.bitsPerSample > 8 ? 2 : 1)
        guard frame.buffer.data.count == expected, frame.width == descriptor.columns, frame.height == descriptor.rows else {
            throw InvariantViolation(reason: "decoded \(frame.width)x\(frame.height)x\(frame.componentCount) at \(frame.bitsPerSample) bits with \(frame.buffer.data.count) bytes, expected \(descriptor.columns)x\(descriptor.rows) with \(expected) bytes")
        }
    }

    /// An own-encoded seed decoded by the same backend.
    private static func backendTarget(_ id: String, _ backend: any DicomFrameCodecBackend, _ descriptor: DicomCompressedFrameDescriptor,
                                      intent: DicomEncodingIntent = .reversible) -> Target {
        Target(id: id, seed: {
            let frame = DicomCodecDecodedFrame(buffer: .owned(stored(descriptor)), width: descriptor.columns, height: descriptor.rows,
                                               bitsPerSample: descriptor.bitsStored, componentCount: descriptor.samplesPerPixel)
            return try await backend.encode(DicomFrameEncodeRequest(frame: frame, descriptor: descriptor,
                                                                    targetTransferSyntaxUID: descriptor.transferSyntaxUID, intent: intent))
        }, decode: { data in
            try checked(try await backend.decode(DicomFrameDecodeRequest(frameData: data, descriptor: descriptor, frameIndex: 0)), descriptor)
        })
    }

    /// A codestream of `Fixtures/Codestreams` (independent encoders), with the descriptor its own header announces.
    private static func fixtureTarget(_ name: String, _ backend: any DicomFrameCodecBackend,
                                      _ describe: @escaping @Sendable (Data) throws -> DicomCompressedFrameDescriptor) -> Target {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Codestreams/\(name)")
        let id = "fixture-" + name.replacingOccurrences(of: ".", with: "-")
        return Target(id: id, seed: { try Data(contentsOf: url) }, decode: { data in
            let descriptor = try describe(try Data(contentsOf: url))
            try checked(try await backend.decode(DicomFrameDecodeRequest(frameData: data, descriptor: descriptor, frameIndex: 0)), descriptor)
        })
    }

    private static func jpeg2000Fixture(_ name: String, lossless: DicomTransferSyntax, lossy: DicomTransferSyntax) -> Target {
        fixtureTarget(name, DicomJ2KSwiftBackend()) { data in
            let inspection = try DicomJ2KCodestreamInspector.inspect(data)
            let component = try XCTUnwrap(inspection.components.first)
            return descriptor(inspection.usesReversibleTransform ? lossless : lossy, precision: component.precision,
                              components: inspection.components.count, signed: component.isSigned,
                              photometric: inspection.components.count == 1 ? nil
                                  : !inspection.usesMultipleComponentTransform ? "RGB"
                                  : inspection.usesReversibleTransform ? "YBR_RCT" : "YBR_ICT",
                              width: inspection.width, height: inspection.height)
        }
    }

    private static func jpegLSFixture(_ name: String) -> Target {
        fixtureTarget(name, DicomJLSwiftBackend()) { data in
            let inspection = try DicomJPEGLSFrameInspector.inspect(data)
            let near = inspection.scans.first?.near ?? 0
            return descriptor(near == 0 ? .jpegLSLossless : .jpegLSNearLossless, precision: inspection.precision,
                              components: inspection.components.count, width: inspection.width, height: inspection.height)
        }
    }

    private static var jpegTargets: [Target] {
        let backend = DicomJPEGSwiftBackend()
        return [
            backendTarget("jpeg-baseline-mono8", backend, descriptor(.jpegBaseline, precision: 8), intent: .irreversible(quality: 0.9)),
            backendTarget("jpeg-baseline-rgb8", backend, descriptor(.jpegBaseline, precision: 8, components: 3), intent: .irreversible(quality: 0.9)),
            backendTarget("jpeg-extended-mono12", backend, descriptor(.jpegExtended, precision: 12), intent: .irreversible(quality: 0.9)),
            backendTarget("jpeg-lossless-sv1-mono16", backend, descriptor(.jpegLosslessFirstOrder, precision: 16)),
            backendTarget("jpeg-lossless-sv1-signed12", backend, descriptor(.jpegLosslessFirstOrder, precision: 12, signed: true)),
            backendTarget("jpeg-lossless-sv6-restart-mono12", backend, descriptor(.jpegLossless, precision: 12),
                          intent: .jpegLossless(options: DicomJPEGLosslessEncodingOptions(predictor: 6, pointTransform: 0, restartIntervalRows: 4))),
            backendTarget("jpeg-lossless-rgb8", backend, descriptor(.jpegLossless, precision: 8, components: 3))
        ]
    }

    private static var jpegLSTargets: [Target] {
        let backend = DicomJLSwiftBackend()
        return [
            backendTarget("jpegls-lossless-mono8", backend, descriptor(.jpegLSLossless, precision: 8)),
            backendTarget("jpegls-lossless-mono16", backend, descriptor(.jpegLSLossless, precision: 16)),
            backendTarget("jpegls-lossless-rgb8", backend, descriptor(.jpegLSLossless, precision: 8, components: 3)),
            backendTarget("jpegls-lossless-line-rgb8", backend, descriptor(.jpegLSLossless, precision: 8, components: 3),
                          intent: .jpegLS(options: DicomJPEGLSEncodingOptions(interleave: .line))),
            backendTarget("jpegls-near3-mono12", backend, descriptor(.jpegLSNearLossless, precision: 12), intent: .jpegLSNearLossless(near: 3)),
            jpegLSFixture("jls-mono12-lossless.jls"),
            jpegLSFixture("jls-mono8-near2.jls"),
            jpegLSFixture("jls-rgb-lossless.jls")
        ]
    }

    private static var jpeg2000Targets: [Target] {
        let backend = DicomJ2KSwiftBackend()
        return [
            backendTarget("j2k-lossless-mono16", backend, descriptor(.jpeg2000Lossless, precision: 16)),
            backendTarget("j2k-lossless-signed12", backend, descriptor(.jpeg2000Lossless, precision: 12, signed: true)),
            backendTarget("j2k-lossless-rct-rgb8", backend, descriptor(.jpeg2000Lossless, precision: 8, components: 3)),
            backendTarget("j2k-lossy-mono12", backend, descriptor(.jpeg2000, precision: 12), intent: .irreversible(quality: 0.8)),
            backendTarget("j2k-lossy-ict-rgb8", backend, descriptor(.jpeg2000, precision: 8, components: 3),
                          intent: .irreversible(quality: 0.8)),
            jpeg2000Fixture("j2k-mono12-lossless.j2k", lossless: .jpeg2000Lossless, lossy: .jpeg2000),
            jpeg2000Fixture("j2k-mono16-signed-lossless.j2k", lossless: .jpeg2000Lossless, lossy: .jpeg2000),
            jpeg2000Fixture("j2k-mono8-lossy.j2k", lossless: .jpeg2000Lossless, lossy: .jpeg2000),
            jpeg2000Fixture("j2k-rgb-ict-lossy.j2k", lossless: .jpeg2000Lossless, lossy: .jpeg2000),
            jpeg2000Fixture("j2k-rgb-rct-lossless.j2k", lossless: .jpeg2000Lossless, lossy: .jpeg2000)
        ]
    }

    private static var htj2kTargets: [Target] {
        let backend = DicomJ2KSwiftBackend()
        return [
            backendTarget("htj2k-lossless-mono16", backend, descriptor(.htj2kLossless, precision: 16)),
            backendTarget("htj2k-lossless-rpcl-signed12", backend, descriptor(.htj2kLosslessRPCL, precision: 12, signed: true)),
            backendTarget("htj2k-lossless-rct-rgb8", backend, descriptor(.htj2kLossless, precision: 8, components: 3)),
            backendTarget("htj2k-lossy-mono12", backend, descriptor(.htj2k, precision: 12), intent: .irreversible(quality: 0.8)),
            jpeg2000Fixture("htj2k-mono8-lossless-rpcl.jph", lossless: .htj2kLosslessRPCL, lossy: .htj2k),
            jpeg2000Fixture("htj2k-mono8-lossless-rpcl-tlm.jph", lossless: .htj2kLosslessRPCL, lossy: .htj2k)
        ]
    }

    private static var jpegXLTargets: [Target] {
        let backend = DicomJXLSwiftBackend()
        let recompressed = descriptor(.jpegXLJPEGRecompression, precision: 8, components: 3)
        let jpeg: @Sendable () async throws -> Data = {
            let source = descriptor(.jpegBaseline, precision: 8, components: 3)
            let frame = DicomCodecDecodedFrame(buffer: .owned(stored(source)), width: source.columns, height: source.rows,
                                               bitsPerSample: 8, componentCount: 3)
            let encoded = try await DicomJPEGSwiftBackend().encode(DicomFrameEncodeRequest(
                frame: frame, descriptor: source, targetTransferSyntaxUID: source.transferSyntaxUID, intent: .irreversible(quality: 0.9)))
            return try await backend.recompressJPEG(encoded)
        }
        return [
            backendTarget("jxl-lossless-mono8", backend, descriptor(.jpegXLLossless, precision: 8)),
            backendTarget("jxl-lossless-mono16", backend, descriptor(.jpegXLLossless, precision: 16)),
            backendTarget("jxl-lossless-signed16", backend, descriptor(.jpegXLLossless, precision: 16, signed: true)),
            backendTarget("jxl-lossless-rgb8", backend, descriptor(.jpegXLLossless, precision: 8, components: 3)),
            backendTarget("jxl-vardct-mono8", backend, descriptor(.jpegXL, precision: 8), intent: .irreversible(quality: 0.9)),
            backendTarget("jxl-vardct-rgb8", backend, descriptor(.jpegXL, precision: 8, components: 3), intent: .irreversible(quality: 0.9)),
            Target(id: "jxl-recompressed-decode", seed: jpeg, decode: { data in
                try checked(try await backend.decode(DicomFrameDecodeRequest(frameData: data, descriptor: recompressed, frameIndex: 0)), recompressed)
            }),
            Target(id: "jxl-recompressed-reconstruct", seed: jpeg, decode: { data in _ = try await backend.reconstructJPEG(data) })
        ]
    }

    private static var rleTargets: [Target] {
        [("rle-mono8", 8, 1, false), ("rle-mono16", 16, 1, false), ("rle-signed16", 16, 1, true), ("rle-rgb8", 8, 3, false)].map { id, bits, samples, signed in
            let shape = descriptor(.rleLossless, precision: bits, components: samples, signed: signed)
            return Target(id: id, seed: {
                try DicomRLECodec.encodeFrame(stored(shape), width: shape.columns, height: shape.rows, samplesPerPixel: samples, bytesPerSample: bits / 8)
            }, decode: { data in
                let result = try DicomRLELosslessDecoder.decode(frame: data, width: shape.columns, height: shape.rows, bitsAllocated: bits,
                                                                samplesPerPixel: samples, pixelRepresentation: signed ? 1 : 0,
                                                                photometricInterpretation: shape.photometricInterpretation)
                let count = (result.pixels8?.count ?? 0) + (result.pixels16?.count ?? 0) + (result.pixels24?.count ?? 0)
                guard count == shape.rows * shape.columns * (samples == 3 && result.pixels24 != nil ? 3 : 1) else {
                    throw InvariantViolation(reason: "RLE decoded \(count) samples for \(shape.columns)x\(shape.rows)x\(samples)")
                }
            })
        }
    }
}
