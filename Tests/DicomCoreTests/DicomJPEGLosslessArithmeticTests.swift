//
//  DicomJPEGLosslessArithmeticTests.swift
//  DicomCoreTests
//
//  Lossless JPEG with arithmetic coding (SOF11, retired syntax .58; issue #3394) decodes sample for sample as
//  the ISO/IEC 10918-1 reference codec decodes it: the committed codestreams of
//  `Fixtures/JPEGLosslessArithmetic` were written and decoded back to their sources by that codec.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import CryptoKit
import DicomJPEG
import Foundation
import XCTest
@testable import DicomCore

/// Lossless JPEG with arithmetic coding (SOF11, retired syntax .58; issue #3394) decodes sample for sample as the
/// ISO/IEC 10918-1 reference codec decodes it: the committed codestreams of `Fixtures/JPEGLosslessArithmetic` were
/// written and decoded back to their sources by that codec.
final class DicomJPEGLosslessArithmeticTests: XCTestCase {
    private typealias Fixture = DicomDeepColorTypedFrameTests

    private struct Manifest: Decodable {
        struct Entry: Decodable {
            let id: String
            let path: String
            let sha256: String
            let source: String
            let sourceSHA256: String
            let columns: Int
            let rows: Int
            let components: Int
            let precision: Int
            let predictor: Int
            let restartIntervalLines: Int
        }
        let fixtures: [Entry]
    }

    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/JPEGLosslessArithmetic")

    private static func manifest() throws -> [Manifest.Entry] {
        try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json"))).fixtures
    }

    private static func load(_ entry: Manifest.Entry) throws -> (jpeg: Data, source: [UInt16]) {
        let jpeg = try Data(contentsOf: directory.appendingPathComponent(entry.path))
        let source = try Data(contentsOf: directory.appendingPathComponent(entry.source))
        XCTAssertEqual(SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined(), entry.sha256, entry.id)
        XCTAssertEqual(SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined(), entry.sourceSHA256, entry.id)
        return (jpeg, try LibjpegTurboOracle.samples(fromPNM: source))
    }

    func test_referenceCodestreams_decodeToTheirSources() throws {
        let entries = try Self.manifest()
        XCTAssertEqual(entries.count, 10)
        XCTAssertEqual(Set(entries.map(\.precision)), [8, 12, 16])
        for entry in entries {
            let (jpeg, source) = try Self.load(entry)
            let inspection = try DicomJPEGFrameInspector.inspect(jpeg)
            XCTAssertEqual(inspection.process, .losslessArithmetic, entry.id)
            XCTAssertEqual(inspection.scans.map(\.predictor), [entry.predictor], entry.id)
            XCTAssertEqual(inspection.restartInterval, entry.restartIntervalLines * entry.columns, entry.id)
            XCTAssertTrue(JLILosslessArithmeticDecoder.isLosslessArithmetic(jpeg), entry.id)
            let frame = try JLILosslessArithmeticDecoder().decode([UInt8](jpeg))
            XCTAssertEqual([frame.width, frame.height, frame.componentCount, frame.precision],
                           [entry.columns, entry.rows, entry.components, entry.precision], entry.id)
            XCTAssertEqual(frame.samples, source, entry.id)
        }
    }

