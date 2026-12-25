//
//  DicomJPEGRetiredProgressiveSyntaxTests.swift
//  DicomCoreTests
//
//  The retired progressive JPEG transfer syntaxes (issue #3393): Spectral Selection (.53) and Full
//  Progression (.55) are registered and routed to the own JPEG backend, and their SOF2 frames
//  decode as libjpeg-turbo decodes them.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import Foundation
import XCTest
@testable import DicomCore

/// The retired progressive JPEG transfer syntaxes (issue #3393): Spectral Selection (.53) and Full Progression (.55)
/// are registered and routed to the own JPEG backend, and their SOF2 frames decode as libjpeg-turbo decodes them.
final class DicomJPEGRetiredProgressiveSyntaxTests: XCTestCase {
    private static let syntaxes: [DicomTransferSyntax] = [.jpegSpectralSelection, .jpegFullProgression]

    private static func gray(_ width: Int, _ height: Int, bits: Int) -> [UInt16] {
        (0..<(width * height)).map { UInt16((($0 % width) * 97 + ($0 / width) * 211) % 4096) >> (12 - bits) }
    }

    private func dicomFile(jpeg: Data, syntax: DicomTransferSyntax, width: Int, height: Int, bitsStored: Int) throws -> Data {
        let elements: [DicomDataElement] = [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.1.1.7"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33930001"])),
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33930002"])),
            DicomDataElement(tag: DicomTag.seriesInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.33930003"])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["OT"])),
            DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([UInt(height)])),
            DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([UInt(width)])),
            DicomDataElement(tag: DicomTag.samplesPerPixel.rawValue, vr: .US, value: .unsignedIntegers([1])),
            DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS, value: .strings(["MONOCHROME2"])),
            DicomDataElement(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([bitsStored > 8 ? 16 : 8])),
            DicomDataElement(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([UInt(bitsStored)])),
            DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([UInt(bitsStored - 1)])),
            DicomDataElement(tag: DicomTag.pixelRepresentation.rawValue, vr: .US, value: .unsignedIntegers([0])),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(DicomInstanceSplitter.encapsulate(jpeg)))
        ]
        return try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: elements), options: .init(transferSyntax: syntax))
    }

    func test_retiredProgressiveSyntaxes_areRegisteredAndRoutedToTheOwnBackend() throws {
        for syntax in Self.syntaxes {
            XCTAssertEqual(DicomTransferSyntax(uid: syntax.rawValue), syntax)
            XCTAssertTrue(syntax.isCompressed)
            let entry = try XCTUnwrap(DicomTransferSyntaxRegistry.standard.entry(forUID: syntax.rawValue))
            XCTAssertEqual(entry.codec, .jpegProgressive)
            XCTAssertTrue(entry.compression.isLossy)
            XCTAssertEqual(DicomTransferSyntaxRegistry.standard.compressedPixelSupport(for: syntax)?.status, .decoded)
            XCTAssertFalse(entry.encoderSupport.isSupported, "a retired syntax is never written")
            for bits in [8, 12] {
                let decision = DicomCompressedPixelBackendRegistry.resolve(
                    transferSyntax: syntax, requestedBitDepth: bits > 8 ? 16 : 8, samplesPerPixel: 1,
                    photometricInterpretation: "MONOCHROME2", bitsStored: bits, environment: [:])
                XCTAssertEqual(decision.backend, .nativeJPEG, "\(syntax.rawValue) \(bits)-bit")
            }
            let disabled = DicomCompressedPixelBackendRegistry.resolve(
                transferSyntax: syntax, requestedBitDepth: 8, samplesPerPixel: 1, photometricInterpretation: "MONOCHROME2",
                bitsStored: 8, environment: ["DICOM_JPEGSWIFT_MODE": "disabled"])
            XCTAssertEqual(disabled.backend, .unsupported, "no legacy decoder stands in for the own backend")
        }
        XCTAssertEqual(DicomJPEGSwiftBackend.retiredProgressiveTransferSyntaxes, Set(Self.syntaxes.map(\.rawValue)))
        let capabilities = DicomJPEGSwiftBackend().capabilities
        XCTAssertTrue(capabilities.transferSyntaxUIDs.isSuperset(of: DicomJPEGSwiftBackend.retiredProgressiveTransferSyntaxes))
        XCTAssertTrue(capabilities.encodeTransferSyntaxUIDs.isDisjoint(with: DicomJPEGSwiftBackend.retiredProgressiveTransferSyntaxes))
    }

    /// cjpeg writes the SOF2 frames (a spectral-selection-only script, and the default script with successive
    /// approximation) and djpeg decodes them: an encoder and a decoder independent of DicomJPEG.
    func test_progressiveFramesOfEightAndTwelveBits_underBothSyntaxes_decodeAsLibjpegTurbo() async throws {
        let width = 37, height = 29
        let scansURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scans")
        try Data("0: 0-0, 0, 0;\n0: 1-5, 0, 0;\n0: 6-63, 0, 0;\n".utf8).write(to: scansURL)
        defer { try? FileManager.default.removeItem(at: scansURL) }
        for bits in [8, 12] {
            let source = Self.gray(width, height, bits: bits)
            for syntax in Self.syntaxes {
                let label = "\(syntax.rawValue) \(bits)-bit"
                let arguments = syntax == .jpegSpectralSelection ? ["-scans", scansURL.path] : ["-progressive"]
                let jpeg = try LibjpegTurboOracle.encode(source, width: width, height: height, components: 1, precision: bits,
                                                         arguments: ["-quality", "90"] + arguments)
                let inspection = try DicomJPEGFrameInspector.inspect(jpeg)
                XCTAssertEqual(inspection.process, .progressive, label)
                XCTAssertEqual(inspection.precision, bits, label)
                XCTAssertEqual(inspection.scans.contains { $0.successiveHigh > 0 }, syntax == .jpegFullProgression, label)
                let reference = try LibjpegTurboOracle.decode(jpeg)
                XCTAssertEqual(reference.count, width * height, label)

                let file = try dicomFile(jpeg: jpeg, syntax: syntax, width: width, height: height, bitsStored: bits)
                let execution = try await DicomDecodedFrameReader(decoder: try DCMDecoder(data: file)).frameExecution(at: 0, environment: [:])
                XCTAssertEqual(execution.backendIdentifier, "jpegswift", label)
                let decoded: [UInt16]
                switch execution.frame.pixels {
                case .gray8(let values): decoded = values.map(UInt16.init)
                case .gray16(let values): decoded = values
                default: XCTFail(label); continue
                }
                let difference = zip(decoded, reference).map { abs(Int($0) - Int($1)) }.max() ?? Int.max
                XCTAssertLessThanOrEqual(difference, 1, "\(label): within one code of libjpeg-turbo")

                // The synchronous reader takes the same route.
                let sync = try DCMDecoder(data: file)
                let syncPixels = bits == 8 ? try XCTUnwrap(sync.getPixels8()).map(UInt16.init) : try XCTUnwrap(sync.getPixels16())
                XCTAssertEqual(syncPixels, decoded, label)
            }
        }
    }

    private static func colour(_ width: Int, _ height: Int, bits: Int) -> [UInt16] {
        let maximum = (1 << bits) - 1
        return (0..<(width * height)).flatMap { index -> [UInt16] in
            let x = index % width, y = index / width
            return [UInt16((x * maximum) / width), UInt16((y * maximum) / height),
                    UInt16((x / 4 + y / 3).isMultiple(of: 2) ? maximum : (x * 131 + y * 71) & maximum)]
        }
    }

    /// Issue #3429: colour under both syntaxes, at 8 and 12 bits, equals libjpeg-turbo sample for sample. The scan
    /// scripts code the DC of each component in a scan of its own (non-interleaved DC scans, first pass and
    /// refinement), which the default cjpeg script never writes.
    func test_colourProgressiveFrames_underBothSyntaxes_equalLibjpegTurbo() async throws {
        typealias Fixture = DicomDeepColorTypedFrameTests
        let spectral = "0: 0-0, 0, 0;\n1: 0-0, 0, 0;\n2: 0-0, 0, 0;\n0: 1-63, 0, 0;\n1: 1-63, 0, 0;\n2: 1-63, 0, 0;\n"
        let full = "0: 0-0, 0, 1;\n1: 0-0, 0, 1;\n2: 0-0, 0, 1;\n0: 1-63, 0, 1;\n1: 1-63, 0, 1;\n2: 1-63, 0, 1;\n"
            + "0: 0-0, 1, 0;\n1: 0-0, 1, 0;\n2: 0-0, 1, 0;\n0: 1-63, 1, 0;\n1: 1-63, 1, 0;\n2: 1-63, 1, 0;\n"
        let scansURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scans")
        defer { try? FileManager.default.removeItem(at: scansURL) }
        let modes: [(DicomTransferSyntax, String?)] = [(.jpegSpectralSelection, spectral), (.jpegFullProgression, full),
                                                       (.jpegFullProgression, nil)]
        let colours: [(String, [String])] = [("YBR_FULL_422", ["-sample", "2x1"]), ("YBR_FULL", ["-sample", "1x1"]), ("RGB", ["-rgb"])]
        for bits in [8, 12] {
            let shape = Fixture.Shape(rows: 21, columns: 34, frames: 1, samples: 3, bitsAllocated: bits > 8 ? 16 : 8,
                                      bitsStored: bits, photometric: "", planar: 0)
            let source = Self.colour(shape.columns, shape.rows, bits: bits)
            for (syntax, script) in modes {
                try script.map { try Data($0.utf8).write(to: scansURL) }
                for (photometric, sampling) in colours {
                    let label = "\(syntax.rawValue) \(bits)-bit \(photometric) \(script == nil ? "default script" : "component DC scans")"
                    var jpeg = try LibjpegTurboOracle.encode(
                        source, width: shape.columns, height: shape.rows, components: 3, precision: bits,
                        arguments: ["-quality", "90"] + sampling + (script == nil ? ["-progressive"] : ["-scans", scansURL.path]))
                    let inspection = try DicomJPEGFrameInspector.inspect(jpeg)
                    XCTAssertEqual(inspection.process, .progressive, label)
                    if script != nil {
                        XCTAssertTrue(inspection.scans.filter { $0.spectralEnd == 0 }.allSatisfy { $0.componentIdentifiers.count == 1 }, label)
                    }
                    let reference = try LibjpegTurboOracle.decode(jpeg)
                    if jpeg.count % 2 == 1 { jpeg.append(0) }
                    var labelled = shape
                    labelled.photometric = photometric
                    let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: Fixture.part10(shape: labelled, fragments: [jpeg], syntax: syntax)))
                    let execution = try await reader.frameExecution(at: 0, environment: [:])
                    XCTAssertEqual(execution.backendIdentifier, "jpegswift", label)
                    let expected: DicomDecodedFramePixelBuffer = bits > 8 ? .rgb16(interleaved: reference) : .rgb8(interleaved: reference.map(UInt8.init))
                    XCTAssertEqual(execution.frame.pixels, expected, label)
                    XCTAssertEqual(try Fixture.syncFrame(reader, 0).pixels, expected, "synchronous legacy path, \(label)")
                }
            }
        }
    }

    /// Issue #3429: the frame validator knows the retired syntaxes. A frame of the declared process passes the
    /// codestream layer; another process, or successive approximation under Spectral Selection, is a profile mismatch.
    func test_frameValidator_checksTheProcessOfTheRetiredSyntaxes() throws {
        let width = 24, height = 16
        let source = Self.gray(width, height, bits: 8)
        func frame(_ arguments: [String]) throws -> Data {
            try LibjpegTurboOracle.encode(source, width: width, height: height, components: 1, precision: 8, arguments: arguments)
        }
        let scansURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scans")
        try Data("0: 0-0, 0, 0;\n0: 1-63, 0, 0;\n".utf8).write(to: scansURL)
        defer { try? FileManager.default.removeItem(at: scansURL) }
        let spectral = try frame(["-scans", scansURL.path]), full = try frame(["-progressive"])
        let sequentialArithmetic = try frame(["-arithmetic"]), progressiveArithmetic = try frame(["-arithmetic", "-progressive"])
        func codes(_ jpeg: Data, _ syntax: DicomTransferSyntax) throws -> Set<DicomValidationReport.Code> {
            let file = try dicomFile(jpeg: jpeg, syntax: syntax, width: width, height: height, bitsStored: 8)
            let report = DicomJPEGFrameValidator.validate(try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: file)),
                                                          frame: jpeg, transferSyntax: syntax)
            return Set(report.diagnostics.map(\.code))
        }
        let failures: Set<DicomValidationReport.Code> = [.codestreamProfileMismatch, .invalidCodestream, .codestreamRuleUnavailable,
                                                         .codestreamPayloadUnverified]
        for (jpeg, syntax) in [(spectral, DicomTransferSyntax.jpegSpectralSelection), (spectral, .jpegFullProgression),
                               (full, .jpegFullProgression), (sequentialArithmetic, .jpegExtendedArithmetic),
                               (progressiveArithmetic, .jpegFullProgressionArithmetic)] {
            let found = try codes(jpeg, syntax)
            XCTAssertTrue(found.isDisjoint(with: failures), "\(syntax.rawValue): \(found)")
        }
        // A mislabelled process is reported once, as a profile mismatch: its entropy-coded segments are still verified.
        for (jpeg, syntax) in [(full, DicomTransferSyntax.jpegSpectralSelection), (full, .jpegExtended),
                               (progressiveArithmetic, .jpegSpectralSelectionArithmetic),
                               (sequentialArithmetic, .jpegFullProgression), (full, .jpegExtendedArithmetic)] {
            let found = try codes(jpeg, syntax)
            XCTAssertTrue(found.contains(.codestreamProfileMismatch), "\(syntax.rawValue): \(found)")
            XCTAssertFalse(found.contains(.invalidCodestream), "\(syntax.rawValue): \(found)")
        }
        // The whole-instance validator reaches the same rules instead of reporting the syntax as unknown to it.
        let file = try dicomFile(jpeg: full, syntax: .jpegFullProgression, width: width, height: height, bitsStored: 8)
        XCTAssertFalse(try DicomInstanceValidator.validate(file).diagnostics.contains { $0.code == .codestreamRuleUnavailable })
    }
}