    /// The retired syntax .58 carries its frames through the DICOM frame path, asynchronous and synchronous.
    func test_losslessArithmeticSyntax_throughTheFrameReader_equalsTheSource() async throws {
        for entry in try Self.manifest() {
            var (jpeg, source) = try Self.load(entry)
            if jpeg.count % 2 == 1 { jpeg.append(0) }
            let colour = entry.components == 3
            let shape = Fixture.Shape(rows: entry.rows, columns: entry.columns, frames: 1, samples: entry.components,
                                      bitsAllocated: entry.precision > 8 ? 16 : 8, bitsStored: entry.precision,
                                      photometric: colour ? "RGB" : "MONOCHROME2", planar: colour ? 0 : nil)
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(
                shape: shape, fragments: [jpeg], syntax: .jpegLosslessArithmetic)))
            let expected: DicomDecodedFramePixelBuffer
            switch (colour, entry.precision > 8) {
            case (false, false): expected = .gray8(source.map { UInt8($0) })
            case (false, true): expected = .gray16(source)
            case (true, false): expected = .rgb8(interleaved: source.map { UInt8($0) })
            case (true, true): expected = .rgb16(interleaved: source)
            }
            let execution = try await reader.frameExecution(at: 0)
            XCTAssertEqual(execution.frame.pixels, expected, entry.id)
            XCTAssertEqual(try Fixture.syncFrame(reader, 0).pixels, expected, "synchronous path, \(entry.id)")
        }
    }

    /// An SOF11 codestream travels only under .58, and .58 carries only SOF11.
    func test_processAndSyntaxMismatch_isRefused() async throws {
        let entry = try XCTUnwrap(Self.manifest().first { $0.id == "sof11-gray8" })
        var (arithmetic, source) = try Self.load(entry)
        if arithmetic.count % 2 == 1 { arithmetic.append(0) }
        var huffman = try JPEGLosslessEncoder.encode(samples: source, width: entry.columns, height: entry.rows, precision: 8, componentCount: 1)
        if huffman.count % 2 == 1 { huffman.append(0) }
        let shape = Fixture.Shape(rows: entry.rows, columns: entry.columns, frames: 1, samples: 1, bitsAllocated: 8, bitsStored: 8,
                                  photometric: "MONOCHROME2", planar: nil)
        for (syntax, jpeg) in [(DicomTransferSyntax.jpegLossless, arithmetic), (.jpegLosslessFirstOrder, arithmetic),
                               (.jpegExtended, arithmetic), (.jpegExtendedArithmetic, arithmetic), (.jpegLosslessArithmetic, huffman)] {
            let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: shape, fragments: [jpeg], syntax: syntax)))
            do {
                _ = try await reader.frameExecution(at: 0)
                XCTFail("\(syntax.rawValue) decoded a codestream of another process")
            } catch {}
        }
    }

    /// .58 is registered as decoded, validated like the other lossless syntaxes and never written.
    func test_losslessArithmeticSyntax_isDecodedValidatedAndNeverWritten() throws {
        let support = try XCTUnwrap(DicomTransferSyntaxRegistry.standard.compressedPixelSupport(for: .jpegLosslessArithmetic))
        XCTAssertEqual(support.status, .decoded)
        XCTAssertTrue(support.diagnostic.contains("SOF11"), support.diagnostic)
        let capabilities = DicomJPEGSwiftBackend().capabilities
        XCTAssertTrue(capabilities.transferSyntaxUIDs.contains(DicomTransferSyntax.jpegLosslessArithmetic.rawValue))
        XCTAssertFalse(capabilities.encodeTransferSyntaxUIDs.contains(DicomTransferSyntax.jpegLosslessArithmetic.rawValue))

        let entry = try XCTUnwrap(Self.manifest().first { $0.id == "sof11-gray12-restart" })
        let (jpeg, _) = try Self.load(entry)
        let shape = Fixture.Shape(rows: entry.rows, columns: entry.columns, frames: 1, samples: 1, bitsAllocated: 16, bitsStored: 12,
                                  photometric: "MONOCHROME2", planar: nil)
        let dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: Fixture.part10(
            shape: shape, fragments: [jpeg], syntax: .jpegLosslessArithmetic)))
        let clean = DicomJPEGFrameValidator.validate(dataSet, frame: jpeg, transferSyntax: .jpegLosslessArithmetic)
        XCTAssertFalse(clean.diagnostics.contains {
            [.codestreamProfileMismatch, .invalidCodestream, .codestreamPayloadUnverified, .codestreamRuleUnavailable].contains($0.code)
        }, "\(clean.diagnostics)")
        let mislabelled = DicomJPEGFrameValidator.validate(dataSet, frame: jpeg, transferSyntax: .jpegLossless)
        XCTAssertTrue(mislabelled.diagnostics.contains { $0.code == .codestreamProfileMismatch })
    }

    func test_truncatedAndCorruptStreams_failOrDecodeWithoutCrashing() throws {
        for entry in try Self.manifest() where entry.precision != 12 {
            let (jpeg, _) = try Self.load(entry)
            var state: UInt64 = 3394
            for _ in 0..<80 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                var damaged = [UInt8](jpeg)
                let position = Int(state >> 33) % damaged.count
                if state & 1 == 0 { damaged[position] ^= UInt8(truncatingIfNeeded: state >> 12) | 1 } else { damaged.removeSubrange(position...) }
                if let frame = try? JLILosslessArithmeticDecoder().decode(damaged) {
                    XCTAssertEqual(frame.samples.count, frame.width * frame.height * frame.componentCount, entry.id)
                }
            }
        }
    }

    /// The planes are allocated from the frame header: 29 bytes that declare 65535x65535 are refused before that, as the
    /// other JPEG processes refuse them, instead of asking for 8.6 GB.
    func test_frameHeaderBeyondTheDecodableSize_isRefusedBeforeAllocating() throws {
        let stream: [UInt8] = [0xFF, 0xD8,
                               0xFF, 0xCB, 0, 11, 8, 0xFF, 0xFF, 0xFF, 0xFF, 1, 1, 0x11, 0,
                               0xFF, 0xDA, 0, 8, 1, 1, 0, 1, 0, 0, 0, 0,
                               0xFF, 0xD9]
        XCTAssertThrowsError(try JLILosslessArithmeticDecoder().decode(stream)) { error in
            guard case JLIError.decodingFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("65535"), reason)
        }
    }

    /// Live evidence: the reference codec decodes each committed codestream to the same samples as the own decoder.
    /// `DICOM_ISO_JPEG_REFERENCE_CODEC` names the `jpeg` executable of the ISO/IEC 10918-1 reference software.
    func test_referenceCodec_whenAvailable_decodesTheCodestreamsAsTheOwnDecoder() throws {
        guard let executable = ProcessInfo.processInfo.environment["DICOM_ISO_JPEG_REFERENCE_CODEC"],
              FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("DICOM_ISO_JPEG_REFERENCE_CODEC does not name the ISO/IEC 10918-1 reference codec; the committed fixtures carry its evidence")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        for entry in try Self.manifest() {
            let (jpeg, _) = try Self.load(entry)
            let output = work.appendingPathComponent("\(entry.id).pnm")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["-c", Self.directory.appendingPathComponent(entry.path).path, output.path]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            let reference = try LibjpegTurboOracle.samples(fromPNM: Data(contentsOf: output))
            XCTAssertEqual(try JLILosslessArithmeticDecoder().decode([UInt8](jpeg)).samples, reference, entry.id)
        }
    }
}
